/* SPDX-License-Identifier: GPL-3.0-or-later */
/* User-space USB transport for MT76x2U adapters, built on IOUSBHost. */
#ifndef MT76_OSX_USB_H
#define MT76_OSX_USB_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct mt_usb mt_usb;

/* Endpoint indexes follow enum mt76u_in_ep / mt76u_out_ep in compat/mt76.h. */
#define MT_USB_N_IN	2
#define MT_USB_N_OUT	6

/* Called on a private dispatch queue; must copy the data before returning. */
typedef void (*mt_usb_rx_cb)(void *ctx, const uint8_t *data, size_t len);

int mt_usb_open(mt_usb **out, char *err, size_t errlen);
void mt_usb_close(mt_usb *u);
bool mt_usb_gone(const mt_usb *u);
const char *mt_usb_description(const mt_usb *u);
/* Link speed in Mbit/s as reported by the host controller. */
int mt_usb_speed_mbps(const mt_usb *u);

/* All transfer functions return a byte count or a negative errno. */
int mt_usb_control(mt_usb *u, uint8_t type, uint8_t request, uint16_t value,
		   uint16_t index, void *data, uint16_t len, int timeout_ms);
int mt_usb_bulk_in(mt_usb *u, int ep, void *data, int len, int timeout_ms);
int mt_usb_bulk_out(mt_usb *u, int ep, const void *data, int len,
		    int timeout_ms);
/* Queues a transmit. Returns -EBUSY when too many transfers are in flight. */
int mt_usb_bulk_out_async(mt_usb *u, int ep, const void *data, int len);
int mt_usb_tx_inflight(mt_usb *u);

int mt_usb_rx_start(mt_usb *u, int ep, int nbufs, int bufsize,
		    mt_usb_rx_cb cb, void *ctx);
void mt_usb_rx_stop(mt_usb *u);

#endif
