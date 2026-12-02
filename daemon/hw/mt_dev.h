/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * The hardware interface the 802.11 layer uses. Everything behind it is
 * MT76x2U specific; nothing in front of it includes a Linux compat header.
 */
#ifndef MT76_OSX_DEV_H
#define MT76_OSX_DEV_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct mt_usb;
typedef struct mt_dev mt_dev;

enum mt_band { MT_BAND_2G, MT_BAND_5G };
enum mt_width { MT_WIDTH_20, MT_WIDTH_40, MT_WIDTH_80 };

struct mt_chan_info {
	enum mt_band band;
	uint8_t number;
	uint16_t freq;
	bool radar;		/* DFS channel: never transmit while scanning */
	bool no_ir;		/* do not initiate radiation: passive scan only */
	int max_power_dbm;
};

/* Access categories, numbered as the 802.11 ACI (also the hardware queue). */
enum mt_ac { MT_AC_BE, MT_AC_BK, MT_AC_VI, MT_AC_VO };

enum mt_cipher { MT_CIPHER_NONE, MT_CIPHER_TKIP, MT_CIPHER_CCMP };

enum mt_phy { MT_PHY_CCK, MT_PHY_OFDM, MT_PHY_HT, MT_PHY_VHT };

struct mt_rate {
	uint8_t phy;	/* enum mt_phy */
	uint8_t mcs;	/* CCK 0-3, OFDM 0-7, HT 0-15, VHT 0-9 */
	uint8_t nss;	/* 1 or 2; implied by mcs for HT */
	uint8_t bw;	/* enum mt_width */
	bool sgi;
};

struct mt_tx_params {
	enum mt_ac ac;
	struct mt_rate rate;
	uint8_t wcid;		/* peer entry, MT_WCID_NONE for none */
	bool hw_encrypt;	/* hardware inserts the IV and the MIC */
	bool no_ack;
	bool assign_seq;	/* let hardware number the frame */
	bool ampdu;
	uint8_t ampdu_factor;
	uint8_t ampdu_density;
	bool ldpc;
	bool stbc;
};

struct mt_tx_status {
	uint8_t wcid;
	bool success;
	bool ack_required;
	bool aggregated;
	uint8_t retries;
	struct mt_rate rate;	/* the rate of the final attempt */
};

struct mt_rx_info {
	uint8_t *frame;		/* 802.11 header onwards, padding removed */
	size_t len;
	int8_t signal;		/* dBm, best chain */
	uint8_t wcid;
	bool decrypted;		/* hardware decrypted and verified it */
	bool has_pn;		/* pn is valid (IV was stripped) */
	uint64_t pn;
	uint8_t key_idx;	/* from the stripped IV, with has_pn */
	bool iv_present;	/* decrypted but the IV is still in the frame */
	bool bad_crypto;	/* ICV or MIC failure */
	struct mt_rate rate;
};

/* Station index of the associated access point. */
#define MT_WCID_AP	0
/* No station entry: group frames, or a peer that has none. */
#define MT_WCID_NONE	0xff
/*
 * Access point peers: wcid 1 to MT_WCID_STA_MAX. The hardware table has 128
 * entries; 0 is kept for the station mode (the associated access point) and
 * 247-254 are the per-interface entries.
 */
#define MT_WCID_STA_MAX	127

/*
 * Receive transfers are started before the hardware is initialised and stopped
 * only after the MAC has been shut down: the chip cannot drain its receive
 * queue otherwise, and stays stuck for the next session. rx_cb runs on the USB
 * queue and may be called before mt_dev_open() returns.
 */
typedef void (*mt_dev_rx_cb)(void *ctx, const uint8_t *data, size_t len);
/* Redirects the hardware layer's messages. Levels: error, warning, info, debug. */
void mt_dev_set_log_sink(void (*sink)(int level, const char *line));

int mt_dev_open(mt_dev **out, struct mt_usb *usb, const char *firmware_dir,
		mt_dev_rx_cb rx_cb, void *ctx, char *err, size_t errlen);
void mt_dev_close(mt_dev *d);
bool mt_dev_gone(const mt_dev *d);
void mt_dev_macaddr(const mt_dev *d, uint8_t out[6]);
void mt_dev_set_macaddr(mt_dev *d, const uint8_t addr[6]);
uint32_t mt_dev_asic_rev(const mt_dev *d);
const char *mt_dev_fw_version(const mt_dev *d);

int mt_dev_channel_count(const mt_dev *d);
void mt_dev_channel_info(const mt_dev *d, int i, struct mt_chan_info *out);
int mt_dev_find_channel(const mt_dev *d, int freq);

/* A 16-bit word of the EEPROM image, or 0xffff when the offset is invalid. */
uint16_t mt_dev_eeprom_word(mt_dev *d, unsigned offset);
/* True while the adapter's WPS push button is held down. */
bool mt_dev_wps_button(mt_dev *d);

int mt_dev_start(mt_dev *d);
void mt_dev_stop(mt_dev *d);
/* center_freq1 is the centre of the whole 20/40/80 MHz block. */
int mt_dev_set_channel(mt_dev *d, int freq, enum mt_width width,
		       int center_freq1, bool scanning);
void mt_dev_scan_done(mt_dev *d);
/* Temperature compensation and gain tracking; call once a second. */
void mt_dev_calibrate(mt_dev *d, int avg_rssi);
/* MAC hang detection; call a few times a second. */
void mt_dev_mac_check(mt_dev *d);
void mt_dev_set_monitor(mt_dev *d, bool on);

void mt_dev_set_bssid(mt_dev *d, const uint8_t *bssid);
void mt_dev_set_bss_params(mt_dev *d, bool short_slot, bool short_preamble,
			   bool cts_protection, uint16_t ht_op_mode);
void mt_dev_set_edca(mt_dev *d, enum mt_ac ac, int aifsn, int cwmin_exp,
		     int cwmax_exp, int txop_32us);
int mt_dev_sta_add(mt_dev *d, int wcid, const uint8_t addr[6]);
void mt_dev_sta_remove(mt_dev *d, int wcid);
void mt_dev_set_rx_ba(mt_dev *d, int wcid, int tid, bool on);

int mt_dev_set_key(mt_dev *d, bool pairwise, int key_idx, enum mt_cipher cipher,
		   const uint8_t *key, size_t key_len, uint64_t tx_pn, int wcid);
void mt_dev_del_key(mt_dev *d, bool pairwise, int key_idx, int wcid);

/*
 * frame is a complete 802.11 MPDU without IV, MIC or FCS. Returns 0 once the
 * frame is queued, or a negative errno.
 */
int mt_dev_tx(mt_dev *d, const uint8_t *frame, size_t len,
	      const struct mt_tx_params *p);
/* Waits for queued frames to reach the chip. */
void mt_dev_tx_flush(mt_dev *d, int timeout_ms);
/* buf is one bulk IN transfer; it is modified in place. */
int mt_dev_parse_rx(mt_dev *d, uint8_t *buf, size_t len, struct mt_rx_info *out);
bool mt_dev_read_tx_status(mt_dev *d, struct mt_tx_status *out);

#endif
