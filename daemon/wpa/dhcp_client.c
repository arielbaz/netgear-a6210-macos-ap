/* SPDX-License-Identifier: GPL-3.0-or-later */
/* See dhcp_client.h. BOOTP options are parsed leniently. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dhcp_client.h"

#define DHCP_MAGIC	0x63825363U
#define BOOTREQUEST	1
#define BOOTREPLY	2
#define DHCPDISCOVER	1
#define DHCPOFFER	2
#define DHCPREQUEST	3
#define DHCPACK		5

struct dhcp_client {
	uint8_t mac[6];
	dhcp_tx_cb tx;
	dhcp_bound_cb bound;
	void *ctx;
	uint32_t xid;
	uint32_t offered_ip, server_ip;
	uint32_t mask, gw, dns;
	uint64_t next_ms;
	int tries;
	int state;		/* 0 idle, 1 selecting, 2 requesting, 3 bound */
};

struct bootp_frame {
	uint8_t eth[14];
	uint8_t ip[20];
	uint8_t udp[8];
	uint8_t bootp[300];
};

static void put32(uint8_t *p, uint32_t v)
{
	p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v;
}

static uint32_t get32(const uint8_t *p)
{
	return ((uint32_t) p[0] << 24) | ((uint32_t) p[1] << 16) |
	       ((uint32_t) p[2] << 8) | p[3];
}

static void to_dotted(uint32_t v, char *out, size_t len)
{
	snprintf(out, len, "%u.%u.%u.%u", v >> 24, (v >> 16) & 0xff,
		 (v >> 8) & 0xff, v & 0xff);
}

static uint16_t ip_sum(const uint8_t *p, size_t len)
{
	uint32_t sum = 0;

	for (size_t i = 0; i + 1 < len; i += 2)
		sum += ((uint16_t) p[i] << 8) | p[i + 1];
	while (sum >> 16)
		sum = (sum & 0xffff) + (sum >> 16);
	return (uint16_t) ~sum;
}

static size_t build(struct dhcp_client *c, uint8_t *buf, uint8_t type,
		    uint32_t requested)
{
	struct bootp_frame f;
	size_t n = 240;
	uint8_t *b = f.bootp;

	memset(&f, 0, sizeof(f));
	memset(f.eth, 0xff, 6);
	memcpy(f.eth + 6, c->mac, 6);
	f.eth[12] = 0x08;
	f.ip[0] = 0x45;
	f.ip[8] = 64;
	f.ip[9] = 17;
	put32(f.ip + 12, 0);
	put32(f.ip + 16, 0xffffffffU);
	f.ip[10] = ip_sum(f.ip, 20) >> 8;
	f.ip[11] = ip_sum(f.ip, 20) & 0xff;
	f.udp[0] = 0; f.udp[1] = 68;	/* source port 68 */
	f.udp[2] = 0; f.udp[3] = 67;	/* destination port 67 */

	b[0] = BOOTREQUEST;
	b[1] = 1;			/* Ethernet */
	b[2] = 6;
	b[4] = c->xid >> 24; b[5] = c->xid >> 16; b[6] = c->xid >> 8; b[7] = c->xid;
	b[10] = 0x80;			/* broadcast flag */
	memcpy(b + 28, c->mac, 6);
	put32(b + 236, DHCP_MAGIC);
	b[n++] = 53; b[n++] = 1; b[n++] = type;
	if (requested) {
		b[n++] = 50; b[n++] = 4; put32(b + n, requested); n += 4;
	}
	b[n++] = 255;

	size_t total = 14 + 20 + 8 + n;
	f.udp[4] = (8 + n) >> 8; f.udp[5] = (8 + n) & 0xff;
	f.ip[2] = (20 + 8 + n) >> 8; f.ip[3] = (20 + 8 + n) & 0xff;
	memcpy(buf, &f, total);
	return total;
}

static void transmit(struct dhcp_client *c, uint8_t type, uint32_t requested)
{
	uint8_t buf[14 + 20 + 8 + 300];
	size_t len = build(c, buf, type, requested);

	fprintf(stderr, "mt76: dhcp %s sent (xid 0x%08x)\n",
		type == DHCPDISCOVER ? "discover" : "request", c->xid);
	if (c->tx)
		c->tx(c->ctx, buf, len);
}

struct dhcp_client *dhcp_new(const uint8_t mac[6], dhcp_tx_cb tx,
			     dhcp_bound_cb bound, void *ctx)
{
	struct dhcp_client *c = calloc(1, sizeof(*c));

	if (!c)
		return NULL;
	memcpy(c->mac, mac, 6);
	c->tx = tx;
	c->bound = bound;
	c->ctx = ctx;
	return c;
}

void dhcp_free(struct dhcp_client *c)
{
	free(c);
}

void dhcp_start(struct dhcp_client *c, uint64_t now_ms)
{
	if (!c)
		return;
	c->state = 1;
	c->xid = (uint32_t) now_ms ^ (uint32_t) (uintptr_t) c;
	c->tries = 0;
	c->next_ms = now_ms + 2000;
	transmit(c, DHCPDISCOVER, 0);
}

void dhcp_stop(struct dhcp_client *c)
{
	if (c)
		c->state = 0;
}

uint64_t dhcp_tick(struct dhcp_client *c, uint64_t now_ms)
{
	if (!c || c->state == 0 || c->state == 3)
		return 0;
	if (now_ms < c->next_ms)
		return c->next_ms;
	if (++c->tries > 30) {
		c->state = 0;
		return 0;
	}
	if (c->state == 2)
		transmit(c, DHCPREQUEST, c->offered_ip);
	else
		transmit(c, DHCPDISCOVER, 0);
	c->next_ms = now_ms + 3000;
	return c->next_ms;
}

/* Reads the options of a BOOTP reply. */
static void options(struct dhcp_client *c, const uint8_t *b, size_t len)
{
	size_t i = 240;

	while (i + 1 < len) {
		uint8_t code = b[i++], n;

		if (code == 255)
			break;
		if (code == 0)
			continue;
		n = b[i++];
		if (i + n > len)
			break;
		switch (code) {
		case 1: if (n >= 4) c->mask = get32(b + i); break;
		case 3: if (n >= 4) c->gw = get32(b + i); break;
		case 6: if (n >= 4) c->dns = get32(b + i); break;
		case 54: if (n >= 4) c->server_ip = get32(b + i); break;
		default: break;
		}
		i += n;
	}
}

bool dhcp_input(struct dhcp_client *c, const uint8_t *frame, size_t len)
{
	const uint8_t *ip, *udp, *b;
	char addr[16], mask[16], gw[16], dns[16];

	if (!c || c->state == 0 || len < 14 + 20 + 8 + 240)
		return false;
	if (frame[12] != 0x08 || frame[13] != 0x00)
		return false;
	ip = frame + 14;
	if (ip[9] != 17)
		return false;
	size_t ihl = (size_t) (ip[0] & 0x0f) * 4;
	if (ihl < 20 || 14 + ihl + 8 + 240 > len)
		return false;
	udp = ip + ihl;
	if (((udp[0] << 8) | udp[1]) != 67 || ((udp[2] << 8) | udp[3]) != 68)
		return false;
	b = udp + 8;
	if (b[0] != BOOTREPLY || get32(b + 4) != c->xid ||
	    get32(b + 236) != DHCP_MAGIC)
		return false;
	uint8_t type = 0;
	for (size_t i = 240; i + 2 < len; ) {
		if (b[i] == 53) {
			type = b[i + 2];
			break;
		}
		if (b[i] == 255 || b[i] == 0) {
			i++;
			continue;
		}
		i += 2 + b[i + 1];
	}
	options(c, b, len - (size_t) (b - frame));
	if (type == DHCPOFFER && c->state == 1 && get32(b + 16)) {
		c->offered_ip = get32(b + 16);
		c->state = 2;
		c->next_ms = 0;	/* request immediately */
		c->tries = 0;
		transmit(c, DHCPREQUEST, c->offered_ip);
		c->next_ms = 0;
		return true;
	}
	if (type == DHCPACK && get32(b + 16)) {
		c->offered_ip = get32(b + 16);
		c->state = 3;
		if (!c->mask)
			c->mask = 0xffffff00U;
		if (!c->gw)
			c->gw = c->server_ip;
		to_dotted(c->offered_ip, addr, sizeof(addr));
		to_dotted(c->mask, mask, sizeof(mask));
		to_dotted(c->gw, gw, sizeof(gw));
		to_dotted(c->dns, dns, sizeof(dns));
		fprintf(stderr, "mt76: dhcp lease %s/%s gw %s dns %s\n",
			addr, mask, gw, dns);
		if (c->bound)
			c->bound(c->ctx, addr, mask, gw, dns);
		return true;
	}
	return true;
}
