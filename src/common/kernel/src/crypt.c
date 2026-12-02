#if defined(__APPLE__) || defined(_MSC_VER)
// NOLINTNEXTLINE(bugprone-reserved-identifier, cert-dcl37-c, cert-dcl51-cpp)
#define __STDC_WANT_LIB_EXT1__ 1
#endif
#if defined(__linux__) && !defined(__ANDROID__) && !defined(__OHOS__)
#define _DEFAULT_SOURCE 1
#endif

#if defined(__APPLE__) || defined(_MSC_VER)
#define KERNEL_CLEAR_PRIMITIVE 1
#elif (defined(__linux__) && !defined(__ANDROID__) && !defined(__OHOS__)) ||   \
	defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__) || \
	defined(__DragonFly__)
#define KERNEL_CLEAR_PRIMITIVE 2
#else
#define KERNEL_CLEAR_PRIMITIVE 0
#endif

#include "crypt.h"
#include "text.h"

#if KERNEL_CLEAR_PRIMITIVE == 2 &&                                             \
	(defined(__FreeBSD__) || defined(__OpenBSD__) ||                       \
	 defined(__NetBSD__) || defined(__DragonFly__))
#include <strings.h>
#endif

void kernel_wipe(void *bytes, size_t length)
{
#if KERNEL_CLEAR_PRIMITIVE == 1
	(void)memset_s(bytes, length, 0, length);
#elif KERNEL_CLEAR_PRIMITIVE == 2
	explicit_bzero(bytes, length);
#else
	volatile uint8_t *cursor = (volatile uint8_t *)bytes;
	while (length-- != 0) {
		*cursor++ = 0;
	}
#endif
}

#if defined(__APPLE__) && defined(__aarch64__) && defined(__clang__)
#define KERNEL_ARM_CRYPTO 1
#else
#define KERNEL_ARM_CRYPTO 0
#endif
#if KERNEL_ARM_CRYPTO
#include <arm_neon.h>
#define KERNEL_CRC32_TARGET  __attribute__((target("crc")))
#define KERNEL_SHA1_TARGET   __attribute__((target("sha2")))
#define KERNEL_SHA256_TARGET __attribute__((target("sha2")))
#define KERNEL_AES_TARGET    __attribute__((target("aes")))
#else
#define KERNEL_CRC32_TARGET
#define KERNEL_SHA1_TARGET
#define KERNEL_SHA256_TARGET
#define KERNEL_AES_TARGET
#endif

#if !KERNEL_ARM_CRYPTO
#include "crc.h"
#endif

KERNEL_CRC32_TARGET uint32_t kernel_crc32(const uint8_t *bytes, size_t length)
{
	uint32_t crc = UINT32_C(0xFFFFFFFF);
#if KERNEL_ARM_CRYPTO

	while (length >= 8) {
		crc = (uint32_t)__builtin_arm_crc32d(crc,
						     kload(bytes, 8, false));
		bytes += 8;
		length -= 8;
	}
	while (length >= 4) {
		crc = (uint32_t)__builtin_arm_crc32w(crc, kload32le(bytes));
		bytes += 4;
		length -= 4;
	}
	while (length >= 2) {
		crc = (uint32_t)__builtin_arm_crc32h(crc, kload16le(bytes));
		bytes += 2;
		length -= 2;
	}
	if (length > 0) {
		crc = (uint32_t)__builtin_arm_crc32b(crc, bytes[0]);
	}
#else

	while (length >= 16) {
		const uint32_t one = crc ^ kload32le(bytes);
		const uint32_t two = kload32le(bytes + 4);
		const uint32_t three = kload32le(bytes + 8);
		const uint32_t four = kload32le(bytes + 12);
		crc = kernel_crc32_tables[15][one & 0xFF] ^
		      kernel_crc32_tables[14][(one >> 8) & 0xFF] ^
		      kernel_crc32_tables[13][(one >> 16) & 0xFF] ^
		      kernel_crc32_tables[12][(one >> 24) & 0xFF] ^
		      kernel_crc32_tables[11][two & 0xFF] ^
		      kernel_crc32_tables[10][(two >> 8) & 0xFF] ^
		      kernel_crc32_tables[9][(two >> 16) & 0xFF] ^
		      kernel_crc32_tables[8][(two >> 24) & 0xFF] ^
		      kernel_crc32_tables[7][three & 0xFF] ^
		      kernel_crc32_tables[6][(three >> 8) & 0xFF] ^
		      kernel_crc32_tables[5][(three >> 16) & 0xFF] ^
		      kernel_crc32_tables[4][(three >> 24) & 0xFF] ^
		      kernel_crc32_tables[3][four & 0xFF] ^
		      kernel_crc32_tables[2][(four >> 8) & 0xFF] ^
		      kernel_crc32_tables[1][(four >> 16) & 0xFF] ^
		      kernel_crc32_tables[0][(four >> 24) & 0xFF];
		bytes += 16;
		length -= 16;
	}
	for (size_t index = 0; index < length; index++) {
		crc = kernel_crc32_tables[0][(crc ^ bytes[index]) & 0xFF] ^
		      (crc >> 8);
	}
#endif
	return crc ^ UINT32_C(0xFFFFFFFF);
}

#if !KERNEL_ARM_CRYPTO
static uint32_t kernel_rotl32(uint32_t value, unsigned count)
{
	count &= 31;
	return (value << count) | (value >> ((32 - count) & 31));
}
#endif

static uint32_t kernel_rotr32(uint32_t value, unsigned count)
{
	count &= 31;
	return (value >> count) | (value << ((32 - count) & 31));
}
struct kernel_sha_spec;

struct kernel_sha {
	uint32_t state[8];
	uint64_t total_length;
	uint8_t block[64];
	size_t block_used;
	const struct kernel_sha_spec *spec;
};

typedef void (*kernel_compress_fn)(uint32_t *state, const uint8_t block[64]);
typedef void (*kernel_schedule_fn)(uint32_t *state, const uint8_t block[64],
				   uint32_t schedule[16]);

struct kernel_sha_spec {
	size_t words;
	const uint32_t *initial;
	kernel_compress_fn compress;
	kernel_schedule_fn compress_schedule;
};

static void kernel_sha1_block(uint32_t *state, const uint8_t block[64],
			      uint32_t schedule[16]);
static void kernel_sha1_compress(uint32_t *state, const uint8_t block[64]);
static void kernel_sha256_compress(uint32_t *state, const uint8_t block[64]);
static const uint32_t kernel_sha1_initial[5] = {
	UINT32_C(0x67452301), UINT32_C(0xEFCDAB89), UINT32_C(0x98BADCFE),
	UINT32_C(0x10325476), UINT32_C(0xC3D2E1F0),
};
static const struct kernel_sha_spec kernel_sha1_spec = {
	5,
	kernel_sha1_initial,
	kernel_sha1_compress,
	kernel_sha1_block,
};
static const uint32_t kernel_sha256_initial[8] = {
	UINT32_C(0x6A09E667), UINT32_C(0xBB67AE85), UINT32_C(0x3C6EF372),
	UINT32_C(0xA54FF53A), UINT32_C(0x510E527F), UINT32_C(0x9B05688C),
	UINT32_C(0x1F83D9AB), UINT32_C(0x5BE0CD19),
};

static void kernel_sha_init(struct kernel_sha *sha,
			    const struct kernel_sha_spec *spec)
{
	memset(sha, 0, sizeof(*sha));
	sha->spec = spec;
	memcpy(sha->state, spec->initial,
	       spec->words * sizeof(spec->initial[0]));
}

static void kernel_sha_feed(struct kernel_sha *sha, const uint8_t *data,
			    size_t length)
{
	sha->total_length += length;
	while (length > 0) {
		if (sha->block_used == 0 && length >= sizeof(sha->block)) {
			sha->spec->compress(sha->state, data);
			data += sizeof(sha->block);
			length -= sizeof(sha->block);
			continue;
		}
		const size_t room = sizeof(sha->block) - sha->block_used;
		const size_t take = length < room ? length : room;
		memcpy(sha->block + sha->block_used, data, take);
		sha->block_used += take;
		data += take;
		length -= take;
		if (sha->block_used == sizeof(sha->block)) {
			sha->spec->compress(sha->state, sha->block);
			sha->block_used = 0;
		}
	}
}

static void kernel_sha_feed_rar29(struct kernel_sha *sha, uint8_t *data,
				  size_t length)
{
	size_t used = sha->block_used;
	sha->total_length += length;
	size_t i = 0;
	if (used + length > sizeof(sha->block) - 1) {
		i = sizeof(sha->block) - used;
		memcpy(sha->block + used, data, i);
		sha->spec->compress(sha->state, sha->block);
		used = 0;
		for (; i + sizeof(sha->block) - 1 < length;
		     i += sizeof(sha->block)) {
			uint32_t schedule[16];
			sha->spec->compress_schedule(sha->state, data + i,
						     schedule);
			for (size_t word = 0; word < 16; word++) {
				kstore32le(data + i + (word * 4),
					   schedule[word]);
			}
		}
	}
	if (length > i) {
		memcpy(sha->block + used, data + i, length - i);
		used += length - i;
	}
	sha->block_used = used;
}

static void kernel_sha_pad(struct kernel_sha *sha)
{
	const uint64_t bits = sha->total_length * 8;
	const size_t zeros =
		(sha->block_used < 56 ? 56 : 120) - sha->block_used - 1;
	uint8_t tail[1 + 120 + 8] = { 0x80 };
	kstore(tail + 1 + zeros, 8, bits, true);
	kernel_sha_feed(sha, tail, 1 + zeros + 8);
}

static void kernel_sha_final(struct kernel_sha *sha, uint8_t *out)
{
	kernel_sha_pad(sha);
	for (size_t word = 0; word < sha->spec->words; word++) {
		out[(word * 4)] = (uint8_t)(sha->state[word] >> 24);
		out[(word * 4) + 1] = (uint8_t)(sha->state[word] >> 16);
		out[(word * 4) + 2] = (uint8_t)(sha->state[word] >> 8);
		out[(word * 4) + 3] = (uint8_t)sha->state[word];
	}
	memset(sha, 0, sizeof(*sha));
}

#if !KERNEL_ARM_CRYPTO
static void kernel_sha1_block(uint32_t *state, const uint8_t block[64],
			      uint32_t schedule[16])
{
	uint32_t words[80];
	for (size_t index = 0; index < 16; index++) {
		words[index] = kload32be(&block[index * 4]);
	}
	for (size_t index = 16; index < 80; index++) {
		words[index] = kernel_rotl32(
			words[index - 3] ^ words[index - 8] ^
				words[index - 14] ^ words[index - 16],
			1);
	}
	if (schedule != nullptr) {
		memcpy(schedule, &words[64], 16 * sizeof(*schedule));
	}
	uint32_t a = state[0];
	uint32_t b = state[1];
	uint32_t c = state[2];
	uint32_t d = state[3];
	uint32_t e = state[4];
	for (size_t index = 0; index < 80; index++) {
		uint32_t choose = 0;
		uint32_t constant = 0;
		if (index < 20) {
			choose = (b & c) | ((~b) & d);
			constant = UINT32_C(0x5A827999);
		} else if (index < 40) {
			choose = b ^ c ^ d;
			constant = UINT32_C(0x6ED9EBA1);
		} else if (index < 60) {
			choose = (b & c) | (b & d) | (c & d);
			constant = UINT32_C(0x8F1BBCDC);
		} else {
			choose = b ^ c ^ d;
			constant = UINT32_C(0xCA62C1D6);
		}
		const uint32_t temp = kernel_rotl32(a, 5) + choose + e +
				      constant + words[index];
		e = d;
		d = c;
		c = kernel_rotl32(b, 30);
		b = a;
		a = temp;
	}
	state[0] += a;
	state[1] += b;
	state[2] += c;
	state[3] += d;
	state[4] += e;
}

static void kernel_sha1_compress(uint32_t *state, const uint8_t block[64])
{
	kernel_sha1_block(state, block, nullptr);
}
#else

KERNEL_SHA1_TARGET static void kernel_sha1_block(uint32_t *state,
						 const uint8_t block[64],
						 uint32_t schedule[16])
{
	static const uint32_t constants[4] = {
		UINT32_C(0x5A827999),
		UINT32_C(0x6ED9EBA1),
		UINT32_C(0x8F1BBCDC),
		UINT32_C(0xCA62C1D6),
	};
	uint32x4_t abcd = vld1q_u32(state);
	uint32_t digest = state[4];
	uint32x4_t words[4];
	for (size_t index = 0; index < 4; index++) {
		words[index] = vreinterpretq_u32_u8(
			vrev32q_u8(vld1q_u8(block + (index * 16))));
	}
	for (size_t group = 0; group < 20; group++) {
		const size_t quad = group % 4;
		const uint32x4_t round = vaddq_u32(
			words[quad], vdupq_n_u32(constants[group / 5]));
		const uint32_t carried = vsha1h_u32(vgetq_lane_u32(abcd, 0));
		if (group < 5) {
			abcd = vsha1cq_u32(abcd, digest, round);
		} else if (group < 15) {
			abcd = (group < 10) ? vsha1pq_u32(abcd, digest, round) :
					      vsha1mq_u32(abcd, digest, round);
		} else {
			abcd = vsha1pq_u32(abcd, digest, round);
		}
		digest = carried;
		if (group < 16) {
			words[quad] = vsha1su0q_u32(words[quad],
						    words[(quad + 1) % 4],
						    words[(quad + 2) % 4]);
			words[quad] = vsha1su1q_u32(words[quad],
						    words[(quad + 3) % 4]);
		}
	}
	uint32_t final[5];
	vst1q_u32(final, abcd);
	if (schedule != nullptr) {
		for (size_t index = 0; index < 4; index++) {
			vst1q_u32(schedule + (index * 4), words[index]);
		}
	}
	state[0] += final[0];
	state[1] += final[1];
	state[2] += final[2];
	state[3] += final[3];
	state[4] += digest;
}

static void kernel_sha1_compress(uint32_t *state, const uint8_t block[64])
{
	kernel_sha1_block(state, block, nullptr);
}
#endif

static const uint32_t kernel_sha256_k[64] = {
	UINT32_C(0x428A2F98), UINT32_C(0x71374491), UINT32_C(0xB5C0FBCF),
	UINT32_C(0xE9B5DBA5), UINT32_C(0x3956C25B), UINT32_C(0x59F111F1),
	UINT32_C(0x923F82A4), UINT32_C(0xAB1C5ED5), UINT32_C(0xD807AA98),
	UINT32_C(0x12835B01), UINT32_C(0x243185BE), UINT32_C(0x550C7DC3),
	UINT32_C(0x72BE5D74), UINT32_C(0x80DEB1FE), UINT32_C(0x9BDC06A7),
	UINT32_C(0xC19BF174), UINT32_C(0xE49B69C1), UINT32_C(0xEFBE4786),
	UINT32_C(0x0FC19DC6), UINT32_C(0x240CA1CC), UINT32_C(0x2DE92C6F),
	UINT32_C(0x4A7484AA), UINT32_C(0x5CB0A9DC), UINT32_C(0x76F988DA),
	UINT32_C(0x983E5152), UINT32_C(0xA831C66D), UINT32_C(0xB00327C8),
	UINT32_C(0xBF597FC7), UINT32_C(0xC6E00BF3), UINT32_C(0xD5A79147),
	UINT32_C(0x06CA6351), UINT32_C(0x14292967), UINT32_C(0x27B70A85),
	UINT32_C(0x2E1B2138), UINT32_C(0x4D2C6DFC), UINT32_C(0x53380D13),
	UINT32_C(0x650A7354), UINT32_C(0x766A0ABB), UINT32_C(0x81C2C92E),
	UINT32_C(0x92722C85), UINT32_C(0xA2BFE8A1), UINT32_C(0xA81A664B),
	UINT32_C(0xC24B8B70), UINT32_C(0xC76C51A3), UINT32_C(0xD192E819),
	UINT32_C(0xD6990624), UINT32_C(0xF40E3585), UINT32_C(0x106AA070),
	UINT32_C(0x19A4C116), UINT32_C(0x1E376C08), UINT32_C(0x2748774C),
	UINT32_C(0x34B0BCB5), UINT32_C(0x391C0CB3), UINT32_C(0x4ED8AA4A),
	UINT32_C(0x5B9CCA4F), UINT32_C(0x682E6FF3), UINT32_C(0x748F82EE),
	UINT32_C(0x78A5636F), UINT32_C(0x84C87814), UINT32_C(0x8CC70208),
	UINT32_C(0x90BEFFFA), UINT32_C(0xA4506CEB), UINT32_C(0xBEF9A3F7),
	UINT32_C(0xC67178F2),
};

#if !KERNEL_ARM_CRYPTO
static void kernel_sha256_compress(uint32_t *state, const uint8_t block[64])
{
	uint32_t words[64];
	for (size_t index = 0; index < 16; index++) {
		words[index] = kload32be(&block[index * 4]);
	}
	for (size_t index = 16; index < 64; index++) {
		const uint32_t low = kernel_rotr32(words[index - 15], 7) ^
				     kernel_rotr32(words[index - 15], 18) ^
				     (words[index - 15] >> 3);
		const uint32_t high = kernel_rotr32(words[index - 2], 17) ^
				      kernel_rotr32(words[index - 2], 19) ^
				      (words[index - 2] >> 10);
		words[index] =
			words[index - 16] + low + words[index - 7] + high;
	}
	uint32_t a = state[0];
	uint32_t b = state[1];
	uint32_t c = state[2];
	uint32_t d = state[3];
	uint32_t e = state[4];
	uint32_t f = state[5];
	uint32_t g = state[6];
	uint32_t h = state[7];
	for (size_t index = 0; index < 64; index++) {
		const uint32_t fold = kernel_rotr32(e, 6) ^
				      kernel_rotr32(e, 11) ^
				      kernel_rotr32(e, 25);
		const uint32_t choose = (e & f) ^ ((~e) & g);
		const uint32_t temp1 = h + fold + choose +
				       kernel_sha256_k[index] + words[index];
		const uint32_t spread = kernel_rotr32(a, 2) ^
					kernel_rotr32(a, 13) ^
					kernel_rotr32(a, 22);
		const uint32_t majority = (a & b) ^ (a & c) ^ (b & c);
		const uint32_t temp2 = spread + majority;
		h = g;
		g = f;
		f = e;
		e = d + temp1;
		d = c;
		c = b;
		b = a;
		a = temp1 + temp2;
	}
	state[0] += a;
	state[1] += b;
	state[2] += c;
	state[3] += d;
	state[4] += e;
	state[5] += f;
	state[6] += g;
	state[7] += h;
}
#else

KERNEL_SHA256_TARGET static void kernel_sha256_compress(uint32_t *state,
							const uint8_t block[64])
{
	uint32_t words[64];
	for (size_t index = 0; index < 16; index++) {
		words[index] = kload32be(&block[index * 4]);
	}
	for (size_t index = 16; index < 64; index++) {
		const uint32_t low = kernel_rotr32(words[index - 15], 7) ^
				     kernel_rotr32(words[index - 15], 18) ^
				     (words[index - 15] >> 3);
		const uint32_t high = kernel_rotr32(words[index - 2], 17) ^
				      kernel_rotr32(words[index - 2], 19) ^
				      (words[index - 2] >> 10);
		words[index] =
			words[index - 16] + low + words[index - 7] + high;
	}
	uint32x4_t state0 = vld1q_u32(state);
	uint32x4_t state1 = vld1q_u32(state + 4);
	const uint32x4_t saved0 = state0;
	const uint32x4_t saved1 = state1;
	for (size_t index = 0; index < 64; index += 4) {
		const uint32x4_t round =
			vaddq_u32(vld1q_u32(kernel_sha256_k + index),
				  vld1q_u32(words + index));
		const uint32x4_t carried = state0;
		state0 = vsha256hq_u32(state0, state1, round);
		state1 = vsha256h2q_u32(state1, carried, round);
	}
	state0 = vaddq_u32(state0, saved0);
	state1 = vaddq_u32(state1, saved1);
	vst1q_u32(state, state0);
	vst1q_u32(state + 4, state1);
}
#endif
static const struct kernel_sha_spec kernel_sha256_spec = {
	8,
	kernel_sha256_initial,
	kernel_sha256_compress,
	nullptr,
};

static void kernel_sha256(const uint8_t *data, size_t length, uint8_t out[32])
{
	struct kernel_sha sha;
	kernel_sha_init(&sha, &kernel_sha256_spec);
	kernel_sha_feed(&sha, data, length);
	kernel_sha_final(&sha, out);
}

static void kernel_hmac_sha256(const uint8_t *key, size_t key_length,
			       const uint8_t *data, size_t data_length,
			       uint8_t out[32])
{
	uint8_t key_block[64];
	uint8_t inner[64];
	uint8_t outer[64];
	uint8_t inner_digest[32];
	struct kernel_sha sha;
	memset(key_block, 0, sizeof(key_block));
	if (key_length > sizeof(key_block)) {
		kernel_sha256(key, key_length, key_block);
	} else if (key_length > 0) {
		memcpy(key_block, key, key_length);
	}
	for (size_t index = 0; index < sizeof(key_block); index++) {
		inner[index] = (uint8_t)(key_block[index] ^ 0x36);
		outer[index] = (uint8_t)(key_block[index] ^ 0x5C);
	}
	kernel_sha_init(&sha, &kernel_sha256_spec);
	kernel_sha_feed(&sha, inner, sizeof(inner));
	kernel_sha_feed(&sha, data, data_length);
	kernel_sha_final(&sha, inner_digest);
	kernel_sha_init(&sha, &kernel_sha256_spec);
	kernel_sha_feed(&sha, outer, sizeof(outer));
	kernel_sha_feed(&sha, inner_digest, sizeof(inner_digest));
	kernel_sha_final(&sha, out);
	kernel_wipe(key_block, sizeof(key_block));
	kernel_wipe(inner, sizeof(inner));
	kernel_wipe(outer, sizeof(outer));
}

static const uint8_t kernel_aes_sbox[256] = {
	0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b,
	0xfe, 0xd7, 0xab, 0x76, 0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0,
	0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0, 0xb7, 0xfd, 0x93, 0x26,
	0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
	0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2,
	0xeb, 0x27, 0xb2, 0x75, 0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0,
	0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84, 0x53, 0xd1, 0x00, 0xed,
	0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
	0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f,
	0x50, 0x3c, 0x9f, 0xa8, 0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5,
	0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2, 0xcd, 0x0c, 0x13, 0xec,
	0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
	0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14,
	0xde, 0x5e, 0x0b, 0xdb, 0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c,
	0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79, 0xe7, 0xc8, 0x37, 0x6d,
	0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
	0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f,
	0x4b, 0xbd, 0x8b, 0x8a, 0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e,
	0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e, 0xe1, 0xf8, 0x98, 0x11,
	0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
	0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f,
	0xb0, 0x54, 0xbb, 0x16,
};
#if !KERNEL_ARM_CRYPTO
static const uint8_t kernel_aes_inv_sbox[256] = {
	0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e,
	0x81, 0xf3, 0xd7, 0xfb, 0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87,
	0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb, 0x54, 0x7b, 0x94, 0x32,
	0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
	0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49,
	0x6d, 0x8b, 0xd1, 0x25, 0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16,
	0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92, 0x6c, 0x70, 0x48, 0x50,
	0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
	0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05,
	0xb8, 0xb3, 0x45, 0x06, 0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02,
	0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b, 0x3a, 0x91, 0x11, 0x41,
	0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
	0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8,
	0x1c, 0x75, 0xdf, 0x6e, 0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89,
	0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b, 0xfc, 0x56, 0x3e, 0x4b,
	0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
	0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59,
	0x27, 0x80, 0xec, 0x5f, 0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d,
	0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef, 0xa0, 0xe0, 0x3b, 0x4d,
	0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
	0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63,
	0x55, 0x21, 0x0c, 0x7d,
};
#endif

static uint32_t kernel_aes_subword(uint32_t word)
{
	uint32_t out = 0;
	for (size_t byte = 0; byte < 4; byte++) {
		out |= (uint32_t)kernel_aes_sbox[(word >> (byte * 8)) & 0xFF]
		       << (byte * 8);
	}
	return out;
}

#if !KERNEL_ARM_CRYPTO
static void kernel_aes_inv_shift_sub(uint8_t state[16])
{
	uint8_t shifted[16];
	for (size_t row = 0; row < 4; row++) {
		for (size_t column = 0; column < 4; column++) {
			shifted[(column * 4) + row] =
				state[(((column + 4 - row) % 4) * 4) + row];
		}
	}
	for (size_t index = 0; index < 16; index++) {
		state[index] = kernel_aes_inv_sbox[shifted[index]];
	}
}

static uint8_t kernel_aes_xtime(uint8_t value)
{
	return (uint8_t)(((unsigned)value << 1) ^
			 ((value & 0x80U) != 0 ? 0x1BU : 0x00U));
}

static void kernel_aes_inv_mix(uint8_t state[16])
{
	for (size_t column = 0; column < 4; column++) {
		uint8_t *a = &state[column * 4];
		const uint8_t twice0 = kernel_aes_xtime(
			kernel_aes_xtime((uint8_t)(a[0] ^ a[2])));
		const uint8_t twice1 = kernel_aes_xtime(
			kernel_aes_xtime((uint8_t)(a[1] ^ a[3])));
		a[0] ^= twice0;
		a[1] ^= twice1;
		a[2] ^= twice0;
		a[3] ^= twice1;
		const uint8_t all = (uint8_t)(a[0] ^ a[1] ^ a[2] ^ a[3]);
		const uint8_t first = a[0];
		a[0] ^= (uint8_t)(all ^
				  kernel_aes_xtime((uint8_t)(a[0] ^ a[1])));
		a[1] ^= (uint8_t)(all ^
				  kernel_aes_xtime((uint8_t)(a[1] ^ a[2])));
		a[2] ^= (uint8_t)(all ^
				  kernel_aes_xtime((uint8_t)(a[2] ^ a[3])));
		a[3] ^= (uint8_t)(all ^
				  kernel_aes_xtime((uint8_t)(a[3] ^ first)));
	}
}

#endif

static uint32_t kernel_aes_load_word(const uint8_t *round_keys, size_t index)
{
	uint32_t word = 0;
	memcpy(&word, round_keys + (index * sizeof(word)), sizeof(word));
	return word;
}

static void kernel_aes_store_word(uint8_t *round_keys, size_t index,
				  uint32_t word)
{
	memcpy(round_keys + (index * sizeof(word)), &word, sizeof(word));
}

static kernel_status kernel_aes_key_expand(const uint8_t *key,
					   size_t key_length,
					   uint8_t *round_keys,
					   size_t *out_rounds)
{
	if (key_length != 16 && key_length != 24 && key_length != 32) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const size_t words = key_length / 4;
	const size_t rounds = words + 6;
	static const uint8_t rcon[11] = { 0x00, 0x01, 0x02, 0x04, 0x08, 0x10,
					  0x20, 0x40, 0x80, 0x1B, 0x36 };
	memcpy(round_keys, key, key_length);
	for (size_t index = words; index < 4 * (rounds + 1); index++) {
		uint32_t temp = kernel_aes_load_word(round_keys, index - 1);
		if (index % words == 0) {
			const uint32_t rotated = (temp >> 8) | (temp << 24);
			temp = kernel_aes_subword(rotated) ^
			       rcon[index / words];
		} else if (words == 8 && index % words == 4) {
			temp = kernel_aes_subword(temp);
		}
		kernel_aes_store_word(
			round_keys, index,
			kernel_aes_load_word(round_keys, index - words) ^ temp);
	}
	*out_rounds = rounds;
	return KERNEL_STATUS_OK;
}

#if !KERNEL_ARM_CRYPTO
static void kernel_aes_decrypt_block(const uint8_t *round_keys, size_t rounds,
				     const uint8_t in[16], uint8_t out[16])
{
	uint8_t state[16];
	memcpy(state, in, 16);
	for (size_t index = 0; index < 16; index++) {
		state[index] ^= round_keys[(rounds * 16) + index];
	}
	for (size_t round = rounds - 1; round > 0; round--) {
		kernel_aes_inv_shift_sub(state);
		for (size_t index = 0; index < 16; index++) {
			state[index] ^= round_keys[(round * 16) + index];
		}
		kernel_aes_inv_mix(state);
	}
	kernel_aes_inv_shift_sub(state);
	for (size_t index = 0; index < 16; index++) {
		out[index] = (uint8_t)(state[index] ^ round_keys[index]);
	}
	kernel_wipe(state, sizeof(state));
}
#endif

kernel_status kernel_aes_cbc_decrypt(const uint8_t *key, size_t key_length,
				     const uint8_t iv[16], uint8_t *dst,
				     const uint8_t *src, size_t length)
{
	if (length % 16 != 0) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (length != 0 && (dst == nullptr || src == nullptr)) {
		return KERNEL_STATUS_INVALID_CALL;
	}

	if (length != 0 && dst < src + length && src < dst + length) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint8_t round_keys[240];
	size_t rounds = 0;
	kernel_status status =
		kernel_aes_key_expand(key, key_length, round_keys, &rounds);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
#if KERNEL_ARM_CRYPTO

	uint8x16_t round_vectors[15];
	for (size_t index = 0; index <= rounds; index++) {
		round_vectors[index] = vld1q_u8(round_keys + (index * 16));
	}
	for (size_t index = 1; index < rounds; index++) {
		round_vectors[index] = vaesimcq_u8(round_vectors[index]);
	}
	uint8x16_t chain = vld1q_u8(iv);

	size_t offset = 0;
	for (; offset + 128 <= length; offset += 128) {
		uint8x16_t s0 = vaesdq_u8(vld1q_u8(src + offset),
					  round_vectors[rounds]);
		uint8x16_t s1 = vaesdq_u8(vld1q_u8(src + offset + 16),
					  round_vectors[rounds]);
		uint8x16_t s2 = vaesdq_u8(vld1q_u8(src + offset + 32),
					  round_vectors[rounds]);
		uint8x16_t s3 = vaesdq_u8(vld1q_u8(src + offset + 48),
					  round_vectors[rounds]);
		uint8x16_t s4 = vaesdq_u8(vld1q_u8(src + offset + 64),
					  round_vectors[rounds]);
		uint8x16_t s5 = vaesdq_u8(vld1q_u8(src + offset + 80),
					  round_vectors[rounds]);
		uint8x16_t s6 = vaesdq_u8(vld1q_u8(src + offset + 96),
					  round_vectors[rounds]);
		uint8x16_t s7 = vaesdq_u8(vld1q_u8(src + offset + 112),
					  round_vectors[rounds]);
		for (size_t round = rounds - 1; round >= 1; round--) {
			const uint8x16_t round_key = round_vectors[round];
			s0 = vaesimcq_u8(s0);
			s1 = vaesimcq_u8(s1);
			s2 = vaesimcq_u8(s2);
			s3 = vaesimcq_u8(s3);
			s4 = vaesimcq_u8(s4);
			s5 = vaesimcq_u8(s5);
			s6 = vaesimcq_u8(s6);
			s7 = vaesimcq_u8(s7);
			s0 = vaesdq_u8(s0, round_key);
			s1 = vaesdq_u8(s1, round_key);
			s2 = vaesdq_u8(s2, round_key);
			s3 = vaesdq_u8(s3, round_key);
			s4 = vaesdq_u8(s4, round_key);
			s5 = vaesdq_u8(s5, round_key);
			s6 = vaesdq_u8(s6, round_key);
			s7 = vaesdq_u8(s7, round_key);
		}

		vst1q_u8(dst + offset,
			 veorq_u8(s0, veorq_u8(round_vectors[0], chain)));
		vst1q_u8(dst + offset + 16,
			 veorq_u8(s1, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset))));
		vst1q_u8(dst + offset + 32,
			 veorq_u8(s2, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 16))));
		vst1q_u8(dst + offset + 48,
			 veorq_u8(s3, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 32))));
		vst1q_u8(dst + offset + 64,
			 veorq_u8(s4, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 48))));
		vst1q_u8(dst + offset + 80,
			 veorq_u8(s5, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 64))));
		vst1q_u8(dst + offset + 96,
			 veorq_u8(s6, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 80))));
		vst1q_u8(dst + offset + 112,
			 veorq_u8(s7, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 96))));
		chain = vld1q_u8(src + offset + 112);
	}
	for (; offset + 64 <= length; offset += 64) {
		uint8x16_t s0 = vaesdq_u8(vld1q_u8(src + offset),
					  round_vectors[rounds]);
		uint8x16_t s1 = vaesdq_u8(vld1q_u8(src + offset + 16),
					  round_vectors[rounds]);
		uint8x16_t s2 = vaesdq_u8(vld1q_u8(src + offset + 32),
					  round_vectors[rounds]);
		uint8x16_t s3 = vaesdq_u8(vld1q_u8(src + offset + 48),
					  round_vectors[rounds]);
		for (size_t round = rounds - 1; round >= 1; round--) {
			const uint8x16_t round_key = round_vectors[round];
			s0 = vaesimcq_u8(s0);
			s1 = vaesimcq_u8(s1);
			s2 = vaesimcq_u8(s2);
			s3 = vaesimcq_u8(s3);
			s0 = vaesdq_u8(s0, round_key);
			s1 = vaesdq_u8(s1, round_key);
			s2 = vaesdq_u8(s2, round_key);
			s3 = vaesdq_u8(s3, round_key);
		}
		vst1q_u8(dst + offset,
			 veorq_u8(s0, veorq_u8(round_vectors[0], chain)));
		vst1q_u8(dst + offset + 16,
			 veorq_u8(s1, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset))));
		vst1q_u8(dst + offset + 32,
			 veorq_u8(s2, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 16))));
		vst1q_u8(dst + offset + 48,
			 veorq_u8(s3, veorq_u8(round_vectors[0],
					       vld1q_u8(src + offset + 32))));
		chain = vld1q_u8(src + offset + 48);
	}
	for (; offset < length; offset += 16) {
		uint8x16_t state = vaesdq_u8(vld1q_u8(src + offset),
					     round_vectors[rounds]);
		for (size_t round = rounds - 1; round >= 1; round--) {
			state = vaesimcq_u8(state);
			state = vaesdq_u8(state, round_vectors[round]);
		}
		state = veorq_u8(state, veorq_u8(round_vectors[0], chain));
		vst1q_u8(dst + offset, state);
		chain = vld1q_u8(src + offset);
	}

	kernel_wipe(round_vectors, sizeof(round_vectors));
	kernel_wipe(round_keys, sizeof(round_keys));
	return KERNEL_STATUS_OK;
#else
	uint8_t previous[16];
	memcpy(previous, iv, 16);
	for (size_t offset = 0; offset < length; offset += 16) {
		uint8_t block[16];
		kernel_aes_decrypt_block(round_keys, rounds, src + offset,
					 block);
		for (size_t index = 0; index < 16; index++) {
			dst[offset + index] =
				(uint8_t)(block[index] ^ previous[index]);
		}
		memcpy(previous, src + offset, 16);
	}
	kernel_wipe(round_keys, sizeof(round_keys));
	kernel_wipe(previous, sizeof(previous));
	return KERNEL_STATUS_OK;
#endif
}

static void kernel_rar5_fold(const uint8_t *password, size_t password_length,
			     uint8_t u[32], uint8_t acc[32])
{
	kernel_hmac_sha256(password, password_length, u, 32, u);
	for (size_t index = 0; index < 32; index++) {
		acc[index] ^= u[index];
	}
}

static void kernel_rar5_export(const uint8_t *password, size_t password_length,
			       uint8_t u[32], uint8_t acc[32], size_t folds,
			       uint8_t out[32])
{
	for (size_t index = 0; index < folds; index++) {
		kernel_rar5_fold(password, password_length, u, acc);
	}
	memcpy(out, acc, 32);
}

kernel_status kernel_rar5_header_keys(const uint8_t *password,
				      size_t password_length,
				      const uint8_t salt[16], uint8_t lg2count,
				      uint8_t out_key[32],
				      uint8_t out_hash_key[32],
				      uint8_t out_pswcheck[32])
{
	if (lg2count > 24) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint8_t salt_block[20];
	memcpy(salt_block, salt, 16);
	salt_block[16] = 0;
	salt_block[17] = 0;
	salt_block[18] = 0;
	salt_block[19] = 1;
	uint8_t u[32];
	kernel_hmac_sha256(password, password_length, salt_block,
			   sizeof(salt_block), u);
	uint8_t acc[32];
	memcpy(acc, u, 32);
	const uint32_t rounds = UINT32_C(1) << lg2count;
	for (uint32_t iteration = 1; iteration < rounds; iteration++) {
		kernel_rar5_fold(password, password_length, u, acc);
	}
	kernel_rar5_export(password, password_length, u, acc, 0, out_key);
	kernel_rar5_export(password, password_length, u, acc, 16, out_hash_key);
	kernel_rar5_export(password, password_length, u, acc, 16, out_pswcheck);
	kernel_wipe(salt_block, sizeof(salt_block));
	kernel_wipe(u, sizeof(u));
	kernel_wipe(acc, sizeof(acc));
	return KERNEL_STATUS_OK;
}

void kernel_rar4_header_keys(const uint8_t *password_utf16le,
			     size_t password_length, const uint8_t salt[8],
			     uint8_t out_key[16], uint8_t out_iv[16])
{
	const uint32_t hash_rounds = UINT32_C(0x40000);
	uint8_t raw[(2 * 127) + 8];
	size_t raw_length = password_length;
	if (password_length > sizeof(raw) - 8) {
		memset(out_key, 0, 16);
		memset(out_iv, 0, 16);
		return;
	}
	memcpy(raw, password_utf16le, password_length);
	if (salt != nullptr) {
		memcpy(raw + raw_length, salt, 8);
		raw_length += 8;
	}
	struct kernel_sha sha;
	kernel_sha_init(&sha, &kernel_sha1_spec);
	for (uint32_t round = 0; round < hash_rounds; round++) {
		kernel_sha_feed_rar29(&sha, raw, raw_length);
		const uint8_t num[3] = { (uint8_t)round, (uint8_t)(round >> 8),
					 (uint8_t)(round >> 16) };
		kernel_sha_feed(&sha, num, sizeof(num));
		if (round % (hash_rounds / 16) == 0) {
			struct kernel_sha fork = sha;
			uint8_t digest[20] = { 0 };
			kernel_sha_final(&fork, digest);
			out_iv[round / (hash_rounds / 16)] = digest[19];
		}
	}
	uint8_t digest[20];
	kernel_sha_final(&sha, digest);
	for (size_t word = 0; word < 4; word++) {
		for (size_t byte = 0; byte < 4; byte++) {
			out_key[(word * 4) + byte] =
				digest[(word * 4) + (3 - byte)];
		}
	}
	kernel_wipe(raw, sizeof(raw));
	kernel_wipe(digest, sizeof(digest));
}

static kernel_status kernel_utf16le_walk(const uint8_t *password,
					 size_t password_length, uint8_t *out,
					 size_t limit, size_t *out_units)
{
	size_t index = 0;
	size_t units = 0;
	while (index < password_length) {
		uint32_t code_point = 0;
		kernel_status status = kutf8_scalar(password, password_length,
						    &index, &code_point);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		const size_t want = code_point < 0x10000 ? 1 : 2;
		if (units + want > limit) {
			break;
		}
		if (out != nullptr) {
			if (want == 1) {
				out[units * 2] = (uint8_t)code_point;
				out[(units * 2) + 1] =
					(uint8_t)(code_point >> 8);
			} else {
				const uint32_t adjusted = code_point - 0x10000;
				const uint16_t high =
					(uint16_t)(0xD800 + (adjusted >> 10));
				const uint16_t low =
					(uint16_t)(0xDC00 + (adjusted & 0x3FF));
				out[units * 2] = (uint8_t)high;
				out[(units * 2) + 1] = (uint8_t)(high >> 8);
				out[(units * 2) + 2] = (uint8_t)low;
				out[(units * 2) + 3] = (uint8_t)(low >> 8);
			}
		}
		units += want;
	}
	*out_units = units;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_password_to_utf16le(const uint8_t *password,
					 size_t password_length, uint8_t *out,
					 size_t out_capacity, size_t max_units,
					 size_t *out_length)
{
	size_t units = 0;
	kernel_status status = kernel_utf16le_walk(password, password_length,
						   nullptr, max_units, &units);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (units > out_capacity / 2) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	status = kernel_utf16le_walk(password, password_length, out, max_units,
				     &units);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	*out_length = units * 2;
	return KERNEL_STATUS_OK;
}
