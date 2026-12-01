/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * Run-time driver loader: every function of mt_dev.h is forwarded to the
 * backend library loaded from the drivers/ folder (see mt_backend.h).
 * Generated from mt_dev.h by tools/gen_loader.py; keep the two in step.
 */
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

#include "mt_backend.h"
#include "mt_dev.h"

static void *driver;

static void *symbol(const char *name)
{
	void *p = dlsym(driver, name);

	if (!p)
		fprintf(stderr, "mt76: driver is missing %s: %s\n", name, dlerror());
	return p;
}

static int (*p_mt_dev_open)(mt_dev **out, struct mt_usb *usb, const char *firmware_dir,
		mt_dev_rx_cb rx_cb, void *ctx, char *err, size_t errlen);
static void (*p_mt_dev_close)(mt_dev *d);
static bool (*p_mt_dev_gone)(const mt_dev *d);
static void (*p_mt_dev_macaddr)(const mt_dev *d, uint8_t out[6]);
static void (*p_mt_dev_set_macaddr)(mt_dev *d, const uint8_t addr[6]);
static uint32_t (*p_mt_dev_asic_rev)(const mt_dev *d);
static int (*p_mt_dev_channel_count)(const mt_dev *d);
static void (*p_mt_dev_channel_info)(const mt_dev *d, int i, struct mt_chan_info *out);
static int (*p_mt_dev_find_channel)(const mt_dev *d, int freq);
static uint16_t (*p_mt_dev_eeprom_word)(mt_dev *d, unsigned offset);
static int (*p_mt_dev_start)(mt_dev *d);
static void (*p_mt_dev_stop)(mt_dev *d);
static int (*p_mt_dev_set_channel)(mt_dev *d, int freq, enum mt_width width,
		       int center_freq1, bool scanning);
static void (*p_mt_dev_scan_done)(mt_dev *d);
static void (*p_mt_dev_calibrate)(mt_dev *d, int avg_rssi);
static void (*p_mt_dev_mac_check)(mt_dev *d);
static void (*p_mt_dev_set_monitor)(mt_dev *d, bool on);
static void (*p_mt_dev_set_bssid)(mt_dev *d, const uint8_t *bssid);
static void (*p_mt_dev_set_bss_params)(mt_dev *d, bool short_slot, bool short_preamble,
			   bool cts_protection, uint16_t ht_op_mode);
static void (*p_mt_dev_set_edca)(mt_dev *d, enum mt_ac ac, int aifsn, int cwmin_exp,
		     int cwmax_exp, int txop_32us);
static int (*p_mt_dev_sta_add)(mt_dev *d, int wcid, const uint8_t addr[6]);
static void (*p_mt_dev_sta_remove)(mt_dev *d, int wcid);
static void (*p_mt_dev_set_rx_ba)(mt_dev *d, int wcid, int tid, bool on);
static int (*p_mt_dev_set_key)(mt_dev *d, bool pairwise, int key_idx, enum mt_cipher cipher,
		   const uint8_t *key, size_t key_len, uint64_t tx_pn, int wcid);
static void (*p_mt_dev_del_key)(mt_dev *d, bool pairwise, int key_idx, int wcid);
static int (*p_mt_dev_tx)(mt_dev *d, const uint8_t *frame, size_t len,
	      const struct mt_tx_params *p);
static void (*p_mt_dev_tx_flush)(mt_dev *d, int timeout_ms);
static int (*p_mt_dev_parse_rx)(mt_dev *d, uint8_t *buf, size_t len, struct mt_rx_info *out);
static bool (*p_mt_dev_read_tx_status)(mt_dev *d, struct mt_tx_status *out);

int mt_loader_open(const char *dir)
{
	const struct mt_backend *(*entry)(void);
	const struct mt_backend *b;
	char path[512];

	snprintf(path, sizeof(path), "%s/mt7612u.dylib", dir);
	driver = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (!driver) {
		fprintf(stderr, "mt76: cannot load %s: %s\n", path, dlerror());
		return -1;
	}
	entry = (const struct mt_backend *(*)(void)) dlsym(driver, MT_BACKEND_ENTRY);
	b = entry ? entry() : 0;
	if (!b || b->abi != MT_BACKEND_ABI) {
		fprintf(stderr, "mt76: %s is not a driver for this daemon\n", path);
		dlclose(driver);
		driver = 0;
		return -1;
	}
	fprintf(stderr, "mt76: driver %s loaded\n", b->name);
	p_mt_dev_open = (int (*)(mt_dev **out, struct mt_usb *usb, const char *firmware_dir,
		mt_dev_rx_cb rx_cb, void *ctx, char *err, size_t errlen)) symbol("mt_dev_open");
	p_mt_dev_close = (void (*)(mt_dev *d)) symbol("mt_dev_close");
	p_mt_dev_gone = (bool (*)(const mt_dev *d)) symbol("mt_dev_gone");
	p_mt_dev_macaddr = (void (*)(const mt_dev *d, uint8_t out[6])) symbol("mt_dev_macaddr");
	p_mt_dev_set_macaddr = (void (*)(mt_dev *d, const uint8_t addr[6])) symbol("mt_dev_set_macaddr");
	p_mt_dev_asic_rev = (uint32_t (*)(const mt_dev *d)) symbol("mt_dev_asic_rev");
	p_mt_dev_channel_count = (int (*)(const mt_dev *d)) symbol("mt_dev_channel_count");
	p_mt_dev_channel_info = (void (*)(const mt_dev *d, int i, struct mt_chan_info *out)) symbol("mt_dev_channel_info");
	p_mt_dev_find_channel = (int (*)(const mt_dev *d, int freq)) symbol("mt_dev_find_channel");
	p_mt_dev_eeprom_word = (uint16_t (*)(mt_dev *d, unsigned offset)) symbol("mt_dev_eeprom_word");
	p_mt_dev_start = (int (*)(mt_dev *d)) symbol("mt_dev_start");
	p_mt_dev_stop = (void (*)(mt_dev *d)) symbol("mt_dev_stop");
	p_mt_dev_set_channel = (int (*)(mt_dev *d, int freq, enum mt_width width,
		       int center_freq1, bool scanning)) symbol("mt_dev_set_channel");
	p_mt_dev_scan_done = (void (*)(mt_dev *d)) symbol("mt_dev_scan_done");
	p_mt_dev_calibrate = (void (*)(mt_dev *d, int avg_rssi)) symbol("mt_dev_calibrate");
	p_mt_dev_mac_check = (void (*)(mt_dev *d)) symbol("mt_dev_mac_check");
	p_mt_dev_set_monitor = (void (*)(mt_dev *d, bool on)) symbol("mt_dev_set_monitor");
	p_mt_dev_set_bssid = (void (*)(mt_dev *d, const uint8_t *bssid)) symbol("mt_dev_set_bssid");
	p_mt_dev_set_bss_params = (void (*)(mt_dev *d, bool short_slot, bool short_preamble,
			   bool cts_protection, uint16_t ht_op_mode)) symbol("mt_dev_set_bss_params");
	p_mt_dev_set_edca = (void (*)(mt_dev *d, enum mt_ac ac, int aifsn, int cwmin_exp,
		     int cwmax_exp, int txop_32us)) symbol("mt_dev_set_edca");
	p_mt_dev_sta_add = (int (*)(mt_dev *d, int wcid, const uint8_t addr[6])) symbol("mt_dev_sta_add");
	p_mt_dev_sta_remove = (void (*)(mt_dev *d, int wcid)) symbol("mt_dev_sta_remove");
	p_mt_dev_set_rx_ba = (void (*)(mt_dev *d, int wcid, int tid, bool on)) symbol("mt_dev_set_rx_ba");
	p_mt_dev_set_key = (int (*)(mt_dev *d, bool pairwise, int key_idx, enum mt_cipher cipher,
		   const uint8_t *key, size_t key_len, uint64_t tx_pn, int wcid)) symbol("mt_dev_set_key");
	p_mt_dev_del_key = (void (*)(mt_dev *d, bool pairwise, int key_idx, int wcid)) symbol("mt_dev_del_key");
	p_mt_dev_tx = (int (*)(mt_dev *d, const uint8_t *frame, size_t len,
	      const struct mt_tx_params *p)) symbol("mt_dev_tx");
	p_mt_dev_tx_flush = (void (*)(mt_dev *d, int timeout_ms)) symbol("mt_dev_tx_flush");
	p_mt_dev_parse_rx = (int (*)(mt_dev *d, uint8_t *buf, size_t len, struct mt_rx_info *out)) symbol("mt_dev_parse_rx");
	p_mt_dev_read_tx_status = (bool (*)(mt_dev *d, struct mt_tx_status *out)) symbol("mt_dev_read_tx_status");
	return 0;
}

void mt_loader_close(void)
{
	if (driver)
		dlclose(driver);
	driver = 0;
}

int mt_dev_open(mt_dev **out, struct mt_usb *usb, const char *firmware_dir,
		mt_dev_rx_cb rx_cb, void *ctx, char *err, size_t errlen)
{
	return p_mt_dev_open ? p_mt_dev_open(out, usb, firmware_dir, rx_cb, ctx, err, errlen) : (int) 0;
}

void mt_dev_close(mt_dev *d)
{
	if (p_mt_dev_close)
		p_mt_dev_close(d);
}

bool mt_dev_gone(const mt_dev *d)
{
	return p_mt_dev_gone ? p_mt_dev_gone(d) : (bool) 0;
}

void mt_dev_macaddr(const mt_dev *d, uint8_t out[6])
{
	if (p_mt_dev_macaddr)
		p_mt_dev_macaddr(d, out);
}

void mt_dev_set_macaddr(mt_dev *d, const uint8_t addr[6])
{
	if (p_mt_dev_set_macaddr)
		p_mt_dev_set_macaddr(d, addr);
}

uint32_t mt_dev_asic_rev(const mt_dev *d)
{
	return p_mt_dev_asic_rev ? p_mt_dev_asic_rev(d) : (uint32_t) 0;
}

int mt_dev_channel_count(const mt_dev *d)
{
	return p_mt_dev_channel_count ? p_mt_dev_channel_count(d) : (int) 0;
}

void mt_dev_channel_info(const mt_dev *d, int i, struct mt_chan_info *out)
{
	if (p_mt_dev_channel_info)
		p_mt_dev_channel_info(d, i, out);
}

int mt_dev_find_channel(const mt_dev *d, int freq)
{
	return p_mt_dev_find_channel ? p_mt_dev_find_channel(d, freq) : (int) 0;
}

uint16_t mt_dev_eeprom_word(mt_dev *d, unsigned offset)
{
	return p_mt_dev_eeprom_word ? p_mt_dev_eeprom_word(d, offset) : (uint16_t) 0;
}

int mt_dev_start(mt_dev *d)
{
	return p_mt_dev_start ? p_mt_dev_start(d) : (int) 0;
}

void mt_dev_stop(mt_dev *d)
{
	if (p_mt_dev_stop)
		p_mt_dev_stop(d);
}

int mt_dev_set_channel(mt_dev *d, int freq, enum mt_width width,
		       int center_freq1, bool scanning)
{
	return p_mt_dev_set_channel ? p_mt_dev_set_channel(d, freq, width, center_freq1, scanning) : (int) 0;
}

void mt_dev_scan_done(mt_dev *d)
{
	if (p_mt_dev_scan_done)
		p_mt_dev_scan_done(d);
}

void mt_dev_calibrate(mt_dev *d, int avg_rssi)
{
	if (p_mt_dev_calibrate)
		p_mt_dev_calibrate(d, avg_rssi);
}

void mt_dev_mac_check(mt_dev *d)
{
	if (p_mt_dev_mac_check)
		p_mt_dev_mac_check(d);
}

void mt_dev_set_monitor(mt_dev *d, bool on)
{
	if (p_mt_dev_set_monitor)
		p_mt_dev_set_monitor(d, on);
}

void mt_dev_set_bssid(mt_dev *d, const uint8_t *bssid)
{
	if (p_mt_dev_set_bssid)
		p_mt_dev_set_bssid(d, bssid);
}

void mt_dev_set_bss_params(mt_dev *d, bool short_slot, bool short_preamble,
			   bool cts_protection, uint16_t ht_op_mode)
{
	if (p_mt_dev_set_bss_params)
		p_mt_dev_set_bss_params(d, short_slot, short_preamble, cts_protection, ht_op_mode);
}

void mt_dev_set_edca(mt_dev *d, enum mt_ac ac, int aifsn, int cwmin_exp,
		     int cwmax_exp, int txop_32us)
{
	if (p_mt_dev_set_edca)
		p_mt_dev_set_edca(d, ac, aifsn, cwmin_exp, cwmax_exp, txop_32us);
}

int mt_dev_sta_add(mt_dev *d, int wcid, const uint8_t addr[6])
{
	return p_mt_dev_sta_add ? p_mt_dev_sta_add(d, wcid, addr) : (int) 0;
}

void mt_dev_sta_remove(mt_dev *d, int wcid)
{
	if (p_mt_dev_sta_remove)
		p_mt_dev_sta_remove(d, wcid);
}

void mt_dev_set_rx_ba(mt_dev *d, int wcid, int tid, bool on)
{
	if (p_mt_dev_set_rx_ba)
		p_mt_dev_set_rx_ba(d, wcid, tid, on);
}

int mt_dev_set_key(mt_dev *d, bool pairwise, int key_idx, enum mt_cipher cipher,
		   const uint8_t *key, size_t key_len, uint64_t tx_pn, int wcid)
{
	return p_mt_dev_set_key ? p_mt_dev_set_key(d, pairwise, key_idx, cipher, key, key_len, tx_pn, wcid) : (int) 0;
}

void mt_dev_del_key(mt_dev *d, bool pairwise, int key_idx, int wcid)
{
	if (p_mt_dev_del_key)
		p_mt_dev_del_key(d, pairwise, key_idx, wcid);
}

int mt_dev_tx(mt_dev *d, const uint8_t *frame, size_t len,
	      const struct mt_tx_params *p)
{
	return p_mt_dev_tx ? p_mt_dev_tx(d, frame, len, p) : (int) 0;
}

void mt_dev_tx_flush(mt_dev *d, int timeout_ms)
{
	if (p_mt_dev_tx_flush)
		p_mt_dev_tx_flush(d, timeout_ms);
}

int mt_dev_parse_rx(mt_dev *d, uint8_t *buf, size_t len, struct mt_rx_info *out)
{
	return p_mt_dev_parse_rx ? p_mt_dev_parse_rx(d, buf, len, out) : (int) 0;
}

bool mt_dev_read_tx_status(mt_dev *d, struct mt_tx_status *out)
{
	return p_mt_dev_read_tx_status ? p_mt_dev_read_tx_status(d, out) : (bool) 0;
}
