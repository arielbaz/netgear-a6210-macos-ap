/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * A small DHCP client for the Wi-Fi card mode: the access point on the other
 * side gives the address, the gateway and the DNS server. It speaks BOOTP over
 * UDP on the 802.11 link, one frame at a time.
 */
#ifndef MT76_DHCP_CLIENT_H
#define MT76_DHCP_CLIENT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct dhcp_client;

/* Called with a ready-made Ethernet frame to put on the air. */
typedef void (*dhcp_tx_cb)(void *ctx, const uint8_t *frame, size_t len);
/* Called once a lease is bound, with dotted-quad strings. */
typedef void (*dhcp_bound_cb)(void *ctx, const char *ip, const char *mask,
			      const char *gw, const char *dns);

struct dhcp_client *dhcp_new(const uint8_t mac[6], dhcp_tx_cb tx,
			     dhcp_bound_cb bound, void *ctx);
void dhcp_free(struct dhcp_client *c);
/* Starts (or restarts) the exchange: DISCOVER now, retries on tick. */
void dhcp_start(struct dhcp_client *c, uint64_t now_ms);
void dhcp_stop(struct dhcp_client *c);
/* Retransmits while selecting. Returns the next deadline in ms, or 0. */
uint64_t dhcp_tick(struct dhcp_client *c, uint64_t now_ms);
/* True when the frame was a DHCP reply for us (consumed). */
bool dhcp_input(struct dhcp_client *c, const uint8_t *frame, size_t len);

#endif
