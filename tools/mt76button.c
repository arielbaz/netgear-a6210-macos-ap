/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * Looks for the register bit that follows the adapter's WPS push button: it
 * reads the GPIO area for 30 seconds and prints every change. Read only. The
 * daemon must not be holding the adapter.
 */
#include <stdio.h>
#include <unistd.h>

#include "mt_usb.h"

static const unsigned regs[] = { 0x0080, 0x0084, 0x0088, 0x008c, 0x0090 };
#define N (sizeof(regs) / sizeof(regs[0]))

int main(void)
{
	mt_usb *u;
	char err[256] = "";
	unsigned last[N] = { 0 };

	if (mt_usb_open(&u, err, sizeof(err))) {
		fprintf(stderr, "cannot open the adapter: %s\n", err);
		return 1;
	}
	printf("Press the WPS button a few times during the next 30 seconds.\n");
	fflush(stdout);
	for (int t = 0; t < 600; t++) {
		for (unsigned i = 0; i < N; i++) {
			unsigned char b[4];
			/* MT_VEND_MULTI_READ */
			if (mt_usb_control(u, 0xc0, 0x07, 0, regs[i], b, 4, 500) != 4)
				continue;
			unsigned v = b[0] | b[1] << 8 | b[2] << 16 | (unsigned)b[3] << 24;
			if (t && v != last[i])
				printf("%5.2f s  reg %04x  %08x -> %08x\n", t * 0.05, regs[i], last[i], v);
			else if (!t)
				printf("start    reg %04x  %08x\n", regs[i], v);
			last[i] = v;
		}
		fflush(stdout);
		usleep(50000);
	}
	mt_usb_close(u);
	return 0;
}
