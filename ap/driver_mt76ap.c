/*
 * hostapd AP driver for MT7612U on macOS (up to 8 stations, WPA2-CCMP).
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

/* DHCP pool: 192.168.77.10 to 192.168.77.70 */
#define NET_LEASES	127

static u64 now_ms(void)
{
	struct os_reltime t;

	os_get_reltime(&t);
	return (u64) t.sec * 1000 + t.usec / 1000;
}

#define MT_RX_BA_SLOTS	16
#define MT_RX_BA_MS	100

struct mtap_sta {
	bool used, have_ptk, ps, first_frame;
	u8 addr[ETH_ALEN];
	int wcid;
	enum mt_phy phy;
	u8 nss, bw, mcs, max_mcs, ampdu_factor, ampdu_density;
	bool sgi, qos, ba_on;
	u16 seq;
	u16 aid;
	int signal;
	unsigned long win_ok, win_fail, win_retries, tx_ok, tx_drop, tx_wait;
	struct { u16 len; u8 f[1536]; } q[16];
	/* receive block ack: frames kept until the missing one arrives */
	struct {
		bool active;
		u16 head, win;
		u64 last_ms;
		u16 len[MT_RX_BA_SLOTS];
		u8 hdr[MT_RX_BA_SLOTS];
		bool used[MT_RX_BA_SLOTS];
		u8 f[MT_RX_BA_SLOTS][1536];
	} ba_rx;
	unsigned q_head, q_len;
};

struct mtap {
	struct hostapd_data *hapd;
	bool button_down;
	mt_usb *usb;
	mt_dev *volatile dev;
	int pipe[2];
	u8 mac[ETH_ALEN];
	struct mtap_sta sta[MT_WCID_STA_MAX];	/* index = wcid - 1 */
	u8 *beacon;
	size_t beacon_len;
	unsigned long ticks, bcn_ok, bcn_err, rx_all, rx_probe;
	int last_err;
	int bpf;		/* our end of the feth pair, -1 without a network */
	u_int bpf_len;
	u8 *bpf_buf;
	u32 dns;
	/* receive replay counters, per wcid and TID (16: no QoS) */
	u64 rx_pn[MT_WCID_STA_MAX + 1][17];
	size_t tim_off;
	/* DHCP pool and reservations, from build/ap/dhcp.conf */
	u32 dhcp_first, dhcp_last, dhcp_lease_sec;
	struct { u8 mac[ETH_ALEN]; u32 ip; } rsv[16];
	int n_rsv;
	u8 lease_mac[NET_LEASES][6];
	bool lease_used[NET_LEASES];
	unsigned long ps_sleeps, ps_polls, st_ok, st_fail, st_retries;
};

struct rxmsg {
	u8 decrypted;
	s8 signal;
	u64 pn;
	u8 frame[2400];
};

static struct mtap_sta *sta_find(struct mtap *ap, const u8 *addr)
{
	for (int i = 0; i < MT_WCID_STA_MAX; i++)
		if (ap->sta[i].used &&
		    ether_addr_equal(ap->sta[i].addr, addr))
			return &ap->sta[i];
	return NULL;
}

static struct mtap_sta *sta_alloc(struct mtap *ap)
{
	for (int i = 0; i < MT_WCID_STA_MAX; i++) {
		if (ap->sta[i].used)
			continue;
		os_memset(&ap->sta[i], 0, sizeof(ap->sta[i]));
		return &ap->sta[i];
	}
	return NULL;
}

static void sta_free(struct mtap_sta *st)
{
	os_memset(st, 0, sizeof(*st));
}

/* A pairwise key install that does not name its peer, for compatibility. */
static struct mtap_sta *only_sta(struct mtap *ap)
{
	struct mtap_sta *found = NULL;

	for (int i = 0; i < MT_WCID_STA_MAX; i++) {
		if (!ap->sta[i].used)
			continue;
		if (found)
			return NULL;
		found = &ap->sta[i];
	}
	return found;
}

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
		   bool no_ack, enum mt_ac ac, int wcid)
{
	struct mt_tx_params p = {
		.ac = ac,
		.rate = { .phy = MT_PHY_OFDM, .mcs = 0, .nss = 1 },
		.wcid = wcid, .hw_encrypt = encrypt,
		.no_ack = no_ack, .assign_seq = true,
	};
	return mt_dev_tx(ap->dev, frame, len, &p);
}

#define NET_GW		0xc0a84d01U	/* 192.168.77.1 */
#define NET_LEASE	0xc0a84d0aU	/* 192.168.77.10, first of the pool */

/* Sends an encrypted data frame, waiting briefly when the USB queue is full. */
/* f is a plain (non-QoS) data frame with a 24-byte header. */
static void data_tx(struct mtap *ap, struct mtap_sta *st, const u8 *f,
		    size_t len)
{
	u8 q[1700];
	struct mt_tx_params p = {
		.ac = MT_AC_BE,
		.rate = { .phy = st->phy, .mcs = st->mcs, .nss = st->nss,
			  .bw = st->bw, .sgi = st->sgi },
		.wcid = st->wcid, .hw_encrypt = true, .assign_seq = true,
	};
	int r;

	if (st->phy == MT_PHY_HT && st->nss == 2)
		p.rate.mcs += 8;
	if (st->qos && len + 2 <= sizeof(q)) {
		os_memcpy(q, f, 24);
		q[0] = 0x88;
		q[24] = q[25] = 0;	/* TID 0 */
		os_memcpy(q + 26, f + 24, len - 24);
		WPA_PUT_LE16(q + 22, st->seq << 4);
		st->seq = (st->seq + 1) & 0xfff;
		p.assign_seq = false;
		p.ampdu = st->ba_on;
		p.ampdu_factor = st->ampdu_factor;
		p.ampdu_density = st->ampdu_density;
		f = q;
		len += 2;
	}
	for (int i = 0; (r = mt_dev_tx(ap->dev, f, len, &p)) == -EBUSY && i < 200; i++) {
		st->tx_wait++;
		os_sleep(0, 100);
	}
	if (r)
		st->tx_drop++;
	else
		st->tx_ok++;
}

/* Once a second: step the MCS down on a bad link, up on a clean one. */
static void adapt_rate(struct mtap_sta *st)
{
	unsigned long n = st->win_ok + st->win_fail;

	if (st->phy != MT_PHY_OFDM && n > 20) {
		if ((st->win_fail * 10 > n || st->win_retries > n) && st->mcs > 0)
			st->mcs--;
		else if (st->win_fail * 50 < n && st->win_retries * 4 < n &&
			 st->mcs < st->max_mcs)
			st->mcs++;
	}
	st->win_ok = st->win_fail = st->win_retries = 0;
}

/* Hands one data frame to the wired side; block ack reordering calls it too. */
static void sta_deliver(struct mtap *ap, struct mtap_sta *st, const u8 *f,
			size_t len, size_t hdr);

static void ba_rx_reset(struct mtap_sta *st)
{
	st->ba_rx.active = false;
	for (int i = 0; i < MT_RX_BA_SLOTS; i++)
		st->ba_rx.used[i] = false;
}

/* Delivers the frame at the head and every contiguous one after it. */
static void ba_rx_flush(struct mtap *ap, struct mtap_sta *st)
{
	for (;;) {
		int slot = st->ba_rx.head % MT_RX_BA_SLOTS;

		if (!st->ba_rx.used[slot])
			break;
		st->ba_rx.used[slot] = false;
		sta_deliver(ap, st, st->ba_rx.f[slot], st->ba_rx.len[slot],
			    st->ba_rx.hdr[slot]);
		st->ba_rx.head = (st->ba_rx.head + 1) & 0xfff;
	}
}

/* A frame in a block ack session: keep it until the gap closes. */
static void ba_rx_input(struct mtap *ap, struct mtap_sta *st, const u8 *f,
			size_t len, size_t hdr, u64 now)
{
	u16 seq = WPA_GET_LE16(f + 22) >> 4;
	int d = (seq - st->ba_rx.head) & 0xfff;

	st->ba_rx.last_ms = now;
	if (d == 0) {
		sta_deliver(ap, st, f, len, hdr);
		st->ba_rx.head = (st->ba_rx.head + 1) & 0xfff;
		ba_rx_flush(ap, st);
		return;
	}
	if (d < st->ba_rx.win) {
		int slot = seq % MT_RX_BA_SLOTS;

		if (!st->ba_rx.used[slot] && len <= sizeof(st->ba_rx.f[slot])) {
			st->ba_rx.used[slot] = true;
			st->ba_rx.len[slot] = (u16) len;
			st->ba_rx.hdr[slot] = (u8) hdr;
			os_memcpy(st->ba_rx.f[slot], f, len);
		}
		return;
	}
	/* Older than the window: a duplicate, drop it. */
	if (d > 0xfff - st->ba_rx.win)
		return;
	/* Beyond the window: the session lost track, deliver directly. */
	sta_deliver(ap, st, f, len, hdr);
}

/* Gives up on a missing frame after a while, so traffic never stalls. */
static void ba_rx_timeout(struct mtap *ap, struct mtap_sta *st, u64 now)
{
	if (!st->ba_rx.active || now - st->ba_rx.last_ms < MT_RX_BA_MS)
		return;
	for (int i = 0; i < MT_RX_BA_SLOTS; i++) {
		if (!st->ba_rx.used[(st->ba_rx.head + i) % MT_RX_BA_SLOTS])
			continue;
		st->ba_rx.head = (st->ba_rx.head + i) & 0xfff;
		break;
	}
	ba_rx_flush(ap, st);
	st->ba_rx.last_ms = now;
}

/* Block Ack action frames; hostapd leaves them to the driver. */
static void send_action(struct mtap *ap, struct mtap_sta *st, const u8 *body,
			size_t len)
{
	u8 f[64] = { 0xd0 };

	os_memcpy(f + 4, st->addr, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, ap->mac, ETH_ALEN);
	os_memcpy(f + 24, body, len);
	/* a protected-management station would need this encrypted: not offered */
	struct mt_tx_params p = { .ac = MT_AC_VO,
		.rate = { .phy = MT_PHY_OFDM, .mcs = 0, .nss = 1 },
		.wcid = st->wcid, .assign_seq = true };
	mt_dev_tx(ap->dev, f, 24 + len, &p);
}

static void request_ba(struct mtap *ap, struct mtap_sta *st)
{
	u8 b[9] = { 3, 0, 1 };	/* ADDBA request */

	WPA_PUT_LE16(b + 3, 0x1002);	/* immediate, TID 0, 64 frames */
	WPA_PUT_LE16(b + 5, 0);
	WPA_PUT_LE16(b + 7, st->seq << 4);
	send_action(ap, st, b, sizeof(b));
}

static void block_ack_action(struct mtap *ap, struct mtap_sta *st, const u8 *b,
			     size_t len)
{
	if (b[1] == 1 && len >= 9) {	/* ADDBA response */
		st->ba_on = WPA_GET_LE16(b + 3) == 0;
		printf("mtap: " MACSTR " aggregation %s\n",
		       MAC2STR(st->addr), st->ba_on ? "on" : "refused");
	} else if (b[1] == 0 && len >= 9) {	/* ADDBA request */
		u16 params = WPA_GET_LE16(b + 3);
		int tid = (params >> 2) & 0xf;
		u16 win = params >> 6;
		u16 ssn = WPA_GET_LE16(b + 7) >> 4;
		u8 r[9] = { 3, 1, b[2], 0, 0, b[3], b[4], b[5], b[6] };

		if (win > MT_RX_BA_SLOTS)
			win = MT_RX_BA_SLOTS;
		if (tid != 0 || win == 0) {
			r[3] = 37;	/* no aggregation for this TID */
		} else {
			ba_rx_reset(st);
			st->ba_rx.active = true;
			st->ba_rx.head = ssn;
			st->ba_rx.win = win;
			st->ba_rx.last_ms = 0;
			mt_dev_set_rx_ba(ap->dev, st->wcid, tid, true);
			printf("mtap: " MACSTR " RX aggregation on (win %u)\n",
			       MAC2STR(st->addr), win);
		}
		send_action(ap, st, r, sizeof(r));
	} else if (b[1] == 2) {		/* DELBA */
		st->ba_on = false;
		ba_rx_reset(st);
	}
}

static void set_tim(struct mtap *ap)
{
	bool pending = false;

	for (int i = 0; i < MT_WCID_STA_MAX; i++)
		if (ap->sta[i].used && ap->sta[i].q_len)
			pending = true;
	/* bitmap bit of association ID 1: a single "someone is asleep" bit */
	if (ap->beacon)
		ap->beacon[ap->tim_off + 5] = pending ? 0x02 : 0;
}

/* Sends up to max waiting frames of one station. */
static void ps_flush(struct mtap *ap, struct mtap_sta *st, unsigned int max)
{
	while (st->q_len && max--) {
		data_tx(ap, st, st->q[st->q_head].f, st->q[st->q_head].len);
		st->q_head = (st->q_head + 1) % 16;
		st->q_len--;
	}
	set_tim(ap);
}

/* An Ethernet frame for one station. Group frames go to it as unicast. */
static void to_sta(struct mtap *ap, struct mtap_sta *st, const u8 *eth,
		   size_t len)
{
	static const u8 snap[6] = { 0xaa, 0xaa, 0x03, 0, 0, 0 };
	u8 f[1600];

	if (!st->have_ptk || len < 14 || len > 1514 ||
	    WPA_GET_BE16(eth + 12) < 0x600)
		return;
	if (!(eth[0] & 1) && !ether_addr_equal(eth, st->addr))
		return;
	os_memset(f, 0, 24);
	f[0] = 0x08;
	f[1] = 0x42;	/* from DS, protected */
	os_memcpy(f + 4, st->addr, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, eth + 6, ETH_ALEN);
	os_memcpy(f + 24, snap, sizeof(snap));
	os_memcpy(f + 30, eth + 12, len - 12);
	if (!st->ps) {
		data_tx(ap, st, f, 18 + len);
		return;
	}
	if (st->q_len == 16) {
		st->tx_drop++;
		return;
	}
	unsigned int i = (st->q_head + st->q_len++) % 16;
	st->q[i].len = 18 + len;
	os_memcpy(st->q[i].f, f, 18 + len);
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

static u32 parse_ip(const char *text)
{
	unsigned a, b, c, d;

	if (sscanf(text, "%u.%u.%u.%u", &a, &b, &c, &d) != 4 ||
	    a > 255 || b > 255 || c > 255 || d > 255)
		return 0;
	return (a << 24) | (b << 16) | (c << 8) | d;
}

/* Pool, lease time and MAC reservations. Missing file: the defaults. */
static void read_dhcp_conf(struct mtap *ap)
{
	char line[160];
	FILE *f;

	ap->dhcp_first = NET_LEASE;
	ap->dhcp_last = NET_LEASE + NET_LEASES - 1;
	ap->dhcp_lease_sec = 3600;
	ap->n_rsv = 0;
	f = fopen("build/ap/dhcp.conf", "r");
	if (!f)
		return;
	while (fgets(line, sizeof(line), f)) {
		char mac[32], ip[32];
		u32 v;

		line[strcspn(line, "\r\n")] = 0;
		if (!strncmp(line, "start=", 6)) {
			if ((v = parse_ip(line + 6)))
				ap->dhcp_first = v;
		} else if (!strncmp(line, "end=", 4)) {
			if ((v = parse_ip(line + 4)))
				ap->dhcp_last = v;
		} else if (!strncmp(line, "lease=", 6)) {
			ap->dhcp_lease_sec = (u32) strtoul(line + 6, NULL, 10);
		} else if (!strncmp(line, "reserve=", 8) &&
			   ap->n_rsv < (int) ARRAY_SIZE(ap->rsv) &&
			   sscanf(line + 8, "%31[^=]=%31s", mac, ip) == 2) {
			if (hwaddr_aton(mac, ap->rsv[ap->n_rsv].mac) == 0 &&
			    (v = parse_ip(ip)) != 0) {
				ap->rsv[ap->n_rsv].ip = v;
				ap->n_rsv++;
			}
		}
	}
	fclose(f);
	if (!ap->dhcp_last || ap->dhcp_last < ap->dhcp_first)
		ap->dhcp_last = ap->dhcp_first + NET_LEASES - 1;
	if (ap->dhcp_last - ap->dhcp_first >= NET_LEASES)
		ap->dhcp_last = ap->dhcp_first + NET_LEASES - 1;
	if (!ap->dhcp_lease_sec)
		ap->dhcp_lease_sec = 3600;
}

/* The station's lease index, -1 when it has none. */
static int lease_index(struct mtap *ap, const u8 *mac)
{
	for (int i = 0; i < NET_LEASES; i++)
		if (ap->lease_used[i] &&
		    ether_addr_equal(ap->lease_mac[i], mac))
			return i;
	return -1;
}

/* The station's existing lease, or a free one; -1 when the pool is full. */
static int lease_alloc(struct mtap *ap, const u8 *mac, u32 want)
{
	int idx = lease_index(ap, mac);

	if (idx >= 0)
		return idx;
	for (int i = 0; i < ap->n_rsv; i++) {
		if (!ether_addr_equal(ap->rsv[i].mac, mac))
			continue;
		if (ap->rsv[i].ip < ap->dhcp_first || ap->rsv[i].ip > ap->dhcp_last)
			break;
		idx = (int) (ap->rsv[i].ip - ap->dhcp_first);
		if (!ap->lease_used[idx])
			goto take;
		break;
	}
	if (want >= ap->dhcp_first && want <= ap->dhcp_last) {
		idx = (int) (want - ap->dhcp_first);
		if (idx < NET_LEASES && !ap->lease_used[idx])
			goto take;
	}
	for (idx = 0; idx < NET_LEASES; idx++) {
		if (ap->dhcp_first + (u32) idx > ap->dhcp_last)
			break;
		if (!ap->lease_used[idx])
			goto take;
	}
	return -1;
take:
	ap->lease_used[idx] = true;
	os_memcpy(ap->lease_mac[idx], mac, ETH_ALEN);
	return idx;
}

/* Per-station DHCP. d is the BOOTP message. */
static void dhcp(struct mtap *ap, struct mtap_sta *st, const u8 *d, size_t len)
{
	u8 e[14 + 28 + 300], *ip = e + 14, *r = ip + 28, type = 0;
	u32 want = 0, lease = 0;
	int li;
	size_t i, n = 240;
	bool nak = false;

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
	li = lease_alloc(ap, st->addr, want);
	if (li < 0)
		nak = true;
	else
		lease = ap->dhcp_first + (u32) li;
	os_memset(e, 0, sizeof(e));
	r[0] = 2;
	os_memcpy(r + 1, d + 1, 7);
	os_memcpy(r + 28, d + 28, 16);
	os_memcpy(r + 236, d + 236, 4);
	if (!nak)
		WPA_PUT_BE32(r + 16, lease);
#define OPT32(c, v) do { r[n++] = c; r[n++] = 4; WPA_PUT_BE32(r + n, v); n += 4; } while (0)
	r[n++] = 53; r[n++] = 1; r[n++] = nak ? 6 : type == 1 ? 2 : 5;
	OPT32(54, NET_GW);
	if (!nak) {
		OPT32(1, 0xffffff00U);
		OPT32(3, NET_GW);
		OPT32(6, ap->dns);
		OPT32(51, ap->dhcp_lease_sec);
	}
	r[n++] = 255;
	n = 300;
	os_memcpy(e, st->addr, ETH_ALEN);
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
	to_sta(ap, st, e, 14 + 28 + n);
	if (nak)
		printf("mtap: DHCP NAK (no free lease)\n");
	else
		printf("mtap: DHCP %s %u.%u.%u.%u\n",
		       type == 1 ? "offer" : "ack",
		       lease >> 24, (lease >> 16) & 0xff,
		       (lease >> 8) & 0xff, lease & 0xff);
}

/* What the menu shows: one line per station. */
static void write_status(struct mtap *ap)
{
	FILE *f = fopen("build/ap/status.tmp", "w");

	if (!f)
		return;
	for (int i = 0; i < MT_WCID_STA_MAX; i++) {
		struct mtap_sta *st = &ap->sta[i];
		int li;
		u32 addr;

		if (!st->used)
			continue;
		li = lease_index(ap, st->addr);
		addr = li >= 0 ? ap->dhcp_first + (u32) li : 0;
		fprintf(f, "sta=" MACSTR " signal=%d mcs=%d ip=%u.%u.%u.%u ps=%d\n",
			MAC2STR(st->addr), st->signal, st->mcs,
			addr >> 24, (addr >> 16) & 0xff,
			(addr >> 8) & 0xff, addr & 0xff, st->ps ? 1 : 0);
	}
	fclose(f);
	rename("build/ap/status.tmp", "build/ap/status");
}

/* A decrypted data frame from the station. llc points at the SNAP header. */
static void from_sta(struct mtap *ap, struct mtap_sta *st, const u8 *da,
		     const u8 *llc, size_t len)
{
	u8 e[1600];
	const u8 *p = llc + 8;
	size_t plen = len - 8;

	if (ap->bpf < 0 || !st->have_ptk || plen > 1500 ||
	    len < 8 || llc[0] != 0xaa || llc[1] != 0xaa)
		return;
	u16 type = WPA_GET_BE16(llc + 6);
	if (type == 0x0800 && plen >= 28 && p[9] == 17) {
		size_t ihl = (p[0] & 0x0f) * 4;
		if (ihl >= 20 && plen >= ihl + 8 && WPA_GET_BE16(p + ihl + 2) == 67) {
			dhcp(ap, st, p + ihl + 8, plen - ihl - 8);
			return;
		}
	}
	os_memcpy(e, da, ETH_ALEN);
	os_memcpy(e + 6, st->addr, ETH_ALEN);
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
		const u8 *eth = ap->bpf_buf + off + h->bh_hdrlen;

		if (off + h->bh_hdrlen + h->bh_caplen > (size_t) got)
			break;
		if (h->bh_caplen == h->bh_datalen && h->bh_caplen >= ETH_ALEN) {
			if (eth[0] & 1) {
				/* group traffic: one copy, encrypted, per station */
				for (int i = 0; i < MT_WCID_STA_MAX; i++)
					if (ap->sta[i].used)
						to_sta(ap, &ap->sta[i], eth,
						       h->bh_caplen);
			} else {
				struct mtap_sta *st = sta_find(ap, eth);

				if (st)
					to_sta(ap, st, eth, h->bh_caplen);
			}
		}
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

/* One data frame: either an A-MSDU to split or a single Ethernet payload. */
static void sta_deliver(struct mtap *ap, struct mtap_sta *st, const u8 *f,
			size_t len, size_t hdr)
{
	if ((f[0] & 0x80) && (f[24] & 0x80)) {	/* A-MSDU */
		for (size_t o = hdr; o + 14 <= len; ) {
			size_t l = WPA_GET_BE16(f + o + 12);

			if (o + 14 + l > len)
				break;
			from_sta(ap, st, f + o, f + o + 14, l);
			o += (14 + l + 3) & ~(size_t) 3;
		}
		return;
	}
	from_sta(ap, st, f + 16, f + hdr, len - hdr);
}

static void mtap_receive(int sock, void *eloop_ctx, void *sock_ctx)
{
	struct mtap *ap = eloop_ctx;
	struct rxmsg m;
	ssize_t n = recv(sock, &m, sizeof(m), 0);
	u8 *f = m.frame;
	size_t len, hdr = 24;
	union wpa_event_data event;
	struct mtap_sta *st;

	if (n < (ssize_t) offsetof(struct rxmsg, frame) + 16)
		return;
	len = n - offsetof(struct rxmsg, frame);
	if (f[0] == 0xa4) {	/* PS-Poll */
		st = sta_find(ap, f + 10);
		if (st) {
			ap->ps_polls++;
			ps_flush(ap, st, 1);
		}
		return;
	}
	if (len < 24)
		return;
	/* data from a station left over from a previous run: ask it to rejoin */
	if ((f[0] & 0x0c) == 0x08 && (f[1] & 0x03) == 0x01 &&
	    !sta_find(ap, f + 10)) {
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
	st = sta_find(ap, f + 10);
	if (st && (f[0] & 0x0c) == 0x08) {
		bool ps = f[1] & 0x10;
		if (ps && !st->ps)
			ap->ps_sleeps++;
		st->ps = ps;
		if (!ps)
			ps_flush(ap, st, 16);
	}
	if ((f[0] & 0x0c) == 0x00) {
		if (f[0] == 0xd0 && len >= 27 && f[24] == 3) {
			if (st)
				block_ack_action(ap, st, f + 24, len - 24);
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
	if (!st)
		return;
	if (f[0] & 0x80)
		hdr += 2;
	if (len < hdr + 8 || ((f[1] & 0x40) && !m.decrypted))
		return;
	if (WPA_GET_BE16(f + hdr + 6) == ETH_P_EAPOL) {
		drv_event_eapol_rx2(ap->hapd, st->addr, f + hdr + 8,
				    len - hdr - 8,
				    m.decrypted ? FRAME_ENCRYPTED :
				    FRAME_NOT_ENCRYPTED, -1);
		return;
	}
	if (!m.decrypted)
		return;
	int tid = (f[0] & 0x80) ? f[24] & 0x0f : 16;
	if (m.pn) {
		if (m.pn <= ap->rx_pn[st->wcid][tid])
			return;	/* replay or duplicate */
		ap->rx_pn[st->wcid][tid] = m.pn;
	}
	st->signal = m.signal;
	if (st->ba_rx.active && tid == 0)
		ba_rx_input(ap, st, f, len, hdr, now_ms());
	else
		sta_deliver(ap, st, f, len, hdr);
	if (!st->first_frame) {
		st->first_frame = true;
		printf("mtap: first encrypted data frame from " MACSTR
		       " (type 0x%04x)\n", MAC2STR(st->addr),
		       WPA_GET_BE16(f + hdr + 6));
		if (st->qos)
			request_ba(ap, st);
	}
}

static void mtap_beacon(void *eloop_ctx, void *timeout_ctx)
{
	struct mtap *ap = eloop_ctx;
	struct mt_tx_status st;
	struct os_reltime t;

	/* Unplugged or reset: stop hostapd instead of leaving it deaf. */
	if (mt_dev_gone(ap->dev)) {
		printf("mtap: the adapter was removed, stopping\n");
		eloop_terminate();
		return;
	}
	if (ap->beacon) {
		os_get_reltime(&t);
		u64 tsf = (u64) t.sec * 1000000 + t.usec;
		for (int i = 0; i < 8; i++)
			ap->beacon[24 + i] = tsf >> (8 * i);
		int r = mtap_tx(ap, ap->beacon, ap->beacon_len, false, true,
				MT_AC_VO, MT_WCID_NONE);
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
		if (st.wcid >= 1 && st.wcid <= MT_WCID_STA_MAX) {
			struct mtap_sta *s = &ap->sta[st.wcid - 1];

			if (!s->used)
				continue;
			if (st.success)
				s->win_ok++;
			else
				s->win_fail++;
			s->win_retries += st.retries;
		}
	}
	if (++ap->ticks % 10 == 0) {
		int sig = 0, n = 0;
		u64 now = now_ms();

		for (int i = 0; i < MT_WCID_STA_MAX; i++)
			if (ap->sta[i].used)
				ba_rx_timeout(ap, &ap->sta[i], now);
		write_status(ap);
		mt_dev_mac_check(ap->dev);
		for (int i = 0; i < MT_WCID_STA_MAX; i++) {
			if (!ap->sta[i].used)
				continue;
			sig += ap->sta[i].signal;
			n++;
			adapt_rate(&ap->sta[i]);
		}
		/* 0 = no station: the PHY then keeps receive sensitivity up */
		mt_dev_calibrate(ap->dev, n ? sig / n : 0);
	}
	if (ap->ticks % 50 == 0) {
		unsigned long tx_ok = 0, tx_drop = 0, tx_wait = 0;

		for (int i = 0; i < MT_WCID_STA_MAX; i++) {
			tx_ok += ap->sta[i].tx_ok;
			tx_drop += ap->sta[i].tx_drop;
			tx_wait += ap->sta[i].tx_wait;
		}
		printf("mtap: beacons ok %lu err %lu (%d), len %zu, rx %lu, probes %lu\n",
		       ap->bcn_ok, ap->bcn_err, ap->last_err, ap->beacon_len,
		       ap->rx_all, ap->rx_probe);
		printf("mtap: data ok %lu drop %lu wait %lu, sleeps %lu polls %lu, air ok %lu fail %lu retries %lu\n",
		       tx_ok, tx_drop, tx_wait, ap->ps_sleeps,
		       ap->ps_polls, ap->st_ok, ap->st_fail, ap->st_retries);
		for (int i = 0; i < MT_WCID_STA_MAX; i++) {
			struct mtap_sta *s = &ap->sta[i];

			if (!s->used)
				continue;
			printf("mtap: " MACSTR " mcs %d signal %d aggregation %d\n",
			       MAC2STR(s->addr), s->mcs, s->signal, s->ba_on);
		}
	}
	eloop_register_timeout(0, 102400, mtap_beacon, ap, NULL);
}

/* The adapter's own button opens WPS, like the one in the application. */
static void mtap_button(void *eloop_ctx, void *timeout_ctx)
{
	struct mtap *ap = eloop_ctx;
	bool down = mt_dev_wps_button(ap->dev);

	if (down && !ap->button_down) {
		printf("mtap: WPS button pressed\n");
		wpa_supplicant_event(ap->hapd, EVENT_WPS_BUTTON_PUSHED, NULL);
	}
	ap->button_down = down;
	eloop_register_timeout(0, 200000, mtap_button, ap, NULL);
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
	read_dhcp_conf(ap);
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
	/* Only on the adapter where the bit was observed. */
	if (strstr(mt_usb_description(ap->usb), "0846:9053")) {
		/* The line can read as pressed at start: wait for a release first. */
		ap->button_down = true;
		eloop_register_timeout(0, 200000, mtap_button, ap, NULL);
	}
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
	eloop_cancel_timeout(mtap_button, ap, NULL);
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
	if (mtap_tx(ap, data, len, false, group, MT_AC_VO, MT_WCID_NONE))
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
	struct mtap_sta *st = sta_find(ap, addr);
	bool prot = encrypt && st && st->have_ptk;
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
	/* A cleartext EAPOL must not name the entry a key may land in. */
	return mtap_tx(ap, f, 32 + len, prot, false, MT_AC_VO,
		       prot ? st->wcid : MT_WCID_NONE) ? -1 : 0;
}

static int mtap_set_key(void *priv, struct wpa_driver_set_key_params *params)
{
	struct mtap *ap = priv;
	bool pairwise = params->addr && !is_broadcast_ether_addr(params->addr);
	struct mtap_sta *st = NULL;
	int wcid = MT_WCID_NONE;
	int r;

	if (params->key_flag & KEY_FLAG_NEXT)
		return -1;
	if (pairwise) {
		st = params->addr ? sta_find(ap, params->addr) : only_sta(ap);
		if (!st)
			return -1;
		wcid = st->wcid;
	}
	if (params->alg == WPA_ALG_NONE) {
		mt_dev_del_key(ap->dev, pairwise, params->key_idx, wcid);
		if (pairwise)
			st->have_ptk = false;
		return 0;
	}
	if (params->alg != WPA_ALG_CCMP || params->key_len != 16)
		return -1;
	r = mt_dev_set_key(ap->dev, pairwise, params->key_idx, MT_CIPHER_CCMP,
			   params->key, params->key_len, 1, wcid);
	if (!r && pairwise)
		st->have_ptk = true;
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
	struct mtap_sta *st = sta_find(ap, params->addr);

	if (st)
		return 0;
	st = sta_alloc(ap);
	if (!st) {
		printf("mtap: no free station entry\n");
		return -1;
	}
	st->used = true;
	st->wcid = (int) (st - ap->sta) + 1;
	os_memcpy(st->addr, params->addr, ETH_ALEN);
	st->have_ptk = false;
	st->ps = false;
	st->q_head = st->q_len = 0;
	os_memset(ap->rx_pn[st->wcid], 0, sizeof(ap->rx_pn[st->wcid]));
	st->phy = MT_PHY_OFDM;
	st->nss = 1;
	st->bw = MT_WIDTH_20;
	st->mcs = st->max_mcs = 5;
	st->sgi = st->ba_on = false;
	st->qos = params->flags & WPA_STA_WMM;
	st->aid = params->aid;
	if (params->vht_capabilities && !band24()) {
		u16 map = le_to_host16(params->vht_capabilities->vht_supported_mcs_set.rx_map);
		st->phy = MT_PHY_VHT;
		st->nss = ((map >> 2) & 3) == 3 ? 1 : 2;
		st->bw = MT_WIDTH_80;
		st->sgi = le_to_host32(params->vht_capabilities->vht_capabilities_info) & VHT_CAP_SHORT_GI_80;
		st->max_mcs = (map & 3) >= 2 ? 9 : (map & 3) == 1 ? 8 : 7;
		st->mcs = 4;
	} else if (params->ht_capabilities) {
		u16 info = le_to_host16(params->ht_capabilities->ht_capabilities_info);
		st->phy = MT_PHY_HT;
		st->nss = params->ht_capabilities->supported_mcs_set[1] ? 2 : 1;
		st->bw = !band24() && (info & HT_CAP_INFO_SUPP_CHANNEL_WIDTH_SET) ? MT_WIDTH_40 : MT_WIDTH_20;
		st->sgi = info & (st->bw ? HT_CAP_INFO_SHORT_GI40MHZ : HT_CAP_INFO_SHORT_GI20MHZ);
		st->max_mcs = 7;
		st->mcs = 4;
	}
	if (params->ht_capabilities) {
		st->ampdu_factor = params->ht_capabilities->a_mpdu_params & 3;
		st->ampdu_density = (params->ht_capabilities->a_mpdu_params >> 2) & 7;
	}
	if (mt_dev_sta_add(ap->dev, st->wcid, params->addr)) {
		sta_free(st);
		return -1;
	}
	printf("mtap: station " MACSTR " wcid %d link phy %d nss %d width %d max mcs %d wmm %d\n",
	       MAC2STR(st->addr), st->wcid, st->phy, st->nss, st->bw,
	       st->max_mcs, st->qos);
	return 0;
}

static int mtap_sta_remove(void *priv, const u8 *addr)
{
	struct mtap *ap = priv;
	struct mtap_sta *st = sta_find(ap, addr);
	int wcid;

	if (!st)
		return 0;
	wcid = st->wcid;
	mt_dev_sta_remove(ap->dev, wcid);
	os_memset(ap->rx_pn[wcid], 0, sizeof(ap->rx_pn[wcid]));
	sta_free(st);
	set_tim(ap);
	return 0;
}

static int mtap_leave(struct mtap *ap, const u8 *addr, u16 reason, u8 fc0)
{
	u8 f[26] = { fc0 };

	os_memcpy(f + 4, addr, ETH_ALEN);
	os_memcpy(f + 10, ap->mac, ETH_ALEN);
	os_memcpy(f + 16, ap->mac, ETH_ALEN);
	WPA_PUT_LE16(f + 24, reason);
	return mtap_tx(ap, f, sizeof(f), false, addr[0] & 1, MT_AC_VO,
		       MT_WCID_NONE) ? -1 : 0;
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
