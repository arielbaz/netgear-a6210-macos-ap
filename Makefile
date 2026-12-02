# SPDX-License-Identifier: GPL-3.0-or-later
CC ?= clang
BUILD := build

ARCHFLAGS ?=
OPT ?= -O2
CFLAGS_COMMON := $(ARCHFLAGS) $(OPT) -g -std=gnu11 -mmacosx-version-min=14.0 -Wall -Wextra \
	-Wno-unused-parameter -MMD -MP

# Hardware layer: the only code that sees the Linux compatibility headers.
HW_INC := -Icompat -Ithird_party/mt76 -Ithird_party/mt76/mt76x2 -Idaemon/hw -Idaemon/usb
# Upstream files are built unmodified, so their warnings are not ours to fix.
VENDOR_FLAGS := $(HW_INC) -Wno-format -Wno-sign-compare -Wno-missing-field-initializers

VENDOR_SRC := $(wildcard third_party/mt76/*.c) $(wildcard third_party/mt76/mt76x2/*.c)
VENDOR_OBJ := $(VENDOR_SRC:%.c=$(BUILD)/%.o)
HW_OBJ := $(BUILD)/daemon/hw/mt_bus.o $(BUILD)/daemon/hw/mt_dev.o
USB_OBJ := $(BUILD)/daemon/usb/mt_usb.o
WLAN_SRC := $(wildcard daemon/wlan/*.c)
WLAN_OBJ := $(WLAN_SRC:%.c=$(BUILD)/%.o)
NETIF_SRC := $(wildcard daemon/netif/*.c)
NETIF_OBJ := $(NETIF_SRC:%.c=$(BUILD)/%.o)
GLUE_OBJ := $(BUILD)/daemon/wpa/mt76_daemon.o

# Part 1: the hardware and 802.11 layers, with no networking at all.
LIB := $(BUILD)/libmt76sta.a
# Part 2: the network features (interfaces, wpa_supplicant glue) on top of it.
NETLIB := $(BUILD)/libmt76net.a
SIM_LIB := $(BUILD)/sim/libmt76sta.a
SIM_OBJ := $(BUILD)/sim/sim_radio.o

# The hardware backend: the only part tied to one adapter.
BACKEND ?= mt7612u
-include backends/$(BACKEND).mk
USB_LIBS ?= $(BACKEND_LIBS)

DRIVER_OBJ := $(BACKEND_OBJ)
# PLUGIN=1: the daemon loads the backend library at run time instead.
CORE_OBJ := $(if $(PLUGIN),$(BUILD)/daemon/hw/mt_loader.o,$(BACKEND_OBJ))

.PHONY: all probe lib netlib daemon app simlib simtest backends backend-lib plugin clean
all: probe daemon app
lib: $(LIB)
netlib: $(NETLIB)

backends:
	@ls backends/*.mk | sed 's|backends/||; s|\.mk||'

# The same backend as a loadable driver, for the run-time loader (M2).
PLUGIN := $(BUILD)/drivers/$(BACKEND).dylib
plugin: $(PLUGIN)
$(PLUGIN): $(BACKEND_OBJ) $(BUILD)/daemon/hw/mt_backend_mt7612u.o
	@mkdir -p $(@D)
	$(CC) -dynamiclib -o $@ $^ $(USB_LIBS)
	@echo "plugin $(BACKEND): $(PLUGIN)"

# The hardware layer alone, for hostapd: no 802.11 layer, no networking.
backend-lib: $(BUILD)/libbackend.a
$(BUILD)/libbackend.a: $(BACKEND_OBJ)
	@rm -f $@
	ar -rcs $@ $^
	@echo "backend $(BACKEND): $(BACKEND_NAME)"

daemon: $(NETLIB)
	PLUGIN="$(PLUGIN)" scripts/build-wpa.sh

simlib: $(SIM_LIB)

app:
	cd app && swift build -c release

simtest: app
	tests/sim/build.sh
	python3 tests/sim/run.py

probe: $(BUILD)/mt76probe $(BUILD)/mt76txcheck

$(BUILD)/mt76txcheck: $(BUILD)/tools/mt76txcheck.o $(DRIVER_OBJ)
	$(CC) $(ARCHFLAGS) -o $@ $^ $(USB_LIBS)

$(BUILD)/mt76probe: $(BUILD)/tools/mt76probe.o $(DRIVER_OBJ)
	$(CC) $(ARCHFLAGS) -o $@ $^ $(USB_LIBS)

$(BUILD)/third_party/%.o: third_party/%.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) $(VENDOR_FLAGS) -c $< -o $@

$(BUILD)/daemon/hw/%.o: daemon/hw/%.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) $(HW_INC) -Wno-missing-field-initializers -Wno-sign-compare -c $< -o $@

# The 802.11 layer sees only mt_dev.h, never the Linux compatibility headers.
$(BUILD)/daemon/wlan/%.o: daemon/wlan/%.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) -Idaemon/hw -Idaemon/wlan -c $< -o $@

$(BUILD)/daemon/netif/%.o: daemon/netif/%.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) -Idaemon/netif -Idext/Shared -c $< -o $@

$(GLUE_OBJ): daemon/wpa/mt76_daemon.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) -Idaemon/hw -Idaemon/wpa -c $< -o $@

# The key alone: no interface, no DHCP, no hostapd.
$(LIB): $(CORE_OBJ) $(WLAN_OBJ)
	@rm -f $@
	ar -rcs $@ $^

# The network features, linked on top of the key.
$(NETLIB): $(LIB) $(NETIF_OBJ) $(GLUE_OBJ)
	@rm -f $@
	ar -rcs $@ $(NETIF_OBJ) $(GLUE_OBJ)

# The same daemon on a simulated radio, tested against hostapd.
$(SIM_OBJ): tests/sim/sim_radio.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) -Idaemon/usb -Idaemon/hw -Idaemon/wlan -c $< -o $@

$(SIM_LIB): $(SIM_OBJ) $(WLAN_OBJ) $(NETIF_OBJ) $(GLUE_OBJ)
	@rm -f $@
	ar -rcs $@ $^

$(BUILD)/daemon/usb/%.o: daemon/usb/%.m
	@mkdir -p $(@D)
	$(CC) $(ARCHFLAGS) $(OPT) -g -fobjc-arc -mmacosx-version-min=14.0 -Wall -Wextra -Wno-unused-parameter -MMD -MP -c $< -o $@

$(BUILD)/tools/%.o: tools/%.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS_COMMON) -Icompat -Idaemon/hw -Idaemon/usb -c $< -o $@

# Host-only tests: the 802.11 layer against a fake radio, under sanitizers.
TEST_FLAGS := -std=gnu11 -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all \
	-Wall -Wextra -Wno-unused-parameter -Idaemon/hw -Idaemon/wlan -Itests

.PHONY: test
test:
	@mkdir -p $(BUILD)/tests
	$(CC) $(TEST_FLAGS) tests/test_units.c $(WLAN_SRC) tests/fake_dev.c -o $(BUILD)/tests/test_units
	$(CC) $(TEST_FLAGS) tests/test_wlan.c $(WLAN_SRC) tests/fake_dev.c -o $(BUILD)/tests/test_wlan
	$(CC) $(TEST_FLAGS) -Idaemon/wpa tests/test_dhcp.c daemon/wpa/dhcp_client.c -o $(BUILD)/tests/test_dhcp
	$(BUILD)/tests/test_units
	$(BUILD)/tests/test_wlan
	$(BUILD)/tests/test_dhcp

clean:
	rm -rf $(BUILD)

-include $(shell find $(BUILD) -name '*.d' 2>/dev/null)
