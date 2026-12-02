#ifndef KERNEL_TIME_H
#define KERNEL_TIME_H

#include "base.h"

static inline int64_t kcivil_days(int year, unsigned month, unsigned day)
{
	const int y = year - (month <= 2 ? 1 : 0);
	const int era = (y >= 0 ? y : y - 399) / 400;
	const unsigned yoe = (unsigned)(y - (era * 400));
	const unsigned shifted = month > 2 ? month - 3U : month + 9U;
	const unsigned doy = (((153U * shifted) + 2U) / 5U) + day - 1U;
	const unsigned doe = (yoe * 365U) + (yoe / 4U) - (yoe / 100U) + doy;
	return ((int64_t)era * 146097) + (int64_t)doe - 719468;
}

static inline bool kcivil_seconds(int year, unsigned month, unsigned day,
				  int hour, int minute, int second,
				  int64_t *out)
{
	static const uint8_t kdays[12] = { 31, 28, 31, 30, 31, 30,
					   31, 31, 30, 31, 30, 31 };
	const bool leap =
		((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) != 0;
	if (month < 1 || month > 12 || day < 1 ||
	    day > (unsigned)(kdays[month - 1] + (month == 2 && leap))) {
		return false;
	}
	*out = (kcivil_days(year, month, day) * INT64_C(86400)) +
	       (INT64_C(3600) * hour) + (INT64_C(60) * minute) + second;
	return true;
}

#endif
