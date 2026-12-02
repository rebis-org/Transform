#ifndef KERNEL_CRYPT_H
#define KERNEL_CRYPT_H

#include "bytes.h"

void kernel_wipe(void *bytes, size_t length);
uint32_t kernel_crc32(const uint8_t *bytes, size_t length);
KERNEL_NODISCARD
kernel_status kernel_aes_cbc_decrypt(const uint8_t *key, size_t key_length,
				     const uint8_t iv[16], uint8_t *dst,
				     const uint8_t *src, size_t length);
KERNEL_NODISCARD
kernel_status kernel_rar5_header_keys(const uint8_t *password,
				      size_t password_length,
				      const uint8_t salt[16], uint8_t lg2count,
				      uint8_t out_key[32],
				      uint8_t out_hash_key[32],
				      uint8_t out_pswcheck[32]);
void kernel_rar4_header_keys(const uint8_t *password_utf16le,
			     size_t password_length, const uint8_t salt[8],
			     uint8_t out_key[16], uint8_t out_iv[16]);
KERNEL_NODISCARD
kernel_status kernel_password_to_utf16le(const uint8_t *password,
					 size_t password_length, uint8_t *out,
					 size_t out_capacity, size_t max_units,
					 size_t *out_length);
#endif
