# SPDX-License-Identifier: GPL-3.0-or-later
"""Adds the simulated radio to hostap's driver table."""
import sys

path = sys.argv[1]
with open(path) as f:
    text = f.read()
anchor = "const struct wpa_driver_ops *const wpa_drivers[] =\n{\n"
if text.count(anchor) != 1:
    sys.exit("drivers.c: cannot find the driver table")
declaration = "extern const struct wpa_driver_ops wpa_driver_sim_ops;\n\n"
with open(path, "w") as f:
    f.write(text.replace(anchor, declaration + anchor + "\t&wpa_driver_sim_ops,\n"))
