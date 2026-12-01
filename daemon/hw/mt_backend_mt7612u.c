/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Exported entry of the MT7612U backend library. */
#include <stddef.h>

#include "mt_backend.h"

/* Kept in step with the table in daemon/usb/mt_usb.m. */
static const struct mt_backend_id ids[] = {
	{ 0x0846, 0x9014, "Netgear WNDA3100v3" },
	{ 0x0846, 0x9053, "Netgear A6210" },
	{ 0x0e8d, 0x7612, "Generic MT7612U" },
	{ 0x0e8d, 0x7632, "HC-M7662BU1" },
	{ 0x0b05, 0x1833, "Asus USB-AC54" },
	{ 0x0b05, 0x17eb, "Asus USB-AC55" },
	{ 0x0b05, 0x180b, "Asus USB-N53 B1" },
	{ 0x057c, 0x8503, "AVM FRITZ!WLAN AC860" },
	{ 0x7392, 0xb711, "Edimax EW-7722UAC" },
	{ 0x056e, 0x400a, "ELECOM WDC-867SU3S" },
	{ 0x2c4e, 0x0103, "Mercury UD13" },
	{ 0x2357, 0x0137, "TP-Link TL-WDN6200" },
};

static const struct mt_backend backend = {
	.abi = MT_BACKEND_ABI,
	.name = "MediaTek MT7612U (USB)",
	.ids = ids,
	.n_ids = sizeof(ids) / sizeof(ids[0]),
};

const struct mt_backend *mt_backend_entry(void)
{
	return &backend;
}
