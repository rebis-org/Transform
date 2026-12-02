#ifndef KERNEL_BYTES_H
#define KERNEL_BYTES_H

#include "base.h"

#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) &&                \
	__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
#define KHOST_BIG_ENDIAN 1
#else
#define KHOST_BIG_ENDIAN 0
#endif

KINLINE uint16_t kswap16(uint16_t value)
{
	return (uint16_t)((value << 8) | (value >> 8));
}

KINLINE uint32_t kswap32(uint32_t value)
{
	return ((value & UINT32_C(0x000000FF)) << 24) |
	       ((value & UINT32_C(0x0000FF00)) << 8) |
	       ((value >> 8) & UINT32_C(0x0000FF00)) |
	       ((value >> 24) & UINT32_C(0x000000FF));
}

KINLINE uint64_t kswap64(uint64_t value)
{
	return ((value & UINT64_C(0x00000000000000FF)) << 56) |
	       ((value & UINT64_C(0x000000000000FF00)) << 40) |
	       ((value & UINT64_C(0x0000000000FF0000)) << 24) |
	       ((value & UINT64_C(0x00000000FF000000)) << 8) |
	       ((value >> 8) & UINT64_C(0x00000000FF000000)) |
	       ((value >> 24) & UINT64_C(0x0000000000FF0000)) |
	       ((value >> 40) & UINT64_C(0x000000000000FF00)) |
	       ((value >> 56) & UINT64_C(0x00000000000000FF));
}

KINLINE uint64_t kload(const uint8_t *bytes, size_t width, bool big)
{
	switch (width) {
	case 1:
		return bytes[0];
	case 2: {
		uint16_t value = 0;
		memcpy(&value, bytes, sizeof(value));
		return (big ? 1 : 0) != KHOST_BIG_ENDIAN ? kswap16(value) :
							   value;
	}
	case 4: {
		uint32_t value = 0;
		memcpy(&value, bytes, sizeof(value));
		return (big ? 1 : 0) != KHOST_BIG_ENDIAN ? kswap32(value) :
							   value;
	}
	case 8: {
		uint64_t value = 0;
		memcpy(&value, bytes, sizeof(value));
		return (big ? 1 : 0) != KHOST_BIG_ENDIAN ? kswap64(value) :
							   value;
	}
	default:
		break;
	}
	uint64_t value = 0;
	for (size_t index = 0; index < width; index++) {
		const size_t position = big ? index : width - 1 - index;
		value = (value << 8) | bytes[position];
	}
	return value;
}

KINLINE void kstore(uint8_t *bytes, size_t width, uint64_t value, bool big)
{
	switch (width) {
	case 1:
		bytes[0] = (uint8_t)value;
		return;
	case 2: {
		uint16_t stored = (uint16_t)value;
		if ((big ? 1 : 0) != KHOST_BIG_ENDIAN) {
			stored = kswap16(stored);
		}
		memcpy(bytes, &stored, sizeof(stored));
		return;
	}
	case 4: {
		uint32_t stored = (uint32_t)value;
		if ((big ? 1 : 0) != KHOST_BIG_ENDIAN) {
			stored = kswap32(stored);
		}
		memcpy(bytes, &stored, sizeof(stored));
		return;
	}
	case 8: {
		uint64_t stored = value;
		if ((big ? 1 : 0) != KHOST_BIG_ENDIAN) {
			stored = kswap64(stored);
		}
		memcpy(bytes, &stored, sizeof(stored));
		return;
	}
	default:
		break;
	}
	for (size_t index = 0; index < width; index++) {
		const size_t position = big ? width - 1 - index : index;
		bytes[position] = (uint8_t)(value >> (8 * index));
	}
}

#define kpeek(name, type, big)                                                 \
	KINLINE type name(const uint8_t *bytes)                                \
	{                                                                      \
		return (type)kload(bytes, sizeof(type), (big));                \
	}
kpeek(kload16le, uint16_t, false)
kpeek(kload32le, uint32_t, false)
kpeek(kload32be, uint32_t, true)
kpeek(kload64le, uint64_t, false)
#undef kpeek

#define kpoke(name, type, big)                                                 \
	KINLINE void name(uint8_t *bytes, type value)                          \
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

KINLINE bool kcut(kslice s, size_t at, size_t width, kslice *out)
{
	if (s.ptr == nullptr || !kfit(at, width, s.len)) {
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

#endif
