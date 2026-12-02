#include "bytes.h"
#include "text.h"

struct codec {
	const char *alphabet;
	unsigned bits;
	unsigned group;
	char pad;
	bool fold_case;
};
static const struct codec base64_codec = {
	"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/",
	6,
	4,
	'=',
	false,
};
static const struct codec hex_codec = {
	"0123456789abcdef", 4, 2, '\0', true,
};

static size_t codec_group_bytes(const struct codec *codec)
{
	return (size_t)(codec->bits * codec->group) / 8;
}

static size_t codec_encoded_size(const struct codec *codec, size_t raw_length)
{
	const size_t group_bytes = codec_group_bytes(codec);
	if (raw_length > SIZE_MAX - (group_bytes - 1)) {
		return SIZE_MAX;
	}
	size_t required = 0;
	if (kckd_mul(&required, (raw_length + group_bytes - 1) / group_bytes,
		     codec->group)) {
		return SIZE_MAX;
	}
	return required;
}

static kernel_status codec_encode(const struct codec *codec, kernel_slice raw,
				  kernel_out *out)
{
	if ((raw.ptr == nullptr && raw.len > 0) || out == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const size_t required = codec_encoded_size(codec, raw.len);
	if (required == SIZE_MAX) {
		out->used = 0;
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	out->used = required;

	if (required == 0) {
		return KERNEL_STATUS_OK;
	}
	if (out->capacity < required) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (out->ptr == nullptr) {
		return KERNEL_STATUS_OK;
	}
	char *dst = out->ptr;
	if (codec->bits == 4 && codec->group == 2) {
		for (size_t index = 0; index < raw.len; index++) {
			const uint8_t byte = raw.ptr[index];
			dst[index * 2] = codec->alphabet[byte >> 4];
			dst[(index * 2) + 1] = codec->alphabet[byte & 0xF];
		}
		out->used = raw.len * 2;
		return KERNEL_STATUS_OK;
	}
	if (codec->bits == 6 && codec->group == 4) {
		size_t written = 0;
		size_t index = 0;
		while (index + 3 <= raw.len) {
			const uint32_t triple =
				((uint32_t)raw.ptr[index] << 16) |
				((uint32_t)raw.ptr[index + 1] << 8) |
				(uint32_t)raw.ptr[index + 2];
			dst[written++] = codec->alphabet[(triple >> 18) & 0x3F];
			dst[written++] = codec->alphabet[(triple >> 12) & 0x3F];
			dst[written++] = codec->alphabet[(triple >> 6) & 0x3F];
			dst[written++] = codec->alphabet[triple & 0x3F];
			index += 3;
		}
		if (raw.len - index == 1) {
			const uint32_t triple = (uint32_t)raw.ptr[index] << 16;
			dst[written++] = codec->alphabet[(triple >> 18) & 0x3F];
			dst[written++] = codec->alphabet[(triple >> 12) & 0x3F];
		} else if (raw.len - index == 2) {
			const uint32_t triple =
				((uint32_t)raw.ptr[index] << 16) |
				((uint32_t)raw.ptr[index + 1] << 8);
			dst[written++] = codec->alphabet[(triple >> 18) & 0x3F];
			dst[written++] = codec->alphabet[(triple >> 12) & 0x3F];
			dst[written++] = codec->alphabet[(triple >> 6) & 0x3F];
		}
		if (codec->pad != '\0') {
			while (written % codec->group != 0) {
				dst[written++] = codec->pad;
			}
		}
		out->used = written;
		return KERNEL_STATUS_OK;
	}
	const uint32_t mask = (UINT32_C(1) << codec->bits) - 1;
	uint32_t accumulator = 0;
	unsigned bits = 0;
	size_t written = 0;
	for (size_t index = 0; index < raw.len; index++) {
		accumulator = (accumulator << 8) | raw.ptr[index];
		bits += 8;
		while (bits >= codec->bits) {
			bits -= codec->bits;
			dst[written++] =
				codec->alphabet[(accumulator >> bits) & mask];
		}
	}
	if (bits > 0) {
		dst[written++] =
			codec->alphabet[(accumulator << (codec->bits - bits)) &
					mask];
	}
	if (codec->pad != '\0') {
		while (written % codec->group != 0) {
			dst[written++] = codec->pad;
		}
	}
	out->used = written;
	return KERNEL_STATUS_OK;
}

#define KCODEC_ASCII 128U

static void codec_values(const struct codec *codec,
			 uint8_t values[KCODEC_ASCII])
{
	memset(values, 0, KCODEC_ASCII);
	for (unsigned index = 0; index < (1U << codec->bits); index++) {
		const uint8_t symbol = (uint8_t)codec->alphabet[index];
		if (symbol < KCODEC_ASCII) {
			values[symbol] = (uint8_t)(index + 1);
			if (codec->fold_case) {
				values[kascii_lower(symbol)] =
					(uint8_t)(index + 1);
			}
		}
	}
}

#define KCODEC_MAP_FLOOR 16U

static int codec_value(const struct codec *codec, const uint8_t *values,
		       uint8_t byte)
{
	if (codec->fold_case) {
		byte = kascii_lower(byte);
	}
	if (values != nullptr) {
		return byte < KCODEC_ASCII && values[byte] != 0 ?
			       (int)values[byte] - 1 :
			       -1;
	}
	const char *found =
		memchr(codec->alphabet, byte, (size_t)1 << codec->bits);
	return found == nullptr ? -1 : (int)(found - codec->alphabet);
}

static size_t codec_padding(const struct codec *codec, const char *text,
			    size_t text_length)
{
	if (codec->pad == '\0' || text_length == 0 ||
	    text[text_length - 1] != codec->pad) {
		return 0;
	}
	return (text_length > 1 && text[text_length - 2] == codec->pad) ? 2 : 1;
}

static kernel_status codec_decode(const struct codec *codec, kernel_slice text,
				  kernel_out *out)
{
	if ((text.ptr == nullptr && text.len > 0) || out == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (text.len % codec->group != 0) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const char *bytes = (const char *)(const void *)text.ptr;
	const size_t padding = codec_padding(codec, bytes, text.len);
	const size_t required =
		((text.len / codec->group) * codec_group_bytes(codec)) -
		padding;
	out->used = required;
	if (required == 0) {
		return KERNEL_STATUS_OK;
	}
	if (out->capacity < required) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (out->ptr == nullptr) {
		return KERNEL_STATUS_OK;
	}
	uint8_t *dst = out->ptr;
	const size_t payload = text.len - padding;
	uint8_t map[KCODEC_ASCII];
	const uint8_t *values = nullptr;
	if (text.len >= KCODEC_MAP_FLOOR) {
		codec_values(codec, map);
		values = map;
	}
	if (values != nullptr && codec->bits == 4 && codec->group == 2 &&
	    padding == 0) {
		size_t written = 0;
		for (size_t index = 0; index + 1 < text.len; index += 2) {
			uint8_t hi = (uint8_t)bytes[index];
			uint8_t lo = (uint8_t)bytes[index + 1];
			if (codec->fold_case) {
				hi = kascii_lower(hi);
				lo = kascii_lower(lo);
			}
			if (hi >= KCODEC_ASCII || lo >= KCODEC_ASCII ||
			    values[hi] == 0 || values[lo] == 0) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			dst[written++] =
				(uint8_t)(((unsigned)(values[hi] - 1) << 4) |
					  (unsigned)(values[lo] - 1));
		}
		out->used = written;
		return KERNEL_STATUS_OK;
	}
	if (values != nullptr && codec->bits == 6 && codec->group == 4) {
		size_t written = 0;
		const size_t groups = text.len / codec->group;
		for (size_t group_index = 0; group_index < groups;
		     group_index++) {
			const size_t group_pad =
				group_index + 1 == groups ? padding : 0;
			uint32_t decoded[4] = { 0, 0, 0, 0 };
			const size_t base = group_index * codec->group;
			for (size_t step = 0; step + group_pad < codec->group;
			     step++) {
				uint8_t byte = (uint8_t)bytes[base + step];
				if (codec->fold_case) {
					byte = kascii_lower(byte);
				}
				if (byte >= KCODEC_ASCII || values[byte] == 0) {
					return KERNEL_STATUS_INVALID_DATA;
				}
				decoded[step] = (uint32_t)(values[byte] - 1);
			}
			const uint32_t triple = (decoded[0] << 18) |
						(decoded[1] << 12) |
						(decoded[2] << 6) | decoded[3];
			if (group_pad < 3) {
				dst[written++] = (uint8_t)(triple >> 16);
			}
			if (group_pad < 2) {
				dst[written++] = (uint8_t)(triple >> 8);
			}
			if (group_pad < 1) {
				dst[written++] = (uint8_t)triple;
			}
		}
		out->used = written;
		return KERNEL_STATUS_OK;
	}
	uint32_t accumulator = 0;
	unsigned bits = 0;
	size_t written = 0;
	for (size_t index = 0; index < text.len; index++) {
		uint32_t value = 0;
		if (index < payload) {
			const int decoded = codec_value(codec, values,
							(uint8_t)bytes[index]);
			if (decoded < 0) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			value = (uint32_t)decoded;
		}
		accumulator = (accumulator << codec->bits) | value;
		bits += codec->bits;
		if (bits >= 8 && written < required) {
			bits -= 8;
			dst[written++] = (uint8_t)(accumulator >> bits);
		}
	}
	out->used = written;
	return KERNEL_STATUS_OK;
}

static const struct codec *codec_of(kernel_codec codec)
{
	switch (codec) {
	case KERNEL_CODEC_BASE64:
		return &base64_codec;
	case KERNEL_CODEC_HEX:
		return &hex_codec;
	}
	return nullptr;
}

size_t kernel_codec_encoded_size(kernel_codec codec, size_t raw_length)
{
	const struct codec *entry = codec_of(codec);
	return entry == nullptr ? 0 : codec_encoded_size(entry, raw_length);
}

kernel_status kernel_codec_encode(kernel_codec codec, kernel_slice raw,
				  kernel_out *out)
{
	const struct codec *entry = codec_of(codec);
	if (entry == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	return codec_encode(entry, raw, out);
}

kernel_status kernel_codec_decode(kernel_codec codec, kernel_slice text,
				  kernel_out *out)
{
	const struct codec *entry = codec_of(codec);
	if (entry == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	return codec_decode(entry, text, out);
}
