/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * Step 1 bring-up tool: initialise the adapter, listen on a set of channels,
 * list the networks heard and optionally save the frames to a pcap file.
 * It never transmits and needs neither root nor entitlements.
 */
#include <errno.h>
#include <getopt.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#include "mt_bus.h"
#include "mt_dev.h"
#include "mt_usb.h"

#define MAX_BSS 256

struct bss {
	uint8_t bssid[6];
	char ssid[33];
	int freq;
	int signal;
	int beacons;
};

static struct {
	pthread_mutex_t lock;
	mt_dev *dev;
	FILE *pcap;
	struct bss bss[MAX_BSS];
	int n_bss;
	int freq;
	long frames, bad;
} st = { .lock = PTHREAD_MUTEX_INITIALIZER };

static void pcap_open(const char *path)
{
	/* radiotap link type, so Wireshark shows channel and signal */
	const uint32_t hdr[] = { 0xa1b2c3d4, 0x00040002, 0, 0, 65535, 127 };

	st.pcap = fopen(path, "wb");
	if (!st.pcap) {
		perror(path);
		exit(1);
	}
	fwrite(hdr, sizeof(hdr), 1, st.pcap);
}

static void pcap_write(const struct mt_rx_info *rx, int freq)
{
	struct __attribute__((packed)) {
		uint8_t version, pad;
		uint16_t len;
		uint32_t present;
		uint16_t chan_freq, chan_flags;
		int8_t signal;
	} rt = {
		.len = sizeof(rt),
		.present = (1u << 3) | (1u << 5),
		.chan_freq = freq,
		.chan_flags = freq < 3000 ? 0x0080 : 0x0100,
		.signal = rx->signal,
	};
	struct timeval tv;
	uint32_t rec[4];

	gettimeofday(&tv, NULL);
	rec[0] = (uint32_t)tv.tv_sec;
	rec[1] = (uint32_t)tv.tv_usec;
	rec[2] = rec[3] = (uint32_t)(sizeof(rt) + rx->len);
	fwrite(rec, sizeof(rec), 1, st.pcap);
	fwrite(&rt, sizeof(rt), 1, st.pcap);
	fwrite(rx->frame, rx->len, 1, st.pcap);
}

static void note_beacon(const struct mt_rx_info *rx)
{
	const uint8_t *f = rx->frame;
	const uint8_t *ie, *end = f + rx->len;
	struct bss *b = NULL;
	char ssid[33] = "";
	int ds_channel = 0, freq = st.freq;

	if (rx->len < 36 || (f[0] != 0x80 && f[0] != 0x50))
		return;

	for (ie = f + 36; ie + 2 <= end && ie + 2 + ie[1] <= end;
	     ie += 2 + ie[1]) {
		if (ie[0] == 0 && ie[1] <= 32) {
			for (int i = 0; i < ie[1]; i++)
				ssid[i] = (ie[2 + i] >= 0x20 && ie[2 + i] != 0x7f) ?
					  ie[2 + i] : '?';
			ssid[ie[1]] = 0;
		} else if (ie[0] == 3 && ie[1] == 1) {
			ds_channel = ie[2];
		}
	}
	if (ds_channel >= 1 && ds_channel <= 13)
		freq = 2407 + 5 * ds_channel;

	for (int i = 0; i < st.n_bss; i++)
		if (!memcmp(st.bss[i].bssid, f + 16, 6))
			b = &st.bss[i];
	if (!b) {
		if (st.n_bss == MAX_BSS)
			return;
		b = &st.bss[st.n_bss++];
		memcpy(b->bssid, f + 16, 6);
		b->signal = -128;
	}
	if (ssid[0])
		memcpy(b->ssid, ssid, sizeof(ssid));
	if (rx->signal > b->signal)
		b->signal = rx->signal;
	b->freq = freq;
	b->beacons++;
}

static void on_rx(void *ctx, const uint8_t *data, size_t len)
{
	uint8_t buf[16384];
	struct mt_rx_info rx;

	(void)ctx;
	if (len > sizeof(buf))
		return;
	memcpy(buf, data, len);

	pthread_mutex_lock(&st.lock);
	if (!st.dev) {
		/* still initialising */
	} else if (mt_dev_parse_rx(st.dev, buf, len, &rx)) {
		st.bad++;
	} else {
		st.frames++;
		if (st.pcap)
			pcap_write(&rx, st.freq);
		note_beacon(&rx);
	}
	pthread_mutex_unlock(&st.lock);
}

static int cmp_signal(const void *a, const void *b)
{
	return ((const struct bss *)b)->signal - ((const struct bss *)a)->signal;
}

static void usage(void)
{
	fprintf(stderr,
		"usage: mt76probe [-f firmware_dir] [-c channel_freq_mhz] "
		"[-t dwell_ms] [-w out.pcap] [-v]\n");
	exit(2);
}

int main(int argc, char **argv)
{
	const char *fwdir = "firmware", *pcap = NULL;
	int only_freq = 0, dwell = 250, opt, ret;
	mt_usb *usb = NULL;
	char err[256] = "";
	uint8_t mac[6];

	while ((opt = getopt(argc, argv, "f:c:t:w:v")) != -1) {
		switch (opt) {
		case 'f': fwdir = optarg; break;
		case 'c': only_freq = atoi(optarg); break;
		case 't': dwell = atoi(optarg); break;
		case 'w': pcap = optarg; break;
		case 'v': mt_log_set_level(MT_LOG_DEBUG); break;
		default: usage();
		}
	}

	ret = mt_usb_open(&usb, err, sizeof(err));
	if (ret) {
		fprintf(stderr, "USB: %s\n", err);
		return 1;
	}
	printf("adapter: %s (%d Mbit/s link)\n", mt_usb_description(usb),
	       mt_usb_speed_mbps(usb));

	mt_dev *dev = NULL;

	ret = mt_dev_open(&dev, usb, fwdir, on_rx, NULL, err, sizeof(err));
	if (ret) {
		fprintf(stderr, "device: %s\n", err);
		mt_usb_close(usb);
		return 1;
	}
	pthread_mutex_lock(&st.lock);
	st.dev = dev;
	pthread_mutex_unlock(&st.lock);
	mt_dev_macaddr(st.dev, mac);
	printf("ASIC %08x, firmware %s, MAC %02x:%02x:%02x:%02x:%02x:%02x\n",
	       mt_dev_asic_rev(st.dev), mt_dev_fw_version(st.dev),
	       mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

	if (pcap)
		pcap_open(pcap);

	st.freq = only_freq ? only_freq : 2412;
	ret = mt_dev_start(st.dev);
	if (ret) {
		fprintf(stderr, "cannot start the MAC: %d\n", ret);
		goto out;
	}

	for (int i = 0; i < mt_dev_channel_count(st.dev); i++) {
		struct mt_chan_info c;
		long before;

		mt_dev_channel_info(st.dev, i, &c);
		if (only_freq && c.freq != only_freq)
			continue;

		pthread_mutex_lock(&st.lock);
		st.freq = c.freq;
		before = st.frames;
		pthread_mutex_unlock(&st.lock);

		ret = mt_dev_set_channel(st.dev, c.freq, MT_WIDTH_20, c.freq,
					 true);
		if (ret) {
			fprintf(stderr, "channel %d: tune failed: %d\n",
				c.number, ret);
			goto out;
		}
		usleep(dwell * 1000);

		pthread_mutex_lock(&st.lock);
		printf("channel %3d (%d MHz): %ld frames\n", c.number, c.freq,
		       st.frames - before);
		pthread_mutex_unlock(&st.lock);
		fflush(stdout);
		if (mt_dev_gone(st.dev)) {
			fprintf(stderr, "the adapter disappeared\n");
			ret = -ENODEV;
			break;
		}
	}

out:
	/* Receive keeps running while the MAC shuts down. */
	mt_dev_close(dev);
	mt_usb_close(usb);
	if (st.pcap)
		fclose(st.pcap);

	qsort(st.bss, st.n_bss, sizeof(st.bss[0]), cmp_signal);
	printf("\n%-32s  %-17s  %4s  %6s  %s\n", "SSID", "BSSID", "MHz",
	       "dBm", "beacons");
	for (int i = 0; i < st.n_bss; i++) {
		struct bss *b = &st.bss[i];

		printf("%-32s  %02x:%02x:%02x:%02x:%02x:%02x  %4d  %6d  %d\n",
		       b->ssid[0] ? b->ssid : "(hidden)",
		       b->bssid[0], b->bssid[1], b->bssid[2], b->bssid[3],
		       b->bssid[4], b->bssid[5], b->freq, b->signal,
		       b->beacons);
	}
	printf("%ld frames received, %ld transfers rejected, %d networks\n",
	       st.frames, st.bad, st.n_bss);
	return ret ? 1 : 0;
}
