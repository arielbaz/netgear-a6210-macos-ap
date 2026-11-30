/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MT76_OSX_BUS_H
#define MT76_OSX_BUS_H

#include "linux_compat.h"

struct mt76_bus_ops;
extern const struct mt76_bus_ops mt_usb_bus_ops;

void mt_log_set_level(enum mt_log_level level);
void mt_log_set_sink(void (*sink)(enum mt_log_level, const char *));
void mt_set_firmware_dir(const char *dir);

#endif
