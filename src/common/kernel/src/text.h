#ifndef KERNEL_TEXT_H
#define KERNEL_TEXT_H

#include "bytes.h"

KINLINE uint8_t kascii_lower(uint8_t byte)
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

KINLINE bool knumeric(kslice field, unsigned radix, uint64_t *out)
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
	if (start == end) {
		*out = 0;
		return true;
	}
	if (radix == 0) {
		return false;
	}
	const uint64_t limit = UINT64_MAX / radix;
	const unsigned limit_digit = (unsigned)(UINT64_MAX % radix);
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
		if (digit >= radix || value > limit ||
		    (value == limit && digit > limit_digit)) {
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

#endif
