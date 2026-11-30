/*
 * hostapd AP driver for MT7612U on macOS (one station, WPA2-CCMP).
 * Derived from tests/sim/driver_sim.c of mt76-osx.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "includes.h"
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <net/bpf.h>
#include <net/if.h>

#include "common.h"
#include "eloop.h"
#include "common/ieee802_11_defs.h"
#include "driver.h"
#include "mt_dev.h"
#include "mt_usb.h"

#define AP_FREQ 5180	/* channel 36 */
#define AP_CENTER 5210	/* of the 80 MHz block 36-48 */
#define AP_FREQ_2G 2437	/* channel 6, 20 MHz */

static int band24(void)
{
	const char *b = getenv("MTAP_BAND");

	return b && b[0] == '2';
}

struct mtap {
	struct hostapd_data *hapd;
	mt_usb *usb;
	mt_dev *volatile dev;
	int pipe[2];
	u8 mac[ETH_ALEN], sta[ETH_ALEN];
	bool have_sta, have_ptk, have_ip;
	u8 *beacon;
	size_t beacon_len;
	unsigned long ticks, up, bcn_ok, bcn_err, rx_all, rx_probe;
	int last_err;
	int bpf;		/* our end of the feth pair, -1 without a network */
	u_int bpf_len;
	u8 *bpf_buf;
	u32 dns;
	u64 rx_pn[17];
	/* power save: frames wait here while the station sleeps */
	bool ps;
	struct { u16 len; u8 f[1536]; } q[256];
	unsigned int q_head, q_len;
	size_t tim_off;
	/* the station's link: PHY, streams, width, MCS ceiling and current */
	enum mt_phy phy;
	u8 nss, bw, mcs, max_mcs, ampdu_factor, ampdu_density;
	bool sgi, qos, ba_on;
	u16 seq;
	int signal;
	unsigned long win_ok, win_fail, win_retries;
	unsigned long tx_ok, tx_drop, tx_wait, ps_sleeps, ps_polls, st_ok, st_fail, st_retries;
};

struct rxmsg {
	u8 decrypted;
	s8 signal;
	u64 pn;
	u8 frame[2400];
};

/* USB queue: filter, then hand over to the eloop thread. */
static void mtap_rx(void *ctx, const uint8_t *data, size_t len)
{
	struct mtap *ap = ctx;
	u8 buf[16384];
	struct mt_rx_info rx;
	struct rxmsg m;

	if (!ap->dev || len > sizeof(buf))
		return;
	ap->rx_all++;
	os_memcpy(buf, data, len);
	if (mt_dev_parse_rx(ap->dev, buf, len, &rx) || rx.bad_crypto ||
	    rx.len < 16 || rx.len > sizeof(m.frame))
		return;
	/* addressed to us, or a probe request */
	if (os_memcmp(rx.frame + 4, ap->mac, ETH_ALEN) && rx.frame[0] != 0x40)
		return;
	if (rx.frame[0] == 0x40)
		ap->rx_probe++;
	m.decrypted = rx.decrypted;
	m.pn = rx.has_pn ? rx.pn : 0;
	m.signal = rx.signal;
	os_memcpy(m.frame, rx.frame, rx.len);
	send(ap->pipe[1], &m, offsetof(struct rxmsg, frame) + rx.len, MSG_DONTWAIT);
}

static int mtap_tx(struct mtap *ap, const u8 *frame, size_t len, bool encrypt,
		   bool no_ack, enum mt_ac ac)
{
	struct mt_tx_params p = {
		.ac = ac,
		.rate = { .phy = MT_PHY_OFDM, .mcs = 0, .nss = 1 },
		.station = encrypt, .hw_encrypt = encrypt,
		.no_ack = no_ack, .assign_seq = true,
	};
	return mt_dev_tx(ap->dev, frame, len, &p);
}

#define NET_GW		0xc0a84d01U	/* 192.168.77.1 */
#define NET_LEASE	0xc0a84d0aU	/* 192.168.77.10 */

/* Sends an encrypted data frame, waiting briefly when the USB queue is full. */
/* f is a plain (non-QoS) data frame with a 24-byte header. */
static void data_tx(struct mtap *ap, const u8 *f, size_t len)
{
	u8 q[1700];
	struct mt_tx_params p = {
		.ac = MT_AC_BE,
		.rate = { .phy = ap->phy, .mcs = ap->mcs, .nss = ap->nss,
			  .bw = ap->bw, .sgi = ap->sgi },
		.station = true, .hw_encrypt = true, .assign_seq = true,
	};
	int r;

	if (ap->phy == MT_PHY_HT && ap->nss == 2)
		p.rate.mcs += 8;
	if (ap->qos && len + 2 <= sizeof(q)) {
		os_memcpy(q, f, 24);
		q[0] = 0x88;
		q[24] = q[25] = 0;	/* TID 0 */
		os_memcpy(q + 26, f + 24, len - 24);
		WPA_PUT_LE16(q + 22, ap->seq << 4);
		ap->seq = (ap->seq + 1) & 0xfff;
		p.assign_seq = false;
		p.ampdu = ap->ba_on;
		p.ampdu_factor = ap->ampdu_factor;
		p.ampdu_density = ap->ampdu_density;
		f = q;
		len += 2;
	}
	for (int i = 0; (r = mt_dev_tx(ap->dev, f, len, &p)) == -EBUSY && i < 200; i++) {
		ap->tx_wait++;
		os_sleep(0, 100);
	}
	if (r)
		ap->tx_drop++;
	else
		ap->tx_ok++;
}

/* Once a second: step the MCS down on a bad link, up on a clean one. */
static void adapt_rate(struct mtap *ap)
{
	unsigned long n = ap->win_ok + ap->win_fail;

	if (ap->phy != MT_PHY_OFDM && n > 20) {
		if ((ap->win_fail * 10 > n || ap->win_retries > n) && ap->mcs > 0)
			ap->mcs--;
		else if (ap->win_fail * 50 < n && ap->win_retries * 4 < n &&
			 ap->mcs < ap->max_mcs)
			ap->mcs++;
	}
	ap->win_ok = ap->win_fail = ap->win_retries = 0;
}

/* Block Ack action frames; hostapd leaves them to the driver. */
static void send_action(struct mtap *ap, const u8 *body, size_t len)
{
	u8 f[64] = { 0xd0 };

	os_memcpy(f + 4, ap->sta, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, ap->mac, ETH_ALEN);
	os_memcpy(f + 24, body, len);
	/* a protected-management station would need this encrypted: not offered */
	struct mt_tx_params p = { .ac = MT_AC_VO,
		.rate = { .phy = MT_PHY_OFDM, .mcs = 0, .nss = 1 }, .assign_seq = true };
	mt_dev_tx(ap->dev, f, 24 + len, &p);
}

static void request_ba(struct mtap *ap)
{
	u8 b[9] = { 3, 0, 1 };	/* ADDBA request */

	WPA_PUT_LE16(b + 3, 0x1002);	/* immediate, TID 0, 64 frames */
	WPA_PUT_LE16(b + 5, 0);
	WPA_PUT_LE16(b + 7, ap->seq << 4);
	send_action(ap, b, sizeof(b));
}

static void block_ack_action(struct mtap *ap, const u8 *b, size_t len)
{
	if (b[1] == 1 && len >= 9) {	/* ADDBA response */
		ap->ba_on = WPA_GET_LE16(b + 3) == 0;
		printf("mtap: aggregation %s\n", ap->ba_on ? "on" : "refused");
	} else if (b[1] == 0 && len >= 9) {
		/* Their aggregation needs a reorder buffer: decline for now. */
		u8 r[9] = { 3, 1, b[2], 37, 0, b[3], b[4], b[5], b[6] };
		send_action(ap, r, sizeof(r));
	} else if (b[1] == 2) {		/* DELBA */
		ap->ba_on = false;
	}
}

static void set_tim(struct mtap *ap)
{
	if (ap->beacon)	/* bitmap bit of association ID 1 */
		ap->beacon[ap->tim_off + 5] = ap->q_len ? 0x02 : 0;
}

/* Sends up to max waiting frames. */
static void ps_flush(struct mtap *ap, unsigned int max)
{
	while (ap->q_len && max--) {
		data_tx(ap, ap->q[ap->q_head].f, ap->q[ap->q_head].len);
		ap->q_head = (ap->q_head + 1) % 256;
		ap->q_len--;
	}
	set_tim(ap);
}

/* An Ethernet frame for the station. Group frames go to it as unicast. */
static void to_sta(struct mtap *ap, const u8 *eth, size_t len)
{
	static const u8 snap[6] = { 0xaa, 0xaa, 0x03, 0, 0, 0 };
	u8 f[1600];

	if (!ap->have_ptk || len < 14 || len > 1514 || WPA_GET_BE16(eth + 12) < 0x600)
		return;
	if (!(eth[0] & 1) && !ether_addr_equal(eth, ap->sta))
		return;
	os_memset(f, 0, 24);
	f[0] = 0x08;
	f[1] = 0x42;	/* from DS, protected */
	os_memcpy(f + 4, ap->sta, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, eth + 6, ETH_ALEN);
	os_memcpy(f + 24, snap, sizeof(snap));
	os_memcpy(f + 30, eth + 12, len - 12);
	if (!ap->ps) {
		data_tx(ap, f, 18 + len);
		return;
	}
	if (ap->q_len == 256) {
		ap->tx_drop++;
		return;
	}
	unsigned int i = (ap->q_head + ap->q_len++) % 256;
	ap->q[i].len = 18 + len;
	os_memcpy(ap->q[i].f, f, 18 + len);
	set_tim(ap);
}

static u16 ip_sum(const u8 *p, size_t len)
{
	u32 sum = 0;

	for (size_t i = 0; i + 1 < len; i += 2)
		sum += WPA_GET_BE16(p + i);
	while (sum >> 16)
		sum = (sum & 0xffff) + (sum >> 16);
	return ~sum;
}

/* One-lease DHCP server. d is the BOOTP message. */
static void dhcp(struct mtap *ap, const u8 *d, size_t len)
{
	u8 e[14 + 28 + 300], *ip = e + 14, *r = ip + 28, type = 0;
	u32 want = 0;
	size_t i, n = 240;

	if (len < 244 || d[0] != 1)
		return;
	for (i = 240; i + 1 < len && d[i] != 255; ) {
		if (d[i] == 0) {
			i++;
			continue;
		}
		if (i + 2 + d[i + 1] > len)
			break;
		if (d[i] == 53 && d[i + 1] == 1)
			type = d[i + 2];
		if (d[i] == 50 && d[i + 1] == 4)
			want = WPA_GET_BE32(d + i + 2);
		i += 2 + d[i + 1];
	}
	if (type != 1 && type != 3)
		return;
	bool nak = type == 3 && want && want != NET_LEASE;
	os_memset(e, 0, sizeof(e));
	r[0] = 2;
	os_memcpy(r + 1, d + 1, 7);
	os_memcpy(r + 28, d + 28, 16);
	os_memcpy(r + 236, d + 236, 4);
	if (!nak)
		WPA_PUT_BE32(r + 16, NET_LEASE);
#define OPT32(c, v) do { r[n++] = c; r[n++] = 4; WPA_PUT_BE32(r + n, v); n += 4; } while (0)
	r[n++] = 53; r[n++] = 1; r[n++] = nak ? 6 : type == 1 ? 2 : 5;
	OPT32(54, NET_GW);
	if (!nak) {
		OPT32(1, 0xffffff00U);
		OPT32(3, NET_GW);
		OPT32(6, ap->dns);
		OPT32(51, 3600U);
	}
	r[n++] = 255;
	n = 300;
	os_memcpy(e, ap->sta, ETH_ALEN);
	os_memcpy(e + 6, ap->mac, ETH_ALEN);
	WPA_PUT_BE16(e + 12, 0x0800);
	ip[0] = 0x45;
	WPA_PUT_BE16(ip + 2, 28 + n);
	ip[8] = 64;
	ip[9] = 17;
	WPA_PUT_BE32(ip + 12, NET_GW);
	WPA_PUT_BE32(ip + 16, 0xffffffffU);
	WPA_PUT_BE16(ip + 10, ip_sum(ip, 20));
	WPA_PUT_BE16(ip + 20, 67);
	WPA_PUT_BE16(ip + 22, 68);
	WPA_PUT_BE16(ip + 24, 8 + n);
	to_sta(ap, e, 14 + 28 + n);
	if (!nak && type == 3)
		ap->have_ip = true;
	printf("mtap: DHCP %s\n", nak ? "NAK" : type == 1 ? "offer" : "ack 192.168.77.10");
}

/* What the menu shows: the one station, its signal, rate and address. */
static void write_status(struct mtap *ap)
{
	FILE *f = fopen("build/ap/status.tmp", "w");

	if (!f)
		return;
	if (ap->have_sta) {
		fprintf(f, "connected=1\nmac=" MACSTR "\nsignal=%d\nmcs=%d\nba=%d\n",
			MAC2STR(ap->sta), ap->signal, ap->mcs, ap->ba_on);
		if (ap->have_ip)
			fprintf(f, "ip=192.168.77.10\n");
	} else {
		fprintf(f, "connected=0\n");
	}
	fclose(f);
	rename("build/ap/status.tmp", "build/ap/status");
}

/* A decrypted data frame from the station. llc points at the SNAP header. */
static void from_sta(struct mtap *ap, const u8 *da, const u8 *llc, size_t len)
{
	u8 e[1600];
	const u8 *p = llc + 8;
	size_t plen = len - 8;

	if (ap->bpf < 0 || !ap->have_ptk || plen > 1500 ||
	    len < 8 || llc[0] != 0xaa || llc[1] != 0xaa)
		return;
	u16 type = WPA_GET_BE16(llc + 6);
	if (type == 0x0800 && plen >= 28 && p[9] == 17) {
		size_t ihl = (p[0] & 0x0f) * 4;
		if (ihl >= 20 && plen >= ihl + 8 && WPA_GET_BE16(p + ihl + 2) == 67) {
			dhcp(ap, p + ihl + 8, plen - ihl - 8);
			return;
		}
	}
	os_memcpy(e, da, ETH_ALEN);
	os_memcpy(e + 6, ap->sta, ETH_ALEN);
	WPA_PUT_BE16(e + 12, type);
	os_memcpy(e + 14, p, plen);
	if (write(ap->bpf, e, 14 + plen) < 0)
		printf("mtap: write to the host failed\n");
}

static void from_host(int sock, void *eloop_ctx, void *sock_ctx)
{
	struct mtap *ap = eloop_ctx;
	ssize_t got = read(sock, ap->bpf_buf, ap->bpf_len);
	size_t off = 0;

	while (got > 0 && off + sizeof(struct bpf_hdr) <= (size_t) got) {
		const struct bpf_hdr *h = (const void *) (ap->bpf_buf + off);

		if (off + h->bh_hdrlen + h->bh_caplen > (size_t) got)
			break;
		if (h->bh_caplen == h->bh_datalen)
			to_sta(ap, ap->bpf_buf + off + h->bh_hdrlen, h->bh_caplen);
		off += BPF_WORDALIGN(h->bh_hdrlen + h->bh_caplen);
	}
}

static int open_wire(struct mtap *ap, const char *ifname)
{
	u_int on = 1, off = 0, len = 256 * 1024;
	struct ifreq ifr;
	char path[32];

	for (int i = 0; i < 256 && ap->bpf < 0; i++) {
		os_snprintf(path, sizeof(path), "/dev/bpf%d", i);
		ap->bpf = open(path, O_RDWR | O_NONBLOCK);
		if (ap->bpf < 0 && errno != EBUSY)
			break;
	}
	if (ap->bpf < 0)
		return -1;
	ioctl(ap->bpf, BIOCSBLEN, &len);
	os_memset(&ifr, 0, sizeof(ifr));
	os_strlcpy(ifr.ifr_name, ifname, sizeof(ifr.ifr_name));
	if (ioctl(ap->bpf, BIOCSETIF, &ifr) || ioctl(ap->bpf, BIOCIMMEDIATE, &on) ||
	    ioctl(ap->bpf, BIOCSHDRCMPLT, &on) || ioctl(ap->bpf, BIOCSSEESENT, &off) ||
	    ioctl(ap->bpf, BIOCPROMISC, NULL) || ioctl(ap->bpf, BIOCGBLEN, &ap->bpf_len) ||
	    !(ap->bpf_buf = os_malloc(ap->bpf_len)))
		return -1;
	eloop_register_read_sock(ap->bpf, from_host, ap, NULL);
	return 0;
}

static int mtap_leave(struct mtap *ap, const u8 *addr, u16 reason, u8 fc0);

static void mtap_receive(int sock, void *eloop_ctx, void *sock_ctx)
{
	struct mtap *ap = eloop_ctx;
	struct rxmsg m;
	ssize_t n = recv(sock, &m, sizeof(m), 0);
	u8 *f = m.frame;
	size_t len, hdr = 24;
	union wpa_event_data event;

	if (n < (ssize_t) offsetof(struct rxmsg, frame) + 16)
		return;
	len = n - offsetof(struct rxmsg, frame);
	if (f[0] == 0xa4) {	/* PS-Poll */
		if (ap->have_sta && ether_addr_equal(f + 10, ap->sta)) {
			ap->ps_polls++;
			ps_flush(ap, 1);
		}
		return;
	}
	if (len < 24)
		return;
	/* data from a station left over from a previous run: ask it to rejoin */
	if ((f[0] & 0x0c) == 0x08 && (f[1] & 0x03) == 0x01 &&
	    (!ap->have_sta || !ether_addr_equal(f + 10, ap->sta))) {
		static struct os_reltime last;
		struct os_reltime now;
		os_get_reltime(&now);
		if (now.sec != last.sec) {
			last = now;
			mtap_leave(ap, f + 10, 7, 0xc0);
		}
		return;
	}
	/* the power management bit of the station's frames */
	if (ap->have_sta && (f[0] & 0x0c) == 0x08 && ether_addr_equal(f + 10, ap->sta)) {
		bool ps = f[1] & 0x10;
		if (ps && !ap->ps)
			ap->ps_sleeps++;
		ap->ps = ps;
		if (!ps)
			ps_flush(ap, 256);
	}
	if ((f[0] & 0x0c) == 0x00) {
		if (f[0] == 0xd0 && len >= 27 && f[24] == 3) {
			if (ap->have_sta && ether_addr_equal(f + 10, ap->sta))
				block_ack_action(ap, f + 24, len - 24);
			return;
		}
		os_memset(&event, 0, sizeof(event));
		event.rx_mgmt.frame = f;
		event.rx_mgmt.frame_len = len;
		event.rx_mgmt.freq = band24() ? AP_FREQ_2G : AP_FREQ;
		event.rx_mgmt.ssi_signal = m.signal;
		wpa_supplicant_event(ap->hapd, EVENT_RX_MGMT, &event);
		return;
	}
	if ((f[0] & 0x0c) != 0x08 || (f[1] & 0x03) != 0x01 || (f[0] & 0x40))
		return;
	if (f[0] & 0x80)
		hdr += 2;
	if (len < hdr + 8 || ((f[1] & 0x40) && !m.decrypted))
		return;
	if (WPA_GET_BE16(f + hdr + 6) == ETH_P_EAPOL) {
		drv_event_eapol_rx2(ap->hapd, f + 10, f + hdr + 8, len - hdr - 8,
				    m.decrypted ? FRAME_ENCRYPTED :
				    FRAME_NOT_ENCRYPTED, -1);
		return;
	}
	if (!m.decrypted)
		return;
	int tid = (f[0] & 0x80) ? f[24] & 0x0f : 16;
	if (m.pn) {
		if (m.pn <= ap->rx_pn[tid])
			return;	/* replay or duplicate */
		ap->rx_pn[tid] = m.pn;
	}
	if (!ether_addr_equal(f + 10, ap->sta))
		return;
	ap->signal = m.signal;
	if ((f[0] & 0x80) && (f[24] & 0x80)) {	/* A-MSDU */
		for (size_t o = hdr; o + 14 <= len; ) {
			size_t l = WPA_GET_BE16(f + o + 12);
			if (o + 14 + l > len)
				break;
			from_sta(ap, f + o, f + o + 14, l);
			o += (14 + l + 3) & ~(size_t) 3;
		}
	} else {
		from_sta(ap, f + 16, f + hdr, len - hdr);
	}
	if (ap->up == 0 && ap->qos)
		request_ba(ap);
	if (ap->up++ == 0)
		printf("mtap: first encrypted data frame received (type 0x%04x)\n",
		       WPA_GET_BE16(f + hdr + 6));
}

static void mtap_beacon(void *eloop_ctx, void *timeout_ctx)
{
	struct mtap *ap = eloop_ctx;
	struct mt_tx_status st;
	struct os_reltime t;

	if (ap->beacon) {
		os_get_reltime(&t);
		u64 tsf = (u64) t.sec * 1000000 + t.usec;
		for (int i = 0; i < 8; i++)
			ap->beacon[24 + i] = tsf >> (8 * i);
		int r = mtap_tx(ap, ap->beacon, ap->beacon_len, false, true, MT_AC_VO);
		if (r) {
			ap->bcn_err++;
			ap->last_err = r;
		} else {
			ap->bcn_ok++;
		}
	}
	while (mt_dev_read_tx_status(ap->dev, &st)) {
		if (st.success)
			ap->st_ok++;
		else
			ap->st_fail++;
		ap->st_retries += st.retries;
		if (st.success)
			ap->win_ok++;
		else
			ap->win_fail++;
		ap->win_retries += st.retries;
	}
	if (++ap->ticks % 10 == 0) {
		write_status(ap);
		mt_dev_mac_check(ap->dev);
		/* 0 = no station: the PHY then keeps receive sensitivity up */
		mt_dev_calibrate(ap->dev, ap->have_sta ? ap->signal : 0);
		adapt_rate(ap);
	}
	if (ap->ticks % 50 == 0)
		printf("mtap: beacons ok %lu err %lu (%d), len %zu, rx %lu, probes %lu\n",
		       ap->bcn_ok, ap->bcn_err, ap->last_err, ap->beacon_len,
		       ap->rx_all, ap->rx_probe);
	if (ap->ticks % 50 == 0)
		printf("mtap: data ok %lu drop %lu wait %lu, sleeps %lu polls %lu, air ok %lu fail %lu retries %lu\n",
		       ap->tx_ok, ap->tx_drop, ap->tx_wait, ap->ps_sleeps,
		       ap->ps_polls, ap->st_ok, ap->st_fail, ap->st_retries);
	if (ap->ticks % 50 == 0 && ap->have_sta)
		printf("mtap: mcs %d signal %d aggregation %d\n", ap->mcs, ap->signal, ap->ba_on);
	eloop_register_timeout(0, 102400, mtap_beacon, ap, NULL);
}

static void * mtap_init(struct hostapd_data *hapd, struct wpa_init_params *params)
{
	struct mtap *ap = os_zalloc(sizeof(*ap));
	char err[256] = "";
	int size = 1 << 20;
	mt_dev *d = NULL;

	if (!ap)
		return NULL;
	setvbuf(stdout, NULL, _IOLBF, 0);
	ap->hapd = hapd;
	if (socketpair(AF_UNIX, SOCK_DGRAM, 0, ap->pipe))
		goto fail;
	setsockopt(ap->pipe[0], SOL_SOCKET, SO_RCVBUF, &size, sizeof(size));
	setsockopt(ap->pipe[1], SOL_SOCKET, SO_SNDBUF, &size, sizeof(size));
	if (mt_usb_open(&ap->usb, err, sizeof(err)) ||
	    mt_dev_open(&d, ap->usb, "firmware", mtap_rx, ap, err, sizeof(err))) {
		printf("mtap: %s\n", err);
		goto fail;
	}
	mt_dev_macaddr(d, ap->mac);
	if (mt_dev_start(d) ||
	    (band24() ?
	     mt_dev_set_channel(d, AP_FREQ_2G, MT_WIDTH_20, AP_FREQ_2G, false) :
	     mt_dev_set_channel(d, AP_FREQ, MT_WIDTH_80, AP_CENTER, false))) {
		printf("mtap: cannot start the radio\n");
		mt_dev_close(d);
		goto fail;
	}
	ap->dev = d;
	/* Factory NIC config: bit 7 of NIC_CONF_1 enables the WPS push button. */
	uint16_t nc1 = mt_dev_eeprom_word(d, 0x36);
	printf("mtap: eeprom nic_conf_1 %04x, WPS button %s\n", nc1,
	       (nc1 & 0x80) ? "enabled in the EEPROM" : "disabled in the EEPROM");
	ap->bpf = -1;
	const char *wire = getenv("MTAP_WIRE"), *dns = getenv("MTAP_DNS");
	struct in_addr a;
	ap->dns = dns && inet_aton(dns, &a) ? ntohl(a.s_addr) : 0x01010101U;
	if (wire && open_wire(ap, wire)) {
		printf("mtap: cannot open the network interface %s\n", wire);
		mt_dev_close(d);
		goto fail;
	}
	os_memcpy(params->own_addr, ap->mac, ETH_ALEN);
	eloop_register_read_sock(ap->pipe[0], mtap_receive, ap, NULL);
	eloop_register_timeout(0, 100000, mtap_beacon, ap, NULL);
	return ap;
fail:
	if (ap->usb)
		mt_usb_close(ap->usb);
	os_free(ap);
	return NULL;
}

static void mtap_tx_status(void *eloop_ctx, void *timeout_ctx);

static void mtap_deinit(void *priv)
{
	struct mtap *ap = priv;
	mt_dev *d = ap->dev;

	eloop_cancel_timeout(mtap_beacon, ap, NULL);
	eloop_cancel_timeout(mtap_tx_status, ap, ELOOP_ALL_CTX);
	eloop_unregister_read_sock(ap->pipe[0]);
	mt_dev_close(d);
	mt_usb_close(ap->usb);
	close(ap->pipe[0]);
	close(ap->pipe[1]);
	os_free(ap->beacon);
	os_free(ap);
}

static int mtap_set_ap(void *priv, struct wpa_driver_ap_params *params)
{
	struct mtap *ap = priv;
	static const u8 tim[] = { WLAN_EID_TIM, 4, 0, 1, 0, 0 };
	size_t len = params->head_len + sizeof(tim) + params->tail_len;
	u8 *b = os_malloc(len);

	if (!b)
		return -1;
	os_memcpy(b, params->head, params->head_len);
	os_memcpy(b + params->head_len, tim, sizeof(tim));
	if (params->tail_len)
		os_memcpy(b + params->head_len + sizeof(tim), params->tail,
			  params->tail_len);
	os_free(ap->beacon);
	ap->beacon = b;
	ap->tim_off = params->head_len;
	set_tim(ap);
	ap->beacon_len = len;
	return 0;
}

static void mtap_tx_status(void *eloop_ctx, void *timeout_ctx)
{
	struct mtap *ap = eloop_ctx;
	u8 *r = timeout_ctx;	/* size_t length, then the frame */
	size_t len;
	union wpa_event_data event;

	os_memcpy(&len, r, sizeof(len));
	u8 *f = r + sizeof(len);
	os_memset(&event, 0, sizeof(event));
	event.tx_status.type = WLAN_FC_TYPE_MGMT;
	event.tx_status.stype = f[0] >> 4;
	event.tx_status.dst = f + 4;
	event.tx_status.data = f;
	event.tx_status.data_len = len;
	event.tx_status.ack = 1;	/* assumed; the chip retries by itself */
	event.tx_status.link_id = -1;
	wpa_supplicant_event(ap->hapd, EVENT_TX_STATUS, &event);
	os_free(r);
}

static int mtap_send_mlme(void *priv, const u8 *data, size_t len, int noack,
			  unsigned int freq, const u16 *csa_offs,
			  size_t csa_offs_len, int no_encrypt,
			  unsigned int wait, int link_id)
{
	struct mtap *ap = priv;
	bool group;
	u8 *r;

	if (len < 24)
		return -1;
	group = data[4] & 1;
	if (mtap_tx(ap, data, len, false, group, MT_AC_VO))
		return -1;
	if (group || !(r = os_malloc(sizeof(len) + len)))
		return 0;
	os_memcpy(r, &len, sizeof(len));
	os_memcpy(r + sizeof(len), data, len);
	eloop_register_timeout(0, 2000, mtap_tx_status, ap, r);
	return 0;
}

static int mtap_send_eapol(void *priv, const u8 *addr, const u8 *data,
			   size_t len, int encrypt, const u8 *own_addr,
			   u32 flags, int link_id)
{
	struct mtap *ap = priv;
	static const u8 snap[8] = { 0xaa, 0xaa, 0x03, 0, 0, 0, 0x88, 0x8e };
	u8 f[2000];

	if (len > sizeof(f) - 32)
		return -1;
	os_memset(f, 0, 24);
	f[0] = 0x08;
	f[1] = encrypt ? 0x42 : 0x02;
	os_memcpy(f + 4, addr, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, ap->mac, ETH_ALEN);
	os_memcpy(f + 24, snap, sizeof(snap));
	os_memcpy(f + 32, data, len);
	return mtap_tx(ap, f, 32 + len, encrypt && ap->have_ptk, false, MT_AC_VO) ? -1 : 0;
}

static int mtap_set_key(void *priv, struct wpa_driver_set_key_params *params)
{
	struct mtap *ap = priv;
	bool pairwise = params->addr && !is_broadcast_ether_addr(params->addr);
	int r;

	if (params->key_flag & KEY_FLAG_NEXT)
		return -1;
	if (params->alg == WPA_ALG_NONE) {
		mt_dev_del_key(ap->dev, pairwise, params->key_idx);
		if (pairwise)
			ap->have_ptk = false;
		return 0;
	}
	if (params->alg != WPA_ALG_CCMP || params->key_len != 16)
		return -1;
	r = mt_dev_set_key(ap->dev, pairwise, params->key_idx, MT_CIPHER_CCMP,
			   params->key, params->key_len, 1);
	if (!r && pairwise)
		ap->have_ptk = true;
	printf("mtap: %s key %s\n", pairwise ? "pairwise" : "group",
	       r ? "FAILED" : "installed");
	return r ? -1 : 0;
}

static int mtap_get_seqnum(const char *ifname, void *priv, const u8 *addr,
			   int idx, int link_id, u8 *seq)
{
	os_memset(seq, 0, 6);
	return 0;
}

static int mtap_sta_add(void *priv, struct hostapd_sta_add_params *params)
{
	struct mtap *ap = priv;

	if (ap->have_sta && !ether_addr_equal(ap->sta, params->addr)) {
		printf("mtap: only one station is supported for now\n");
		return -1;
	}
	os_memcpy(ap->sta, params->addr, ETH_ALEN);
	ap->have_sta = true;
	ap->have_ip = false;
	ap->have_ptk = false;
	ap->up = 0;
	ap->ps = false;
	ap->q_len = 0;
	os_memset(ap->rx_pn, 0, sizeof(ap->rx_pn));
	ap->phy = MT_PHY_OFDM;
	ap->nss = 1;
	ap->bw = MT_WIDTH_20;
	ap->mcs = ap->max_mcs = 5;
	ap->sgi = ap->ba_on = false;
	ap->qos = params->flags & WPA_STA_WMM;
	if (params->vht_capabilities && !band24()) {
		u16 map = le_to_host16(params->vht_capabilities->vht_supported_mcs_set.rx_map);
		ap->phy = MT_PHY_VHT;
		ap->nss = ((map >> 2) & 3) == 3 ? 1 : 2;
		ap->bw = MT_WIDTH_80;
		ap->sgi = le_to_host32(params->vht_capabilities->vht_capabilities_info) & VHT_CAP_SHORT_GI_80;
		ap->max_mcs = (map & 3) >= 2 ? 9 : (map & 3) == 1 ? 8 : 7;
		ap->mcs = 4;
	} else if (params->ht_capabilities) {
		u16 info = le_to_host16(params->ht_capabilities->ht_capabilities_info);
		ap->phy = MT_PHY_HT;
		ap->nss = params->ht_capabilities->supported_mcs_set[1] ? 2 : 1;
		ap->bw = !band24() && (info & HT_CAP_INFO_SUPP_CHANNEL_WIDTH_SET) ? MT_WIDTH_40 : MT_WIDTH_20;
		ap->sgi = info & (ap->bw ? HT_CAP_INFO_SHORT_GI40MHZ : HT_CAP_INFO_SHORT_GI20MHZ);
		ap->max_mcs = 7;
		ap->mcs = 4;
	}
	if (params->ht_capabilities) {
		ap->ampdu_factor = params->ht_capabilities->a_mpdu_params & 3;
		ap->ampdu_density = (params->ht_capabilities->a_mpdu_params >> 2) & 7;
	}
	printf("mtap: station link phy %d nss %d width %d max mcs %d wmm %d\n",
	       ap->phy, ap->nss, ap->bw, ap->max_mcs, ap->qos);
	mt_dev_sta_add(ap->dev, params->addr);
	return 0;
}

static int mtap_sta_remove(void *priv, const u8 *addr)
{
	struct mtap *ap = priv;

	if (ap->have_sta && ether_addr_equal(ap->sta, addr)) {
		mt_dev_sta_remove(ap->dev);
		ap->have_sta = ap->have_ptk = ap->have_ip = false;
		ap->ps = false;
		ap->q_len = 0;
		set_tim(ap);
	}
	return 0;
}

static int mtap_leave(struct mtap *ap, const u8 *addr, u16 reason, u8 fc0)
{
	u8 f[26] = { fc0 };

	os_memcpy(f + 4, addr, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, ap->mac, ETH_ALEN);
	WPA_PUT_LE16(f + 24, reason);
	return mtap_tx(ap, f, sizeof(f), false, addr[0] & 1, MT_AC_VO) ? -1 : 0;
}

static int mtap_deauth(void *priv, const u8 *own, const u8 *addr, u16 reason, int link_id)
{
	return mtap_leave(priv, addr, reason, 0xc0);
}

static int mtap_disassoc(void *priv, const u8 *own, const u8 *addr, u16 reason, int link_id)
{
	return mtap_leave(priv, addr, reason, 0xa0);
}

static int mtap_get_capa(void *priv, struct wpa_driver_capa *capa)
{
	os_memset(capa, 0, sizeof(*capa));
	capa->key_mgmt = WPA_DRIVER_CAPA_KEY_MGMT_WPA2_PSK;
	capa->enc = WPA_DRIVER_CAPA_ENC_CCMP;
	capa->auth = WPA_DRIVER_AUTH_OPEN;
	return 0;
}

/* 5 GHz channels 36-48, two streams, 80 MHz. hostapd frees the arrays. */
static struct hostapd_hw_modes * mtap_hw_features(void *priv, u16 *num, u16 *flags, u8 *dfs, char *err, size_t errlen)
{
	static const int rates[8] = { 60, 90, 120, 180, 240, 360, 480, 540 };
	struct hostapd_hw_modes *m = os_zalloc(sizeof(*m));

	if (!m)
		return NULL;
	m->mode = HOSTAPD_MODE_IEEE80211A;
	m->channels = os_calloc(4, sizeof(*m->channels));
	m->rates = os_memdup(rates, sizeof(rates));
	if (!m->channels || !m->rates) {
		os_free(m->channels);
		os_free(m->rates);
		os_free(m);
		return NULL;
	}
	m->num_channels = 4;
	m->num_rates = 8;
	for (int i = 0; i < 4; i++) {
		m->channels[i].chan = 36 + 4 * i;
		m->channels[i].freq = 5180 + 20 * i;
		m->channels[i].max_tx_power = 20;
		m->channels[i].allowed_bw = HOSTAPD_CHAN_WIDTH_20 | HOSTAPD_CHAN_WIDTH_80 |
			((i & 1) ? HOSTAPD_CHAN_WIDTH_40M : HOSTAPD_CHAN_WIDTH_40P);
	}
	m->ht_capab = HT_CAP_INFO_SUPP_CHANNEL_WIDTH_SET | HT_CAP_INFO_SHORT_GI20MHZ |
		HT_CAP_INFO_SHORT_GI40MHZ;
	m->a_mpdu_params = 0x17;
	m->mcs_set[0] = m->mcs_set[1] = 0xff;
	m->mcs_set[12] = 1;
	m->vht_capab = VHT_CAP_SHORT_GI_80;
	WPA_PUT_LE16(m->vht_mcs_set, 0xfffa);
	WPA_PUT_LE16(m->vht_mcs_set + 4, 0xfffa);
	if (band24()) {	/* one channel, HT20 */
		m->mode = HOSTAPD_MODE_IEEE80211G;
		m->num_channels = 1;
		m->channels[0].chan = 6;
		m->channels[0].freq = AP_FREQ_2G;
		m->channels[0].allowed_bw = HOSTAPD_CHAN_WIDTH_20;
		m->ht_capab = HT_CAP_INFO_SHORT_GI20MHZ;
		m->vht_capab = 0;
		os_memset(m->vht_mcs_set, 0, sizeof(m->vht_mcs_set));
	}
	*num = 1;
	*flags = 0;
	*dfs = 0;
	return m;
}

const struct wpa_driver_ops wpa_driver_mtap_ops = {
	.name = "mtap",
	.desc = "MT7612U on macOS",
	.hapd_init = mtap_init,
	.hapd_deinit = mtap_deinit,
	.set_ap = mtap_set_ap,
	.send_mlme = mtap_send_mlme,
	.hapd_send_eapol = mtap_send_eapol,
	.set_key = mtap_set_key,
	.get_seqnum = mtap_get_seqnum,
	.sta_add = mtap_sta_add,
	.sta_remove = mtap_sta_remove,
	.sta_deauth = mtap_deauth,
	.sta_disassoc = mtap_disassoc,
	.get_capa = mtap_get_capa,
	.get_hw_feature_data = mtap_hw_features,
};
