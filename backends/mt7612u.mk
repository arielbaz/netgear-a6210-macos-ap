# SPDX-License-Identifier: GPL-3.0-or-later
# Backend: MediaTek MT7612U (MT76x2U) over USB.
#
# A backend is one thing only: the hardware layer that implements
# daemon/hw/mt_dev.h. Copy this file, point BACKEND_OBJ at your sources and
# keep the same header, and every network feature works with the new key.
BACKEND_NAME := MediaTek MT7612U (USB)
BACKEND_OBJ := $(VENDOR_OBJ) $(HW_OBJ) $(USB_OBJ)
BACKEND_LIBS := -framework Foundation -framework IOKit -framework IOUSBHost
