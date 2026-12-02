/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The card mode DHCP client, driven by synthetic replies. */
#include <stdio.h>
#include <string.h>

#include "test.h"
#include "../daemon/wpa/dhcp_client.h"

int test_checks, test_failures;

static uint8_t last_tx[512];
static size_t last_len;
static int tx_count;
static char bound_ip[32], bound_mask[32], bound_gw[32], bound_dns[32];
static int bound_count;

static void tx(void *ctx, const uint8_t *frame, size_t len)
{
	(void) ctx;
	memcpy(last_tx, frame, len);
	last_len = len;
	tx_count++;
}

static void bound(void *ctx, const char *ip, const char *mask, const char *gw,
		  const char *dns)
{
	(void) ctx;
	snprintf(bound_ip, sizeof(bound_ip), "%s", ip);
	snprintf(bound_mask, sizeof(bound_mask), "%s", mask);
	snprintf(bound_gw, sizeof(bound_gw), "%s", gw);
	snprintf(bound_dns, sizeof(bound_dns), "%s", dns);
	bound_count++;
}

static uint32_t bootp_xid(void)
{
	const uint8_t *b = last_tx + 14 + 20 + 8;

	return (uint32_t) b[4] << 24 | (uint32_t) b[5] << 16 |
	       (uint32_t) b[6] << 8 | b[7];
}

/* eth + ip + udp + bootp, one reply of the given type. */
static size_t reply(uint8_t *f, uint32_t xid, uint8_t type, uint32_t yiaddr,
		    uint32_t router)
{
	size_t n = 240;

	memset(f, 0, 14 + 20 + 8 + 300);
	memset(f, 0xff, 6);			/* to us, broadcast is fine */
	f[6] = 0x02;				/* from the access point */
	f[12] = 0x08; f[13] = 0x00;
	uint8_t *ip = f + 14, *udp = ip + 20, *b = udp + 8;

	ip[0] = 0x45;
	ip[9] = 17;
	ip[12] = 192; ip[13] = 168; ip[14] = 77; ip[15] = 1;
	ip[16] = 255; ip[17] = 255; ip[18] = 255; ip[19] = 255;
	udp[0] = 0; udp[1] = 67; udp[2] = 0; udp[3] = 68;
	uint16_t ulen = 8 + 300;
	udp[4] = ulen >> 8; udp[5] = ulen;
	b[0] = 2;				/* BOOTREPLY */
	b[1] = 1; b[2] = 6;
	b[4] = xid >> 24; b[5] = xid >> 16; b[6] = xid >> 8; b[7] = xid;
	b[16] = yiaddr >> 24; b[17] = yiaddr >> 16; b[18] = yiaddr >> 8; b[19] = yiaddr;
	b[236] = 0x63; b[237] = 0x82; b[238] = 0x53; b[239] = 0x63;
	b[n++] = 53; b[n++] = 1; b[n++] = type;
	b[n++] = 1; b[n++] = 4; b[n++] = 255; b[n++] = 255; b[n++] = 255; b[n++] = 0;
	b[n++] = 3; b[n++] = 4;
	b[n++] = router >> 24; b[n++] = router >> 16; b[n++] = router >> 8; b[n++] = router;
	b[n++] = 6; b[n++] = 4; b[n++] = 1; b[n++] = 1; b[n++] = 1; b[n++] = 1;
	b[n++] = 54; b[n++] = 4;
	b[n++] = router >> 24; b[n++] = router >> 16; b[n++] = router >> 8; b[n++] = router;
	b[n++] = 255;
	return 14 + 20 + 8 + n;
}

int main(void)
{
	static const uint8_t mac[6] = { 0x9c, 0xc9, 0xeb, 0x29, 0xe7, 0x01 };
	struct dhcp_client *c = dhcp_new(mac, tx, bound, NULL);
	uint8_t f[400];
	uint32_t xid;

	CHECK(c != NULL);
	dhcp_start(c, 1000);
	CHECK(tx_count == 1);
	CHECK(last_len > 240);
	CHECK(last_tx[12] == 0x08 && last_tx[13] == 0x00);
	xid = bootp_xid();
	CHECK(last_tx[14 + 20 + 8] == 1);	/* BOOTREQUEST */
	CHECK(last_tx[14 + 20 + 8 + 240 + 2] == 1);	/* DHCPDISCOVER */

	CHECK(dhcp_input(c, f, reply(f, xid, 2, 0xc0a84d0aU, 0xc0a84d01U)) == true);
	CHECK(tx_count == 2);			/* a REQUEST went out */
	CHECK(bound_count == 0);

	CHECK(dhcp_input(c, f, reply(f, xid, 5, 0xc0a84d0aU, 0xc0a84d01U)) == true);
	CHECK(bound_count == 1);
	CHECK(strcmp(bound_ip, "192.168.77.10") == 0);
	CHECK(strcmp(bound_mask, "255.255.255.0") == 0);
	CHECK(strcmp(bound_gw, "192.168.77.1") == 0);
	CHECK(strcmp(bound_dns, "1.1.1.1") == 0);

	/* A reply for another transaction is ignored. */
	CHECK(dhcp_input(c, f, reply(f, xid ^ 1, 5, 0xc0a84d0bU, 0xc0a84d01U)) == false);
	CHECK(bound_count == 1);

	dhcp_free(c);
	printf("dhcp: %d checks, %d failures\n", test_checks, test_failures);
	return test_failures != 0;
}
