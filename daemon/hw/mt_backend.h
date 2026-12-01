/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * ABI between the daemon and a driver backend loaded at run time.
 *
 * A backend is one dynamic library that implements every function of mt_dev.h
 * and exports exactly one extra symbol:
 *
 *     const struct mt_backend *mt_backend_entry(void);
 *
 * The daemon opens the libraries found in its drivers/ folder, keeps the one
 * whose match() accepts the plugged adapter, and calls through its symbols.
 * Adding an adapter then means dropping a file, not rebuilding the daemon.
 */
#ifndef MT76_BACKEND_H
#define MT76_BACKEND_H

#include <stdint.h>

#define MT_BACKEND_ABI 1u
#define MT_BACKEND_ENTRY "mt_backend_entry"

/* Identifiers of a USB adapter, as the IOUSBHost registry reports them. */
struct mt_backend_id {
	uint16_t vendor;
	uint16_t product;
	const char *name;
};

struct mt_backend {
	uint32_t abi;			/* MT_BACKEND_ABI */
	const char *name;		/* "MediaTek MT7612U (USB)" */
	const struct mt_backend_id *ids;
	uint32_t n_ids;
};

/* Run-time loader (daemon/hw/mt_loader.c). dir holds the .dylib files. */
int mt_loader_open(const char *dir);
void mt_loader_close(void);

#endif
