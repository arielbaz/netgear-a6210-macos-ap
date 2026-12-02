/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * A real IP interface without a driver extension: a macOS utun device, with a
 * minimal ARP client so the packets can cross the 802.11 link. Part 2 code:
 * the hardware layer knows nothing about it. Needs root.
 *
 *   MT76_UTUN_ADDR=10.0.0.2 MT76_UTUN_GW=10.0.0.1 scripts/mt76-up.sh --netif utun
 *
 * The packet path is IP <-> Ethernet: one Ethernet frame per IP packet, the
 * gateway's MAC learned by ARP, and ARP replies for our own address.
 */
#include <errno.h>
#include <fcntl.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <netinet/in.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/sys_domain.h>
#include <sys/socket.h>
#include <unistd.h>

#include "netif.h"

extern char **environ;

#define ARP_QUEUE	8
#define ARP_RETRY_MS	1000

struct netif_utun {
	struct netif n;
	netif_log_cb log;
	int fd;
	char ifname[IFNAMSIZ];
	uint8_t mac[6];
	uint32_t my_ip, gw_ip;
	uint8_t gw_mac[6];
	bool have_gw, default_route;
	uint64_t last_arp;
	/* ARP replies and requests wait here until the next tick has a callback */
	struct { uint16_t len; uint8_t f[64]; } out[ARP_QUEUE];
	unsigned out_head, out_len;
};

static void say(struct netif_utun *u, const char *fmt, ...)
	__attribute__((format(printf, 2, 3)));

static void say(struct netif_utun *u, const char *fmt, ...)
{
	char line[220];
	va_list ap;

	va_start(ap, fmt);
	vsnprintf(line, sizeof(line), fmt, ap);
	va_end(ap);
	if (u->log)
		u->log(line);
}

/* Runs ifconfig without a shell. */
static int ifconfig(const char *ifname, const char *addr, const char *peer)
{
	const char *const argv[] = { "/sbin/ifconfig", ifname, "inet", addr, peer, "up", NULL };
	posix_spawn_file_actions_t actions;
	pid_t pid;
	int status = -1;

	posix_spawn_file_actions_init(&actions);
	if (posix_spawn(&pid, argv[0], &actions, NULL, (char *const *) argv, environ)) {
		posix_spawn_file_actions_destroy(&actions);
		return -1;
	}
	posix_spawn_file_actions_destroy(&actions);
	while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
		;
	return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static void ether(uint8_t *f, const uint8_t *dst, const uint8_t *src, uint16_t type)
{
	memcpy(f, dst, 6);
	memcpy(f + 6, src, 6);
	f[12] = type >> 8;
	f[13] = type & 0xff;
}

/* Queues one frame for the next tick, which has the transmit callback. */
static void queue(struct netif_utun *u, const uint8_t *f, size_t len)
{
	if (u->out_len == ARP_QUEUE || len > sizeof(u->out[0].f))
		return;
	unsigned int i = (u->out_head + u->out_len++) % ARP_QUEUE;

	u->out[i].len = (uint16_t) len;
	memcpy(u->out[i].f, f, len);
}

static void arp_request(struct netif_utun *u)
{
	static const uint8_t bcast[6] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
	uint8_t f[42];

	memset(f, 0, sizeof(f));
	ether(f, bcast, u->mac, 0x0806);
	f[14] = 0; f[15] = 1;		/* Ethernet */
	f[16] = 8; f[17] = 0;		/* IPv4 */
	f[18] = 6; f[19] = 4;
	f[20] = 0; f[21] = 1;		/* request */
	memcpy(f + 22, u->mac, 6);
	uint32_t mine = htonl(u->my_ip), theirs = htonl(u->gw_ip);

	memcpy(f + 28, &mine, 4);
	memset(f + 32, 0, 6);
	memcpy(f + 38, &theirs, 4);
	queue(u, f, 42);
}

static void arp_reply(struct netif_utun *u, const uint8_t *to_mac,
		      const uint8_t *spa)
{
	uint8_t f[42];

	memset(f, 0, sizeof(f));
	ether(f, to_mac, u->mac, 0x0806);
	f[14] = 0; f[15] = 1;
	f[16] = 8; f[17] = 0;
	f[18] = 6; f[19] = 4;
	f[20] = 0; f[21] = 2;		/* reply */
	memcpy(f + 22, u->mac, 6);
	uint32_t mine = htonl(u->my_ip);
	memcpy(f + 28, &mine, 4);
	memcpy(f + 32, to_mac, 6);
	memcpy(f + 38, spa, 4);
	queue(u, f, 42);
}

static int utun_open(char *name, size_t len)
{
	struct sockaddr_ctl addr = {};
	struct ctl_info info = {};
	int fd, unit = 0;
	socklen_t slen = (socklen_t) len;

	fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
	if (fd < 0)
		return -1;
	snprintf(info.ctl_name, sizeof(info.ctl_name), "%s", UTUN_CONTROL_NAME);
	if (ioctl(fd, CTLIOCGINFO, &info)) {
		close(fd);
		return -1;
	}
	addr.sc_id = info.ctl_id;
	addr.sc_len = sizeof(addr);
	addr.sc_family = AF_SYSTEM;
	addr.ss_sysaddr = AF_SYS_CONTROL;
	addr.sc_unit = unit;
	if (connect(fd, (struct sockaddr *) &addr, sizeof(addr)) ||
	    getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &slen)) {
		close(fd);
		return -1;
	}
	/* utun_read() drains until EAGAIN: a blocking read would stop the daemon. */
	if (fcntl(fd, F_SETFL, O_NONBLOCK)) {
		close(fd);
		return -1;
	}
	return fd;
}

/* Runs route(8): the default route through the card, when asked. */
static void utun_route(struct netif_utun *u, bool add)
{
	const char *argv[7] = { "/sbin/route", "-n", add ? "add" : "delete",
				"-net", "default", "-interface", u->ifname };
	posix_spawn_file_actions_t actions;
	pid_t pid;
	int status = -1;

	posix_spawn_file_actions_init(&actions);
	if (posix_spawn(&pid, argv[0], &actions, NULL, (char *const *) argv, environ)) {
		posix_spawn_file_actions_destroy(&actions);
		return;
	}
	posix_spawn_file_actions_destroy(&actions);
	while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
		;
	if (WIFEXITED(status) && WEXITSTATUS(status))
		say(u, "route %s default via %s failed", add ? "add" : "delete", u->ifname);
}

static void utun_destroy(struct netif *n)
{
	struct netif_utun *u = (struct netif_utun *) n;

	if (u->default_route)
		utun_route(u, false);
	if (u->fd >= 0)
		close(u->fd);
	free(u);
}

static int utun_fd(struct netif *n)
{
	return ((struct netif_utun *) n)->fd;
}

/* Host packets: put an Ethernet header on them and hand them to the radio. */
static bool utun_read(struct netif *n, int max, netif_tx_cb tx, void *ctx)
{
	struct netif_utun *u = (struct netif_utun *) n;
	bool more = false;

	for (int i = 0; i < max; i++) {
		uint8_t buf[2048];
		ssize_t got = read(u->fd, buf, sizeof(buf));

		if (got <= 0) {
			if (got < 0 && errno == EAGAIN)
				break;
			more = false;
			break;
		}
		if (got < 5)
			continue;
		uint32_t family;
		uint8_t f[1600];

		memcpy(&family, buf, 4);
		family = ntohl(family);
		if (got > (ssize_t) sizeof(f) - 14)
			continue;
		if (!u->have_gw) {
			arp_request(u);
			more = true;
			continue;
		}
		ether(f, u->gw_mac, u->mac, family == 30 ? 0x86dd : 0x0800);
		memcpy(f + 14, buf + 4, (size_t) got - 4);
		tx(ctx, f, 14 + (size_t) got - 4);
	}
	return more;
}

/* Radio frames: ARP for us, or an IP packet for the host. */
static void utun_input(struct netif *n, const uint8_t *frame, size_t len)
{
	struct netif_utun *u = (struct netif_utun *) n;
	uint16_t type;

	if (len < 14)
		return;
	type = (uint16_t) ((frame[12] << 8) | frame[13]);
	if (type == 0x0806 && len >= 42) {
		const uint8_t *arp = frame + 14;
		uint32_t spa, tpa;
		uint16_t op = (uint16_t) ((arp[6] << 8) | arp[7]);

		memcpy(&spa, arp + 14, 4);
		memcpy(&tpa, arp + 24, 4);
		if (op == 1 && ntohl(tpa) == u->my_ip && u->my_ip) {
			arp_reply(u, arp + 8, arp + 14);
		} else if (op == 2 && ntohl(spa) == u->gw_ip) {
			memcpy(u->gw_mac, arp + 8, 6);
			u->have_gw = true;
			say(u, "gateway %08x is at %02x:%02x:%02x:%02x:%02x:%02x",
			    u->gw_ip, u->gw_mac[0], u->gw_mac[1], u->gw_mac[2],
			    u->gw_mac[3], u->gw_mac[4], u->gw_mac[5]);
		}
		return;
	}
	if (type != 0x0800 && type != 0x86dd)
		return;
	uint8_t buf[2048];
	uint32_t net = htonl(type == 0x86dd ? 30 : 2);	/* address family */
	if (len - 14 > sizeof(buf) - 4)
		return;
	memcpy(buf, &net, 4);
	memcpy(buf + 4, frame + 14, len - 14);
	if (write(u->fd, buf, len - 14 + 4) < 0)
		say(u, "cannot write to %s: %s", u->ifname, strerror(errno));
}

/* Reconfigures the utun with the lease the access point handed out. */
static void utun_configure(struct netif *n, const char *addr, const char *mask,
			   const char *gw)
{
	struct netif_utun *u = (struct netif_utun *) n;
	struct in_addr in;
	const char *argv[7] = { "/sbin/ifconfig", u->ifname, "inet", addr, gw, "up", NULL };

	(void) mask;
	if (inet_aton(addr, &in))
		u->my_ip = ntohl(in.s_addr);
	if (inet_aton(gw, &in))
		u->gw_ip = ntohl(in.s_addr);
	if (ifconfig(u->ifname, addr, gw))
		say(u, "cannot set %s to %s", u->ifname, addr);
	else
		say(u, "%s is now %s (gateway %s)", u->ifname, addr, gw);
	if (!u->default_route && getenv("MT76_ROUTE_DEFAULT") &&
	    !strcmp(getenv("MT76_ROUTE_DEFAULT"), "1")) {
		utun_route(u, true);
		u->default_route = true;
	}
	(void) argv;
}

static void utun_set_link(struct netif *n, bool up)
{
	(void) n;
	(void) up;
}

static uint64_t utun_tick(struct netif *n, uint64_t now, netif_tx_cb tx, void *ctx)
{
	struct netif_utun *u = (struct netif_utun *) n;

	while (u->out_len) {
		unsigned int i = u->out_head;

		tx(ctx, u->out[i].f, u->out[i].len);
		u->out_head = (u->out_head + 1) % ARP_QUEUE;
		u->out_len--;
	}
	if (!u->have_gw && u->gw_ip && now - u->last_arp >= ARP_RETRY_MS) {
		u->last_arp = now;
		arp_request(u);
	}
	return now + ARP_RETRY_MS;
}

static void utun_status(struct netif *n, char *buf, size_t len)
{
	struct netif_utun *u = (struct netif_utun *) n;

	snprintf(buf, len, "netif=utun\nifname=%s\n", u->ifname);
}

static const struct netif_ops utun_ops = {
	.name = "utun",
	.destroy = utun_destroy,
	.fd = utun_fd,
	.read = utun_read,
	.input = utun_input,
	.set_link = utun_set_link,
	.configure = utun_configure,
	.tick = utun_tick,
	.status = utun_status,
};

struct netif *netif_utun_create(const uint8_t mac[6], netif_log_cb log,
				char *err, size_t errlen)
{
	const char *a = getenv("MT76_UTUN_ADDR"), *g = getenv("MT76_UTUN_GW");
	struct netif_utun *u;
	struct in_addr in;

	if (geteuid()) {
		snprintf(err, errlen, "the utun backend needs root");
		return NULL;
	}
	if (!a || !g || inet_aton(a, &in) == 0 || inet_aton(g, &in) == 0) {
		snprintf(err, errlen, "set MT76_UTUN_ADDR and MT76_UTUN_GW (IPv4)");
		return NULL;
	}
	u = calloc(1, sizeof(*u));
	if (!u)
		return NULL;
	u->n.ops = &utun_ops;
	u->log = log;
	u->fd = utun_open(u->ifname, sizeof(u->ifname));
	if (u->fd < 0) {
		snprintf(err, errlen, "cannot create a utun interface");
		free(u);
		return NULL;
	}
	memcpy(u->mac, mac, 6);
	inet_aton(a, &in);
	u->my_ip = ntohl(in.s_addr);
	inet_aton(g, &in);
	u->gw_ip = ntohl(in.s_addr);
	if (ifconfig(u->ifname, a, g)) {
		snprintf(err, errlen, "cannot configure %s", u->ifname);
		utun_destroy(&u->n);
		return NULL;
	}
	say(u, "interface %s is ready (address %s, gateway %s)", u->ifname, a, g);
	return &u->n;
}
