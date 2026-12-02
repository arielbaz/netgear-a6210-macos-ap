/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * Looks for the register bit that follows the adapter's WPS push button: it
 * reads the configuration registers for 10 seconds and prints every change. Read only. The
 * daemon must not be holding the adapter.
 */
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#include "mt_usb.h"

/* 0x0000 to 0x02fc */
#define N 192

int main(void)
{
	mt_usb *u;
	char err[256] = "";
	unsigned last[N] = { 0 };
	int changes[N] = { 0 };

	if (mt_usb_open(&u, err, sizeof(err))) {
		fprintf(stderr, "cannot open the adapter: %s\n", err);
		return 1;
	}
	printf("Press the WPS button a few times during the next 10 seconds.\n");
	fflush(stdout);
	time_t end = time(NULL) + 10;
	for (int pass = 0; !pass || time(NULL) < end; pass++) {
		for (unsigned i = 0; i < N; i++) {
			unsigned char b[4];
			/* MT_VEND_MULTI_READ */
			if (mt_usb_control(u, 0xc0, 0x07, 0, i * 4, b, 4, 200) != 4)
				continue;
			unsigned v = b[0] | b[1] << 8 | b[2] << 16 | (unsigned)b[3] << 24;
			/* Counters change all the time: only the first few. */
			if (pass && v != last[i] && ++changes[i] <= 6)
				printf("pass %d  reg %04x  %08x -> %08x\n", pass, i * 4, last[i], v);
			last[i] = v;
		}
		fflush(stdout);
		usleep(20000);
	}
	mt_usb_close(u);
	return 0;
}
