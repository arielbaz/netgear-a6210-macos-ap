/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * Android USB tethering (RNDIS), which macOS does not support: speaks RNDIS to
 * the phone with libusb and gives its Ethernet frames to the driver extension's
 * interface, where macOS runs DHCP as on any cable. Run as root.
 */
#include <libusb.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "netif.h"

#define HDR		44		/* RNDIS_PACKET_MSG header */
#define RX_SIZE		16384
#define MSG_PACKET	0x00000001
#define MSG_INIT	0x00000002
#define MSG_QUERY	0x00000004
#define MSG_SET		0x00000005
#define MSG_KEEPALIVE	0x00000008
#define COMPLETE	0x80000000u
#define OID_MAC		0x01010101
#define OID_FILTER	0x0001010e

static volatile sig_atomic_t stop;
static libusb_device_handle *usb;
static struct netif *net;
static int ctrl_if = -1, data_if = -1;
static unsigned char ep_in, ep_out;
static int ep_size = 512;
static uint32_t request_id;

static void on_signal(int s) { stop = 1; }
static void say(const char *line) { printf("%s\n", line); fflush(stdout); }

static void put32(uint8_t *p, uint32_t v)
{
	p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24;
}
static uint32_t get32(const uint8_t *p)
{
	return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24;
}

/* One control exchange; returns the completion's length, or -1. */
static int command(uint32_t type, uint8_t *msg, int len, uint8_t *reply,
		   int size)
{
	uint32_t id = ++request_id;

	put32(msg, type);
	put32(msg + 4, len);
	put32(msg + 8, id);
	if (libusb_control_transfer(usb, 0x21, 0, 0, ctrl_if, msg, len,
				    1000) != len)
		return -1;
	for (int i = 0; i < 50; i++) {
		int n;

		usleep(10000);
		n = libusb_control_transfer(usb, 0xa1, 1, 0, ctrl_if, reply,
					    size, 1000);
		if (n == LIBUSB_ERROR_NO_DEVICE)
			return -1;
		/* skip indications and stale answers */
		if (n >= 16 && get32(reply) == (type | COMPLETE) &&
		    get32(reply + 8) == id)
			return get32(reply + 12) ? -1 : n;
	}
	return -1;
}

static int negotiate(uint8_t mac[6])
{
	uint8_t msg[64], reply[1024];
	uint32_t off, len;
	int n;

	memset(msg, 0, sizeof(msg));
	put32(msg + 12, 1);		/* version 1.0 */
	put32(msg + 20, RX_SIZE);
	if (command(MSG_INIT, msg, 24, reply, sizeof(reply)) < 0)
		return -1;

	memset(msg, 0, sizeof(msg));
	put32(msg + 12, OID_MAC);
	put32(msg + 16, 48);		/* some devices want an input buffer */
	put32(msg + 20, 20);
	n = command(MSG_QUERY, msg, 28 + 48, reply, sizeof(reply));
	if (n < 24)
		return -1;
	len = get32(reply + 16);
	off = get32(reply + 20);
	if (len < 6 || off > (uint32_t)n || 8 + off + 6 > (uint32_t)n)
		return -1;
	memcpy(mac, reply + 8 + off, 6);

	memset(msg, 0, sizeof(msg));
	put32(msg + 12, OID_FILTER);
	put32(msg + 16, 4);
	put32(msg + 20, 20);
	put32(msg + 28, 0x2f);	/* directed, multicast, broadcast, promiscuous */
	return command(MSG_SET, msg, 32, reply, sizeof(reply)) < 0 ? -1 : 0;
}

/* Finds the RNDIS function: its control interface and the data one after it. */
static int match(libusb_device *dev)
{
	struct libusb_config_descriptor *cfg;
	int found = 0;

	if (libusb_get_active_config_descriptor(dev, &cfg))
		return 0;
	for (int i = 0; i + 1 < cfg->bNumInterfaces && !found; i++) {
		const struct libusb_interface_descriptor *c, *d;

		c = cfg->interface[i].altsetting;
		d = cfg->interface[i + 1].altsetting;
		if (!((c->bInterfaceClass == 0xe0 && c->bInterfaceSubClass == 1 &&
		       c->bInterfaceProtocol == 3) ||
		      (c->bInterfaceClass == 0xef && c->bInterfaceSubClass == 4 &&
		       c->bInterfaceProtocol == 1)) || d->bInterfaceClass != 0x0a)
			continue;
		ep_in = ep_out = 0;
		for (int e = 0; e < d->bNumEndpoints; e++) {
			const struct libusb_endpoint_descriptor *ep = &d->endpoint[e];

			if ((ep->bmAttributes & 3) != LIBUSB_TRANSFER_TYPE_BULK)
				continue;
			if (ep->bEndpointAddress & 0x80)
				ep_in = ep->bEndpointAddress;
			else
				ep_out = ep->bEndpointAddress;
			ep_size = ep->wMaxPacketSize;
		}
		if (ep_in && ep_out) {
			ctrl_if = c->bInterfaceNumber;
			data_if = d->bInterfaceNumber;
			found = 1;
		}
	}
	libusb_free_config_descriptor(cfg);
	return found;
}

static int open_phone(void)
{
	libusb_device **list;
	ssize_t count = libusb_get_device_list(NULL, &list);

	for (ssize_t i = 0; i < count && !usb; i++)
		if (match(list[i]) && libusb_open(list[i], &usb))
			usb = NULL;
	if (count >= 0)
		libusb_free_device_list(list, 1);
	if (!usb)
		return -1;
	if (libusb_claim_interface(usb, ctrl_if) ||
	    libusb_claim_interface(usb, data_if)) {
		say("the phone is used by another program (TetherKit?)");
		libusb_close(usb);
		usb = NULL;
		return -1;
	}
	return 0;
}

static void *receive(void *arg)
{
	static uint8_t buf[RX_SIZE];

	while (!stop) {
		int n = 0, r = libusb_bulk_transfer(usb, ep_in, buf, sizeof(buf),
						    &n, 500);

		if (r && r != LIBUSB_ERROR_TIMEOUT) {
			if (r == LIBUSB_ERROR_PIPE) {
				libusb_clear_halt(usb, ep_in);
				continue;
			}
			stop = 1;
			break;
		}
		/* a transfer may carry several packet messages */
		for (int pos = 0; pos + HDR <= n;) {
			const uint8_t *p = buf + pos;
			uint32_t len = get32(p + 4), off = get32(p + 8),
				 size = get32(p + 12);

			if (get32(p) != MSG_PACKET || len < HDR ||
			    len > (uint32_t)(n - pos) || off > len - 8 ||
			    size > len - 8 - off)
				break;
			net->ops->input(net, p + 8 + off, size);
			pos += len;
		}
	}
	return NULL;
}

static void transmit(void *ctx, const uint8_t *frame, size_t len)
{
	uint8_t buf[HDR + NETIF_FRAME_MAX + 1] = {};
	int total, done;

	if (len > NETIF_FRAME_MAX)
		return;
	put32(buf, MSG_PACKET);
	put32(buf + 4, HDR + len);
	put32(buf + 8, HDR - 8);
	put32(buf + 12, len);
	memcpy(buf + HDR, frame, len);
	total = HDR + len;
	if (total % ep_size == 0)
		total++;	/* end the transfer with a short packet */
	if (libusb_bulk_transfer(usb, ep_out, buf, total, &done, 1000) ==
	    LIBUSB_ERROR_NO_DEVICE)
		stop = 1;
}

int main(void)
{
	char err[200] = "";
	uint8_t mac[6], msg[16], reply[64];
	pthread_t thread;
	time_t last = 0;
	int failures = 0;

	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	if (libusb_init(NULL))
		return 1;
	say("waiting for a phone with USB tethering");
	while (!stop && open_phone())
		sleep(2);
	if (stop)
		return 0;
	if (negotiate(mac)) {
		say("the phone did not answer the RNDIS setup");
		return 1;
	}
	/* An interface already published keeps its first address. */
	netif_dext_mac(mac);
	net = netif_dext_create(mac, say, err, sizeof(err));
	if (!net) {
		say(err);
		return 1;
	}
	if (pthread_create(&thread, NULL, receive, NULL))
		return 1;
	net->ops->set_link(net, true);
	say("connected");
	while (!stop) {
		struct pollfd p = { .fd = net->ops->fd(net), .events = POLLIN };

		poll(&p, 1, 500);
		while (net->ops->read(net, 64, transmit, NULL) && !stop)
			;
		if (time(NULL) - last >= 5) {
			last = time(NULL);
			failures = command(MSG_KEEPALIVE, msg, 12, reply,
					   sizeof(reply)) < 0 ? failures + 1 : 0;
			if (failures >= 3)
				stop = 1;
		}
	}
	stop = 1;
	pthread_join(thread, NULL);
	net->ops->set_link(net, false);
	net->ops->destroy(net);
	libusb_release_interface(usb, data_if);
	libusb_release_interface(usb, ctrl_if);
	libusb_close(usb);
	say("disconnected");
	return 0;
}
