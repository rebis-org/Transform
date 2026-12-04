#ifndef KERNEL_PRIMITIVES_H
#define KERNEL_PRIMITIVES_H

#include <limits.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kernel.h"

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

#if defined(__clang__) || defined(__GNUC__)
#define kckd_add(result, left, right)                                          \
	__builtin_add_overflow((left), (right), (result))
#define kckd_mul(result, left, right)                                          \
	__builtin_mul_overflow((left), (right), (result))
#else
static inline bool kckd_add(size_t *result, size_t left, size_t right)
{
	*result = left + right;
	return (*result < left) != 0;
}

static inline bool kckd_mul(size_t *result, size_t left, size_t right)
{
	*result = left * right;
	return (left != 0 && *result / left != right) != 0;
}
#endif

static inline size_t ksat_add(size_t left, size_t right)
{
	size_t sum = 0;
	return kckd_add(&sum, left, right) ? SIZE_MAX : sum;
}

static inline size_t ksat_mul(size_t left, size_t right)
{
	size_t product = 0;
	return kckd_mul(&product, left, right) ? SIZE_MAX : product;
}

static inline size_t kalign_up(size_t length, size_t align)
{
	const size_t raised = ksat_add(length, align - 1);
	return raised == SIZE_MAX ? SIZE_MAX : raised & ~(align - 1);
}

static inline size_t kernel_bump_round(size_t length)
{
	return kalign_up(length, _Alignof(max_align_t));
}

static inline bool kfit(size_t base, size_t length, size_t total)
{
	return (base <= total && length <= total - base) != 0;
}

static inline bool kadd(size_t base, size_t length, size_t total, size_t *out)
{
	if (!kfit(base, length, total)) {
		return false;
	}
	*out = base + length;
	return true;
}

static inline bool ksize_from(uint64_t value, size_t *out)
{
	const size_t narrowed = (size_t)value;
	if (out != NULL) {
		*out = narrowed;
	}
	return (uint64_t)narrowed == value;
}

static inline uint64_t kload(const uint8_t *bytes, size_t width, bool big)
{
	uint64_t value = 0;
	for (size_t index = 0; index < width; index++) {
		const size_t position = big ? index : width - 1 - index;
		value = (value << 8) | bytes[position];
	}
	return value;
}

static inline void kstore(uint8_t *bytes, size_t width, uint64_t value,
			  bool big)
{
	for (size_t index = 0; index < width; index++) {
		const size_t position = big ? width - 1 - index : index;
		bytes[position] = (uint8_t)(value >> (8 * index));
	}
}

#define kpeek(name, type, big)                                                 \
	static inline type name(const uint8_t *bytes)                          \
	{                                                                      \
		return (type)kload(bytes, sizeof(type), (big));                \
	}
kpeek(kload16le, uint16_t, false)
kpeek(kload32le, uint32_t, false)
kpeek(kload32be, uint32_t, true)
#undef kpeek

#define kpoke(name, type, big)                                                 \
	static inline void name(uint8_t *bytes, type value)                    \
	{                                                                      \
		kstore(bytes, sizeof(type), value, (big));                     \
	}
kpoke(kstore16le, uint16_t, false)
kpoke(kstore32le, uint32_t, false)
kpoke(kstore64le, uint64_t, false)
#undef kpoke

typedef kernel_slice kslice;

static inline kslice kslice_of(const void *bytes, size_t length)
{
	return (kslice){ bytes, length };
}

static inline bool kcut(kslice s, size_t at, size_t width, kslice *out)
{
	if (s.ptr == NULL || !kfit(at, width, s.len)) {
		return false;
	}
	*out = (kslice){ s.ptr + at, width };
	return true;
}

static inline bool khas(kslice s, size_t at, const void *magic, size_t width)
{
	kslice hit;
	return (kcut(s, at, width, &hit) &&
		memcmp(hit.ptr, magic, width) == 0) != 0;
}

#define kfield(name, type, big)                                                \
	static inline bool name(kslice s, size_t at, type out[1])              \
	{                                                                      \
		kslice hit;                                                    \
		if (!kcut(s, at, sizeof(type), &hit)) {                        \
			return false;                                          \
		}                                                              \
		*out = (type)kload(hit.ptr, sizeof(type), (big));              \
		return true;                                                   \
	}
kfield(kle8, uint8_t, false)
kfield(kle16, uint16_t, false)
kfield(kle32, uint32_t, false)
kfield(kle64, uint64_t, false)
kfield(kbe16, uint16_t, true)
kfield(kbe32, uint32_t, true)
kfield(kbe64, uint64_t, true)
#define kle(s, at, out)                                                        \
	_Generic(*(out),                                                       \
		uint8_t: kle8,                                                 \
		uint16_t: kle16,                                               \
		uint32_t: kle32,                                               \
		uint64_t: kle64)((s), (at), (out))
#define kbe(s, at, out)                                                        \
	_Generic(*(out), uint16_t: kbe16, uint32_t: kbe32, uint64_t: kbe64)(   \
		(s), (at), (out))
#undef kfield

typedef struct kcur {
	kslice s;
	size_t at;
} kcur;

static inline kcur kcur_at(kslice s, size_t at)
{
	return (kcur){ s, at };
}

#define kstep(name, type, reader)                                              \
	static inline bool name(kcur *cursor, type out[1])                     \
	{                                                                      \
		if (!reader(cursor->s, cursor->at, out)) {                     \
			return false;                                          \
		}                                                              \
		cursor->at += sizeof(type);                                    \
		return true;                                                   \
	}
kstep(kcur_le8, uint8_t, kle8)
kstep(kcur_le16, uint16_t, kle16)
kstep(kcur_le32, uint32_t, kle32)
kstep(kcur_le64, uint64_t, kle64)
#define kcur_le(cursor, out)                                                   \
	_Generic(*(out),                                                       \
		uint8_t: kcur_le8,                                             \
		uint16_t: kcur_le16,                                           \
		uint32_t: kcur_le32,                                           \
		uint64_t: kcur_le64)((cursor), (out))
#undef kstep

static inline bool kcur_slice(kcur *cursor, size_t width, kslice *out)
{
	if (!kcut(cursor->s, cursor->at, width, out)) {
		return false;
	}
	cursor->at += width;
	return true;
}

static inline bool kcur_skip(kcur *cursor, uint64_t width)
{
	size_t step = 0;
	if (!ksize_from(width, &step) ||
	    !kfit(cursor->at, step, cursor->s.len)) {
		return false;
	}
	cursor->at += step;
	return true;
}

static inline uint8_t kascii_lower(uint8_t byte)
{
	if (byte >= 'A' && byte <= 'Z') {
		return (uint8_t)(byte + ('a' - 'A'));
	}
	return byte;
}

static inline bool kname_word(const char *text, size_t length, const char *word)
{
	for (size_t index = 0; index < length; index++) {
		if (word[index] == '\0' ||
		    kascii_lower((uint8_t)word[index]) !=
			    kascii_lower((uint8_t)text[index])) {
			return false;
		}
	}
	return word[length] == '\0';
}

static inline bool kname_equals(const char *left, size_t length,
				const char *right, size_t right_length)
{
	return (length == right_length && kname_word(left, length, right)) != 0;
}

static inline bool kname_suffix(const char *name, size_t length,
				const char *suffix, size_t suffix_length)
{
	return (length >= suffix_length &&
		kname_equals(name + length - suffix_length, suffix_length,
			     suffix, suffix_length)) != 0;
}

static inline bool kname_suffix_word(const char *name, size_t length,
				     const char *word)
{
	return kname_suffix(name, length, word, strlen(word));
}

typedef struct knamed {
	const uint8_t *name;
	size_t length;
	size_t index;
} knamed;

static inline int knamed_order(const void *left, const void *right)
{
	const knamed *a = left;
	const knamed *b = right;
	const size_t common = a->length < b->length ? a->length : b->length;
	const int order = memcmp(a->name, b->name, common);
	if (order != 0) {
		return order;
	}
	return a->length < b->length ? -1 : a->length > b->length ? 1 : 0;
}

static inline bool knumeric(kslice field, unsigned radix, uint64_t *out)
{
	size_t start = 0;
	size_t end = field.len;
	while (start < end &&
	       (field.ptr[start] == 0 || field.ptr[start] == ' ')) {
		start++;
	}
	while (end > start &&
	       (field.ptr[end - 1] == 0 || field.ptr[end - 1] == ' ')) {
		end--;
	}
	uint64_t value = 0;
	for (size_t index = start; index < end; index++) {
		const uint8_t byte = field.ptr[index];
		unsigned digit = 0;
		if (byte >= '0' && byte <= '9') {
			digit = (unsigned)(byte - '0');
		} else if (radix == 16) {
			const uint8_t folded = kascii_lower(byte);
			if (folded < 'a' || folded > 'f') {
				return false;
			}
			digit = (unsigned)(folded - 'a') + 10U;
		} else {
			return false;
		}
		if (digit >= radix || value > (UINT64_MAX - digit) / radix) {
			return false;
		}
		value = (value * radix) + digit;
	}
	*out = value;
	return true;
}

static inline kernel_status kutf8_scalar(const uint8_t *bytes, size_t length,
					 size_t *index,
					 uint32_t *out_code_point)
{
	const uint8_t lead = bytes[*index];
	uint32_t code_point = lead;
	size_t sequence = 1;
	if (lead >= 0x80) {
		if ((lead & 0xE0) == 0xC0) {
			sequence = 2;
			code_point = lead & 0x1F;
		} else if ((lead & 0xF0) == 0xE0) {
			sequence = 3;
			code_point = lead & 0x0F;
		} else if ((lead & 0xF8) == 0xF0) {
			sequence = 4;
			code_point = lead & 0x07;
		} else {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (sequence > length - *index) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		for (size_t extra = 1; extra < sequence; extra++) {
			const uint8_t continuation = bytes[*index + extra];
			if ((continuation & 0xC0) != 0x80) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			code_point = (code_point << 6) | (continuation & 0x3F);
		}
		static const uint32_t minimum[] = { 0, 0, 0x80, 0x800,
						    0x10000 };
		if (code_point < minimum[sequence] || code_point > 0x10FFFF ||
		    (code_point >= 0xD800 && code_point <= 0xDFFF)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
	}
	*index += sequence;
	*out_code_point = code_point;
	return KERNEL_STATUS_OK;
}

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

typedef struct karena {
	uint8_t *base;
	size_t capacity;
	size_t used;
	size_t sealed;
	size_t need;
} karena;

typedef size_t karena_mark;

static inline karena_mark karena_mark_here(const karena *arena)
{
	return arena->used;
}

static inline void karena_rewind(karena *arena, karena_mark mark)
{
	arena->used = mark;
}

static inline void karena_commit(karena *arena)
{
	arena->sealed = arena->used;
	if (arena->need < arena->used) {
		arena->need = arena->used;
	}
}

static inline void karena_reclaim(karena *arena, karena_mark mark)
{
	arena->used = mark;
	arena->sealed = mark;
}

kernel_status karena_begin(karena *arena, kernel_arena workspace, size_t header,
			   size_t align, void **out_block);
void *karena_claim(karena *arena, size_t size, size_t align);

#define ktry(step)                                                             \
	do {                                                                   \
		status = (step);                                               \
		if (status != KERNEL_STATUS_OK)                                \
			goto fail;                                             \
	} while (0)

#endif
