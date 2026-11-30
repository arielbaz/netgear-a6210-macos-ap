/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * A small transmit rate controller driven by the hardware's TX status FIFO:
 * step down when attempts keep failing, probe one step up when they succeed.
 */
#ifndef MT76_OSX_RATE_H
#define MT76_OSX_RATE_H

#include "mt_dev.h"

#define RC_MAX_RATES	24

struct rc_caps {
	bool cck_only;		/* an 802.11b access point */
	bool ht;
	bool vht;
	uint8_t nss;		/* streams usable with this peer, 1 or 2 */
	uint8_t ht_mcs[2];	/* peer's receive MCS mask */
	uint8_t vht_max_mcs[2];	/* 7, 8 or 9 per stream count */
	uint8_t width;		/* enum mt_width */
	bool sgi;		/* short guard interval at this width */
};

struct rc {
	struct mt_rate rate[RC_MAX_RATES];
	uint32_t kbps[RC_MAX_RATES];
	int n;
	int cur;
	int fallback;		/* index to return to if a probe fails, or -1 */
	uint32_t attempts;
	uint32_t successes;
	uint64_t window_start_ms;
	uint64_t next_probe_ms;
	uint32_t probe_backoff_ms;
};

uint32_t rc_rate_kbps(const struct mt_rate *r);
void rc_init(struct rc *rc, const struct rc_caps *caps, int signal,
	     uint64_t now_ms);
const struct mt_rate *rc_current(const struct rc *rc);
void rc_status(struct rc *rc, const struct mt_tx_status *st);
void rc_update(struct rc *rc, uint64_t now_ms);

#endif
