#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Generates daemon/hw/mt_loader.c from daemon/hw/mt_dev.h.
import re, sys

decls = []
# The daemon calls both the hardware API and the USB transport directly.
MANUAL = {
    'mt_dev_set_log_sink': ('void', 'mt_dev_set_log_sink', 'void (*sink)(int level, const char *line)'),
}
for header, prefix in (('daemon/hw/mt_dev.h', 'mt_dev_'), ('daemon/usb/mt_usb.h', 'mt_usb_')):
    src = open(header).read()
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    for chunk in src.split(';'):
        m = re.match(r'\s*(.+?)\s*(' + prefix + r'\w+)\s*\((.*)\)\s*$', chunk, flags=re.S)
        if not m:
            continue
        if '(*' in m.group(3):
            if m.group(2) in MANUAL:
                decls.append(MANUAL[m.group(2)])
            continue
        decls.append((m.group(1), m.group(2), m.group(3)))

head = '''/* SPDX-License-Identifier: GPL-3.0-or-later */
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
#include "mt_usb.h"

static void *driver;

static void *symbol(const char *name)
{
	void *p = dlsym(driver, name);

	if (!p)
		fprintf(stderr, "mt76: driver is missing %s: %s\\n", name, dlerror());
	return p;
}

'''
lines = [head]
for ret, name, params in decls:
    ret = ' '.join(ret.split())
    lines.append('static %s (*p_%s)(%s);\n' % (ret, name, params))

lines.append('''
int mt_loader_open(const char *dir)
{
	const struct mt_backend *(*entry)(void);
	const struct mt_backend *b;
	char path[512];

	snprintf(path, sizeof(path), "%s/mt7612u.dylib", dir);
	driver = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (!driver) {
		fprintf(stderr, "mt76: cannot load %s: %s\\n", path, dlerror());
		return -1;
	}
	entry = (const struct mt_backend *(*)(void)) dlsym(driver, MT_BACKEND_ENTRY);
	b = entry ? entry() : 0;
	if (!b || b->abi != MT_BACKEND_ABI) {
		fprintf(stderr, "mt76: %s is not a driver for this daemon\\n", path);
		dlclose(driver);
		driver = 0;
		return -1;
	}
	fprintf(stderr, "mt76: driver %s loaded\\n", b->name);
''')
for ret, name, params in decls:
    lines.append('\tp_%s = (%s (*)(%s)) symbol("%s");\n' % (name, ret, params, name))
lines.append('''\treturn 0;
}

void mt_loader_close(void)
{
	if (driver)
		dlclose(driver);
	driver = 0;
}
''')

for ret, name, params in decls:
    names = []
    for p in params.split(','):
        m = re.search(r'([A-Za-z_]\w*)\s*(\[\s*\w*\s*\])?\s*$', p.strip())
        names.append(m.group(1) if m else '')
    call = ', '.join(n for n in names if n)
    if name == 'mt_dev_set_log_sink':
        call = 'sink'  # a function pointer parameter
    if ret.strip() == 'void':
        body = '\tif (p_%s)\n\t\tp_%s(%s);\n' % (name, name, call)
    else:
        body = '\treturn p_%s ? p_%s(%s) : (%s) 0;\n' % (name, name, call, ret.strip())
    lines.append('\n%s %s(%s)\n{\n%s}\n' % (ret, name, params, body))

open('daemon/hw/mt_loader.c', 'w').write(''.join(lines))
print('generated %d wrappers' % len(decls))
