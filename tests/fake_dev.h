/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A radio that exists only in memory, for testing the 802.11 layer. */
#ifndef FAKE_DEV_H
#define FAKE_DEV_H

#include "mt_dev.h"

#define FAKE_TXQ	128

struct fake_tx {
	uint8_t frame[2400];
	size_t len;
	struct mt_tx_params p;
	int freq;
};

/* Prefixed to the frame in the buffer handed to wlan_rx(). */
struct fake_rx_hdr {
	int8_t signal;
	bool decrypted, has_pn, bad_crypto;
	uint8_t key_idx;
	uint64_t pn;
};

struct mt_dev {
	uint8_t mac[6];
	struct fake_tx txq[FAKE_TXQ];
	int tx_head, tx_tail;
	int freq, center, width;
	bool scanning;
	bool sta;
	uint8_t sta_addr[6];
	uint8_t bssid[6];
	bool rx_ba[16];
	bool pair_key, group_key[4];
	int pair_installs, group_installs;
	int calibrations;
};

void fake_dev_init(mt_dev *d);
/* The oldest frame transmitted and not yet looked at, or NULL. */
struct fake_tx *fake_dev_pop(mt_dev *d);

#endif
