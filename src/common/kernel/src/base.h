#ifndef KERNEL_BASE_H
#define KERNEL_BASE_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kernel.h"

#if defined(__cplusplus) ||                                                    \
	(defined(__STDC_VERSION__) && __STDC_VERSION__ >= 202311L)
#define KCONST constexpr
#else
#define KCONST static const
#endif

#if !defined(__cplusplus) &&                                                   \
	(!defined(__STDC_VERSION__) || __STDC_VERSION__ < 202311L)
#define nullptr NULL
#endif

#ifdef _MSC_VER
#define KINLINE static __forceinline
#elif defined(__GNUC__) || defined(__clang__)
#define KINLINE static inline __attribute__((always_inline))
#else
#define KINLINE static inline
#endif

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 202311L &&                \
	defined(__has_include)
#if __has_include(<stdckdint.h>)
#include <stdckdint.h>
#define KERNEL_CKD 1
#endif
#endif

#ifdef KERNEL_CKD
#define kckd_add(result, left, right) ckd_add((result), (left), (right))
#define kckd_mul(result, left, right) ckd_mul((result), (left), (right))
#elif defined(__clang__) || defined(__GNUC__)
#define kckd_add(result, left, right)                                          \
	__builtin_add_overflow((left), (right), (result))
#define kckd_mul(result, left, right)                                          \
	__builtin_mul_overflow((left), (right), (result))
#else
KINLINE bool kckd_add(size_t *result, size_t left, size_t right)
{
	*result = left + right;
	return (*result < left) != 0;
}

KINLINE bool kckd_mul(size_t *result, size_t left, size_t right)
{
	*result = left * right;
	return (left != 0 && *result / left != right) != 0;
}
#endif

KINLINE size_t ksat_add(size_t left, size_t right)
{
	size_t sum = 0;
	return kckd_add(&sum, left, right) ? SIZE_MAX : sum;
}

KINLINE size_t ksat_mul(size_t left, size_t right)
{
	size_t product = 0;
	return kckd_mul(&product, left, right) ? SIZE_MAX : product;
}

KINLINE size_t kalign_up(size_t length, size_t align)
{
	const size_t raised = ksat_add(length, align - 1);
	return raised == SIZE_MAX ? SIZE_MAX : raised & ~(align - 1);
}

KINLINE bool kfit(size_t base, size_t length, size_t total)
{
	return (base <= total && length <= total - base) != 0;
}

KINLINE bool kadd(size_t base, size_t length, size_t total, size_t *out)
{
	if (!kfit(base, length, total)) {
		return false;
	}
	*out = base + length;
	return true;
}

KINLINE bool ksize_from(uint64_t value, size_t *out)
{
	const size_t narrowed = (size_t)value;
	if (out != nullptr) {
		*out = narrowed;
	}
	return (uint64_t)narrowed == value;
}

KINLINE unsigned kctz(uint64_t value)
{
#ifdef __has_include
#if __has_include(<stdbit.h>)
	return (unsigned)stdc_trailing_zeros(value);
#endif
#endif
#if defined(__clang__) || defined(__GNUC__)
	return (unsigned)__builtin_ctzll(value);
#else
	unsigned count = 0;
	while ((value & 1) == 0) {
		value >>= 1;
		count++;
	}
	return count;
#endif
}

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 202311L
#define ktypeof(type) typeof(type)
#elif defined(__clang__) || defined(__GNUC__)
#define ktypeof(type) __typeof__(type)
#endif
#ifdef ktypeof
#define kcount(array)                                                          \
	((sizeof(array) / sizeof((array)[0])) +                                \
	 _Generic((ktypeof(array) *)&(array),                                  \
		 ktypeof(*(array))(*)[sizeof(array) / sizeof((array)[0])]: 0))
#else
#define kcount(array) (sizeof(array) / sizeof((array)[0]))
#endif

#define ktry(step)                                                             \
	do {                                                                   \
		status = (step);                                               \
		if (status != KERNEL_STATUS_OK)                                \
			goto fail;                                             \
	} while (0)

#endif
