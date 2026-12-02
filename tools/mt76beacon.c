/* SPDX-License-Identifier: GPL-3.0-or-later */
/* AP step 1: software beacons and probe responses, to check visibility. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "mt_dev.h"
#include "mt_usb.h"

#define SSID "A6210-TEST"
#define CHAN 6
#define FREQ 2437

static mt_dev *volatile dev;
static uint8_t mac[6], peer[6];
static volatile int probe_pending;
static long probes;
static uint8_t auth_peer[6], assoc_peer[6];
static volatile int auth_pending, assoc_pending;
static volatile long data_frames;

static void log_sta(const char *what, const uint8_t *a)
{
	printf("%s %02x:%02x:%02x:%02x:%02x:%02x\n", what, a[0], a[1], a[2], a[3], a[4], a[5]);
	fflush(stdout);
}

/* Open system authentication and association, no data path yet. */
static void send_reply(uint8_t subtype, const uint8_t *dst)
{
	static const uint8_t auth[] = { 0, 0, 2, 0, 0, 0 };
	static const uint8_t assoc[] = { 0x01, 0x04, 0, 0, 0x01, 0xc0,
		1, 8, 0x8c, 0x12, 0x98, 0x24, 0xb0, 0x48, 0x60, 0x6c };
	uint8_t f[64] = { subtype };
	size_t n = subtype == 0xb0 ? sizeof(auth) : sizeof(assoc);

	memcpy(f + 4, dst, 6);
	memcpy(f + 10, mac, 6);
	memcpy(f + 16, mac, 6);
	memcpy(f + 24, subtype == 0xb0 ? auth : assoc, n);
	struct mt_tx_params p = { .ac = MT_AC_VO,
		.rate = { .phy = MT_PHY_OFDM, .mcs = 0, .nss = 1 }, .assign_seq = true };
	int r = mt_dev_tx(dev, f, 24 + n, &p);
	log_sta(r ? "echec envoi vers" : subtype == 0xb0 ? "auth acceptee" : "association acceptee", dst);
}

static void on_rx(void *ctx, const uint8_t *data, size_t len)
{
	uint8_t buf[16384];
	struct mt_rx_info rx;
	(void)ctx;
	if (!dev || len > sizeof(buf))
		return;
	memcpy(buf, data, len);
	if (mt_dev_parse_rx(dev, buf, len, &rx) || rx.len < 26)
		return;
	if (!memcmp(rx.frame + 4, mac, 6)) {	/* addressed to us */
		if (rx.frame[0] == 0xb0 && rx.len >= 30 && rx.frame[24] == 0) {
			memcpy(auth_peer, rx.frame + 10, 6);
			auth_pending = 1;
		} else if (rx.frame[0] == 0x00) {
			memcpy(assoc_peer, rx.frame + 10, 6);
			assoc_pending = 1;
		} else if ((rx.frame[0] & 0x0c) == 0x08 && !(rx.frame[0] & 0x40)) {
			data_frames++;
		} else if (rx.frame[0] == 0xa0 || rx.frame[0] == 0xc0) {
			log_sta("deconnexion de", rx.frame + 10);
		}
	}
	if (rx.frame[0] != 0x40)
		return;
	const uint8_t *ie = rx.frame + 24;	/* first IE: SSID */
	if (ie[0] != 0 || (size_t)26 + ie[1] > rx.len)
		return;
	if (ie[1] && (ie[1] != strlen(SSID) || memcmp(ie + 2, SSID, ie[1])))
		return;
	memcpy(peer, rx.frame + 10, 6);
	probe_pending = 1;
}

static int send_mgmt(uint8_t subtype, const uint8_t *dst)
{
	static const uint8_t rates[] = { 1, 8, 0x8c, 0x12, 0x98, 0x24, 0xb0, 0x48, 0x60, 0x6c };
	uint8_t f[128] = { subtype };
	struct timespec ts;
	size_t n = 24;

	memcpy(f + 4, dst, 6);
	memcpy(f + 10, mac, 6);
	memcpy(f + 16, mac, 6);
	clock_gettime(CLOCK_MONOTONIC, &ts);
	uint64_t tsf = (uint64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
	for (int i = 0; i < 8; i++)
		f[n++] = tsf >> (8 * i);
	f[n++] = 100; f[n++] = 0;	/* beacon interval */
	f[n++] = 0x01; f[n++] = 0x04;	/* ESS, short slot */
	f[n++] = 0; f[n++] = strlen(SSID);
	memcpy(f + n, SSID, strlen(SSID)); n += strlen(SSID);
	memcpy(f + n, rates, sizeof(rates)); n += sizeof(rates);
	f[n++] = 3; f[n++] = 1; f[n++] = CHAN;
	if (subtype == 0x80) {		/* TIM */
		static const uint8_t tim[] = { 5, 4, 0, 1, 0, 0 };
		memcpy(f + n, tim, sizeof(tim)); n += sizeof(tim);
	}
	struct mt_tx_params p = {
		.ac = MT_AC_VO,
		.rate = { .phy = MT_PHY_OFDM, .mcs = 0, .nss = 1 },
		.no_ack = subtype == 0x80,
		.assign_seq = true,
	};
	return mt_dev_tx(dev, f, n, &p);
}

int main(int argc, char **argv)
{
	int seconds = argc > 1 ? atoi(argv[1]) : 120, ret;
	static const uint8_t bcast[6] = { 255, 255, 255, 255, 255, 255 };
	mt_usb *usb = NULL;
	mt_dev *d = NULL;
	char err[256] = "";
	long sent = 0, failed = 0;

	if (mt_usb_open(&usb, err, sizeof(err))) {
		fprintf(stderr, "USB: %s\n", err);
		return 1;
	}
	if (mt_dev_open(&d, usb, "firmware", on_rx, NULL, err, sizeof(err))) {
		fprintf(stderr, "device: %s\n", err);
		mt_usb_close(usb);
		return 1;
	}
	mt_dev_macaddr(d, mac);
	if ((ret = mt_dev_start(d)) ||
	    (ret = mt_dev_set_channel(d, FREQ, MT_WIDTH_20, FREQ, false))) {
		fprintf(stderr, "start: %d\n", ret);
		goto out;
	}
	dev = d;
	printf("%s: emission canal %d, %d s\n", mt_usb_description(usb), CHAN, seconds);
	fflush(stdout);
	for (long i = 0; i < seconds * 10L && !mt_dev_gone(d); i++) {
		struct mt_tx_status st;
		if (send_mgmt(0x80, bcast)) failed++; else sent++;
		for (int j = 0; j < 20; j++) {
			if (auth_pending) {
				auth_pending = 0;
				send_reply(0xb0, auth_peer);
			}
			if (assoc_pending) {
				assoc_pending = 0;
				send_reply(0x10, assoc_peer);
			}
			if (probe_pending) {
				probe_pending = 0;
				send_mgmt(0x50, peer);
				probes++;
			}
			usleep(5000);
		}
		while (mt_dev_read_tx_status(d, &st))
			;
		if (i % 10 == 0)
			mt_dev_mac_check(d);
	}
out:
	dev = NULL;
	printf("balises envoyees %ld, echecs %ld, reponses probe %ld, trames de donnees recues %ld\n", sent, failed, probes, data_frames);
	mt_dev_close(d);
	mt_usb_close(usb);
	return ret ? 1 : 0;
}
