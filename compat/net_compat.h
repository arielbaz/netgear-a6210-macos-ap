/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The few cfg80211/mac80211 types that the vendored hardware files touch. */
#ifndef MT76_OSX_NET_COMPAT_H
#define MT76_OSX_NET_COMPAT_H

#include "linux_compat.h"

#define ETH_ALEN 6

enum nl80211_band {
	NL80211_BAND_2GHZ,
	NL80211_BAND_5GHZ,
};

enum nl80211_chan_width {
	NL80211_CHAN_WIDTH_20_NOHT,
	NL80211_CHAN_WIDTH_20,
	NL80211_CHAN_WIDTH_40,
	NL80211_CHAN_WIDTH_80,
};

enum nl80211_dfs_state {
	NL80211_DFS_USABLE,
	NL80211_DFS_UNAVAILABLE,
	NL80211_DFS_AVAILABLE,
};

#define IEEE80211_CHAN_NO_IR	BIT(1)
#define IEEE80211_CHAN_RADAR	BIT(3)

struct ieee80211_channel {
	enum nl80211_band band;
	u16 center_freq;
	u16 hw_value;
	u32 flags;
	enum nl80211_dfs_state dfs_state;
	int max_power;
	int max_reg_power;
	int orig_mpwr;
};

struct cfg80211_chan_def {
	struct ieee80211_channel *chan;
	enum nl80211_chan_width width;
	u32 center_freq1;
};

#define cfg80211_chandef_valid(c) ((c)->chan != NULL)

struct ieee80211_rate {
	u16 bitrate;
	u16 hw_value;
	u16 hw_value_short;
	u32 flags;
};

struct ieee80211_supported_band {
	struct ieee80211_channel *channels;
	int n_channels;
};

struct wiphy {
	char fw_version[32];
};

struct ieee80211_hw {
	struct wiphy *wiphy;
	void *priv;
	struct {
		int power_level;
	} conf;
	u8 max_tx_fragments;
};

#define ieee80211_queue_delayed_work(hw, work, delay) \
	((void)(hw), (void)(work), (void)(delay))

struct mac_address {
	u8 addr[ETH_ALEN];
};

/* Types that only appear in prototypes of mac80211 entry points. */
struct cfg80211_sar_specs;
struct ieee80211_vif;
struct ieee80211_sta;
struct ieee80211_key_conf;
struct ieee80211_ops { int unused; };
struct ieee80211_tx_rate;
struct ieee80211_tx_control;
struct ieee80211_ampdu_params;
struct ieee80211_tx_queue_params;
struct ieee80211_bss_conf;
enum set_key_cmd { SET_KEY, DISABLE_KEY };
enum ieee80211_reconfig_type { IEEE80211_RECONFIG_TYPE_RESTART };

/* Opaque types that upstream prototypes mention. */
struct urb;
struct regulatory_request;
struct mt76_tx_info;
struct mt76_queue_entry;

#endif
