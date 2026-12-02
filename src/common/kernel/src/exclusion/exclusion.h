#ifndef KERNEL_EXCLUSION_H
#define KERNEL_EXCLUSION_H

#include "primitives.h"

typedef uint8_t kbits[32];

static inline void kbits_add(kbits bits, unsigned value)
{
	bits[(value >> 3) & 31U] |= (uint8_t)(1U << (value & 7U));
}

static inline bool kbits_has(const kbits bits, unsigned value)
{
	return (bits[(value >> 3) & 31U] & (uint8_t)(1U << (value & 7U))) != 0;
}

static inline void kbits_fill(kbits bits, unsigned low, unsigned high)
{
	for (unsigned value = low; value <= high; value++) {
		kbits_add(bits, value);
	}
}

static inline void kbits_clear(kbits bits)
{
	memset(bits, 0, sizeof(kbits));
}

static inline void kbits_or(kbits bits, const kbits other)
{
	for (size_t index = 0; index < sizeof(kbits); index++) {
		bits[index] |= other[index];
	}
}

static inline void kbits_not(kbits bits)
{
	for (size_t index = 0; index < sizeof(kbits); index++) {
		bits[index] = (uint8_t)~bits[index];
	}
}

static inline void kbits_fold_case(kbits bits)
{
	for (unsigned letter = 'A'; letter <= 'Z'; letter++) {
		if (kbits_has(bits, letter)) {
			kbits_add(bits, letter + ('a' - 'A'));
		}
	}
}

enum kk_node {
	KN_CHAR = 0,
	KN_ANY,
	KN_CLASS,
	KN_ASSERT_BEGIN,
	KN_ASSERT_END,
	KN_SPLIT,
	KN_MATCH,
	KN_NOP,
	KN_CAT,
	KN_ALT,
	KN_STAR,
	KN_PLUS,
	KN_QUEST,
	KN_EMPTY,
};

#define RE_REPEAT_LIMIT 255U

static inline uint8_t re_fold(uint8_t byte, bool fold)
{
	return fold ? kascii_lower(byte) : byte;
}

kernel_status kexclusion_compile(kernel_slice pattern, bool case_insensitive,
				 kernel_exclusion_program *program);

#endif
