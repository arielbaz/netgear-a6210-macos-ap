/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MT76_OSX_TEST_H
#define MT76_OSX_TEST_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern int test_checks, test_failures;

#define CHECK(cond)							\
	do {								\
		test_checks++;						\
		if (!(cond)) {						\
			test_failures++;				\
			fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__,	\
				__LINE__, #cond);			\
		}							\
	} while (0)

/* For conditions the rest of a test cannot do without. */
#define REQUIRE(cond)							\
	do {								\
		CHECK(cond);						\
		if (!(cond))						\
			return;						\
	} while (0)

#endif
