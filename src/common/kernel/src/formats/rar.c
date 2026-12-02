#include "crypt/crypt.h"
#include "format.h"
#define RAR5_HEADER_LIMIT   (UINT64_C(2) << 20)
#define RAR5_HEADER_SCRATCH ((size_t)RAR5_HEADER_LIMIT + 16U)
#define RAR4_HEADER_SCRATCH (64U * 1024U)

typedef struct rar5_hcrypt {
	bool active;
	uint8_t key[32];
} rar5_hcrypt;

typedef struct rar_pass {
	klisting list;
	const uint8_t *password;
	size_t password_length;
	uint8_t *scratch;
	size_t scratch_want;
	size_t cursor;
	bool seen_main;
	bool header_encrypted;
	rar5_hcrypt hcrypt;
} rar_pass;

static bool kvarint(kcur *cursor, size_t end, uint64_t *out)
{
	uint64_t value = 0;
	unsigned shift = 0;
	for (;;) {
		uint8_t byte = 0;
		if (!kfit(cursor->at, 1, end) || !kcur_le(cursor, &byte)) {
			return false;
		}

		if (shift >= 64 ||
		    (byte & 0x7F) > (uint8_t)(UINT64_MAX >> shift)) {
			return false;
		}
		value |= (uint64_t)(byte & 0x7F) << shift;
		if ((byte & 0x80) == 0) {
			*out = value;
			return true;
		}
		shift += 7;
	}
}

static kernel_status rar_scratch(rar_pass *pass, size_t want)
{
	if (want > pass->scratch_want) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (pass->scratch == NULL) {
		kernel_status status = KERNEL_STATUS_OK;
		pass->scratch = kernel_bump(pass->list.context,
					    pass->scratch_want, &status);
		if (pass->scratch == NULL) {
			return status;
		}
	}
	return KERNEL_STATUS_OK;
}

static kernel_status rar_emit(rar_pass *pass, const uint8_t *name,
			      size_t name_length, uint64_t unpacked_size,
			      uint64_t packed_size, bool is_encrypted,
			      bool staged)
{
	return klist_emit(&pass->list,
			  &(struct kentry){
				  .name = { name, name_length },
				  .size = unpacked_size,
				  .compressed = packed_size,
				  .kind = KERNEL_ENTRY_FILE,
				  .encrypted = is_encrypted,
				  .size_known = true,
				  .staged = staged,
			  },
			  NULL);
}

typedef struct rar5_block {
	uint64_t header_type;
	uint64_t header_flags;
	uint64_t extra_size;
	uint64_t archive_flags;
	uint64_t file_flags;
	uint64_t unpacked_size;
	uint64_t data_size;
	const uint8_t *name;
	size_t name_length;
	bool is_directory;
	bool has_crypt;
} rar5_block;

static kernel_status rar5_skip_extra(kcur *cursor, size_t end,
				     uint64_t extra_size, bool *out_has_crypt)
{
	size_t remaining = 0;
	if (!ksize_from(extra_size, &remaining)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	while (remaining > 0) {
		const size_t record_start = cursor->at;
		uint64_t record_size = 0;
		uint64_t record_type = 0;
		if (!kvarint(cursor, end, &record_size)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t type_start = cursor->at;
		if (!kvarint(cursor, end, &record_type) ||
		    record_size < (uint64_t)(cursor->at - type_start)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const uint64_t data_size =
			record_size - (uint64_t)(cursor->at - type_start);
		const size_t data_start = cursor->at;
		if (!kcur_skip(cursor, data_size)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t consumed = cursor->at - record_start;
		if (consumed > remaining) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (record_type == 0x01) {
			*out_has_crypt = true;
		} else if (record_type == 0x05) {
			return KERNEL_STATUS_UNSUPPORTED;
		} else if (record_type == 0x02 && data_size > 0) {
			kcur inner = kcur_at(cursor->s, data_start);
			uint64_t hash_type = 0;
			if (kvarint(&inner, cursor->at, &hash_type)) {
				const uint64_t type_bytes =
					(uint64_t)(inner.at - data_start);
				const uint64_t digest = hash_type == 0 ? 4 :
							hash_type == 1 ? 32 :
									 0;
				if (type_bytes > data_size ||
				    (digest != 0 &&
				     data_size - type_bytes < digest)) {
					return KERNEL_STATUS_INVALID_DATA;
				}
			}
		}
		remaining -= consumed;
	}
	return KERNEL_STATUS_OK;
}

static kernel_status rar5_fields(kcur *cursor, size_t end, rar5_block *block)
{
	if (!kvarint(cursor, end, &block->header_type) ||
	    !kvarint(cursor, end, &block->header_flags)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if ((block->header_flags & 0x0001) != 0 &&
	    !kvarint(cursor, end, &block->extra_size)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if ((block->header_flags & 0x0002) != 0 &&
	    !kvarint(cursor, end, &block->data_size)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	return KERNEL_STATUS_OK;
}

static kernel_status rar5_body(kcur *cursor, size_t body_end, rar5_block *block)
{
	switch (block->header_type) {
	case 1:
		if (!kvarint(cursor, body_end, &block->archive_flags)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if ((block->archive_flags & 0x0002) != 0) {
			uint64_t ignored = 0;
			if (!kvarint(cursor, body_end, &ignored)) {
				return KERNEL_STATUS_INVALID_DATA;
			}
		}
		return KERNEL_STATUS_OK;
	case 2:
	case 3: {
		if ((block->header_flags &
		     (0x0008 | 0x0010 | 0x0020 | 0x0040)) != 0) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		if (!kvarint(cursor, body_end, &block->file_flags) ||
		    !kvarint(cursor, body_end, &block->unpacked_size)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		uint64_t attributes = 0;
		if (!kvarint(cursor, body_end, &attributes)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t optional =
			((block->file_flags & 0x0002) != 0 ? 4U : 0U) +
			((block->file_flags & 0x0004) != 0 ? 4U : 0U);
		if (!kfit(cursor->at, optional, body_end)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		cursor->at += optional;
		uint64_t compression = 0;
		uint64_t host = 0;
		uint64_t name_length = 0;
		if (!kvarint(cursor, body_end, &compression) ||
		    !kvarint(cursor, body_end, &host) ||
		    !kvarint(cursor, body_end, &name_length)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		kslice name;
		if (!kcur_slice(cursor, (size_t)name_length, &name) ||
		    cursor->at > body_end) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		block->name = name.ptr;
		block->name_length = name.len;
		block->is_directory = (block->file_flags & 0x0001) != 0;
		if ((block->header_flags & 0x0001) != 0) {
			return rar5_skip_extra(cursor, body_end,
					       block->extra_size,
					       &block->has_crypt);
		}
		return KERNEL_STATUS_OK;
	}
	case 4:
		block->name = cursor->s.ptr + cursor->at;
		block->name_length = body_end - cursor->at;
		cursor->at = body_end;
		return KERNEL_STATUS_OK;
	case 5:
		return kvarint(cursor, body_end, &block->archive_flags) ?
			       KERNEL_STATUS_OK :
			       KERNEL_STATUS_INVALID_DATA;
	default:
		return KERNEL_STATUS_OK;
	}
}

static kernel_status rar5_block_plain(kcur *cursor, rar5_block *out)
{
	uint32_t recorded = 0;
	if (!kcur_le(cursor, &recorded)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t crc_start = cursor->at;
	uint64_t header_size = 0;
	if (!kvarint(cursor, cursor->s.len, &header_size) || header_size == 0 ||
	    header_size > RAR5_HEADER_LIMIT) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t body_start = cursor->at;
	if (!kcur_skip(cursor, header_size)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (kernel_crc32(cursor->s.ptr + crc_start, cursor->at - crc_start) !=
	    recorded) {
		return KERNEL_STATUS_INTEGRITY_FAILURE;
	}
	kcur body = kcur_at(cursor->s, body_start);
	kernel_status status = rar5_fields(&body, cursor->at, out);
	if (status == KERNEL_STATUS_OK) {
		status = rar5_body(&body, cursor->at, out);
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	return kcur_skip(cursor, out->data_size) ? KERNEL_STATUS_OK :
						   KERNEL_STATUS_INVALID_DATA;
}

static kernel_status rar5_hcrypt_activate(const rar_pass *pass,
					  const rar5_block *block,
					  rar5_hcrypt *hcrypt)
{
	if (block->name_length < 1 + 16 || pass->password == NULL) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	kcur cursor = kcur_at((kslice){ block->name, block->name_length }, 0);
	const size_t end = block->name_length;
	uint64_t version = 0;
	uint64_t flags = 0;
	if (!kvarint(&cursor, end, &version) ||
	    !kvarint(&cursor, end, &flags)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (version > 0 || cursor.at + 1 + 16 > end) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const uint8_t lg2count = block->name[cursor.at];
	cursor.at += 1;
	if (lg2count > 24) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const uint8_t *salt = block->name + cursor.at;
	cursor.at += 16;
	uint8_t hash_key[32];
	uint8_t pswcheck[32];
	kernel_status status = kernel_rar5_header_keys(
		pass->password, pass->password_length, salt, lg2count,
		hcrypt->key, hash_key, pswcheck);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_wipe(hash_key, sizeof(hash_key));
	if ((flags & 0x0001) != 0) {
		if (cursor.at + 8 > end) {
			status = KERNEL_STATUS_INVALID_DATA;
		} else {
			uint8_t folded[8] = { 0 };
			for (size_t index = 0; index < 32; index++) {
				folded[index % 8] ^= pswcheck[index];
			}
			if (memcmp(folded, block->name + cursor.at, 8) != 0) {
				status = KERNEL_STATUS_INTEGRITY_FAILURE;
			}
		}
	}
	kernel_wipe(pswcheck, sizeof(pswcheck));
	if (status == KERNEL_STATUS_OK) {
		hcrypt->active = true;
	}
	return status;
}

static kernel_status rar5_block_encrypted(rar_pass *pass, kcur *cursor,
					  const rar5_hcrypt *hcrypt,
					  rar5_block *out)
{
	const size_t start = cursor->at;
	kslice iv;
	kslice first_cipher;
	if (!kcut(cursor->s, start, 16, &iv) ||
	    !kcut(cursor->s, start + 16, 16, &first_cipher)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint8_t first[16];
	kernel_status status = kernel_aes_cbc_decrypt(
		hcrypt->key, 32, iv.ptr, first, first_cipher.ptr, 16);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const kslice seeded = { first, sizeof(first) };
	uint32_t recorded = 0;
	uint64_t block_size = 0;
	kcur probe = kcur_at(seeded, 0);
	if (!kcur_le(&probe, &recorded) ||
	    !kvarint(&probe, sizeof(first), &block_size) || block_size == 0 ||
	    block_size > RAR5_HEADER_LIMIT) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t size_bytes = probe.at - 4;
	const uint64_t header_size = 4 + size_bytes + block_size;
	if (header_size > RAR5_HEADER_LIMIT) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t enc_len = ((size_t)header_size + 15U) & ~(size_t)15U;
	if (!kfit(start, 16 + enc_len, cursor->s.len)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const kernel_status staged = rar_scratch(pass, enc_len);
	if (staged != KERNEL_STATUS_OK) {
		return staged;
	}
	status = kernel_aes_cbc_decrypt(hcrypt->key, 32, iv.ptr, pass->scratch,
					cursor->s.ptr + start + 16, enc_len);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (kernel_crc32(pass->scratch + 4, (size_t)header_size - 4) !=
	    recorded) {
		return KERNEL_STATUS_INTEGRITY_FAILURE;
	}
	const kslice body = { pass->scratch + 4 + size_bytes,
			      (size_t)header_size - 4 - size_bytes };
	kcur parsed = kcur_at(body, 0);
	status = rar5_fields(&parsed, body.len, out);
	if (status == KERNEL_STATUS_OK) {
		status = rar5_body(&parsed, body.len, out);
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	cursor->at = start + 16 + enc_len;
	return kcur_skip(cursor, out->data_size) ? KERNEL_STATUS_OK :
						   KERNEL_STATUS_INVALID_DATA;
}

static kernel_status rar5_reject_layout(const rar5_block *block,
					uint64_t layout_flags)
{
	if ((block->archive_flags & 0x0001) != 0 ||
	    (block->archive_flags & 0x0002) != 0 ||
	    (layout_flags & (0x0002 | 0x0008 | 0x0010 | 0x0020 | 0x0040)) !=
		    0) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	return KERNEL_STATUS_OK;
}

static void rar5_reset(void *state)
{
	rar_pass *pass = state;
	pass->scratch = NULL;
	pass->cursor = 8;
	pass->seen_main = false;
	pass->hcrypt = (rar5_hcrypt){ .active = false };
	klist_need(&pass->list, pass->scratch_want);
}

static kernel_status rar5_step(void *state, bool *out_done)
{
	rar_pass *pass = state;
	const kslice source = kslice_of_context(pass->list.context);
	if (pass->cursor >= source.len) {
		if (!pass->seen_main) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		*out_done = true;
		return KERNEL_STATUS_OK;
	}
	kcur cursor = kcur_at(source, pass->cursor);
	rar5_block block = { 0 };
	kernel_status status = pass->hcrypt.active ?
				       rar5_block_encrypted(pass, &cursor,
							    &pass->hcrypt,
							    &block) :
				       rar5_block_plain(&cursor, &block);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	pass->cursor = cursor.at;
	switch (block.header_type) {
	case 1:
		status = rar5_reject_layout(&block, block.header_flags);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		pass->seen_main = true;
		return KERNEL_STATUS_OK;
	case 4:
		return rar5_hcrypt_activate(pass, &block, &pass->hcrypt);
	case 5:
		if (!pass->seen_main) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		status = rar5_reject_layout(&block, 0);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		*out_done = true;
		return KERNEL_STATUS_OK;
	case 3:
		return pass->seen_main ? KERNEL_STATUS_OK :
					 KERNEL_STATUS_INVALID_DATA;
	case 2:
		if (!pass->seen_main) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (block.is_directory) {
			return KERNEL_STATUS_OK;
		}
		return rar_emit(pass, block.name, block.name_length,
				block.unpacked_size, block.data_size,
				block.has_crypt, pass->hcrypt.active);
	default:
		return KERNEL_STATUS_OK;
	}
}

typedef struct rar4_header {
	const uint8_t *source;
	size_t source_size;
	size_t offset;
	size_t fields_offset;
	uint8_t type;
	uint16_t flags;
	size_t head_size;
	uint64_t data_size;
} rar4_header;

static inline kslice rar4_slice(const rar4_header *header)
{
	return (kslice){ header->source, header->source_size };
}

static kernel_status rar4_decode(rar4_header *header)
{
	const kslice source = rar4_slice(header);
	kslice head;
	if (!kcut(source, header->offset, 7, &head)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const uint8_t type = head.ptr[2];
	const uint16_t flags = kload16le(head.ptr + 3);
	const uint16_t head_size = kload16le(head.ptr + 5);
	if (head_size < 7 || !kfit(header->offset, head_size, source.len)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (type != 0x72) {
		uint16_t stored = 0;
		if (!kle(source, header->offset, &stored) ||
		    (uint16_t)kernel_crc32(source.ptr + header->offset + 2,
					   head_size - 2) != stored) {
			return KERNEL_STATUS_INTEGRITY_FAILURE;
		}
	}
	const size_t head_end = header->offset + head_size;
	size_t fields_offset = 0;
	uint64_t data_size = 0;
	if (type == 0x74) {
		uint32_t packed = 0;
		if (!kle(source, header->offset + 7, &packed) ||
		    !kfit(header->offset + 7, 4, head_end)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		data_size = packed;
		fields_offset = header->offset + 11;
	} else {
		if ((flags & 0x8000) != 0) {
			uint32_t added = 0;
			if (!kle(source, header->offset + 7, &added)) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			data_size = added;
			fields_offset = header->offset + 11;
		} else {
			fields_offset = header->offset + 7;
		}
	}
	if (type == 0x74 && (flags & 0x0100) != 0) {
		uint32_t packed_high = 0;
		if (!kle(source, fields_offset + 21, &packed_high) ||
		    !kfit(fields_offset + 21, 4, head_end)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		data_size |= (uint64_t)packed_high << 32;
	}
	header->fields_offset = fields_offset;
	header->type = type;
	header->flags = flags;
	header->head_size = head_size;
	header->data_size = data_size;
	return KERNEL_STATUS_OK;
}

static kernel_status rar4_header_at(struct kernel_context *context,
				    size_t offset, rar4_header *out)
{
	*out = (rar4_header){
		.source = context->data,
		.source_size = context->size,
		.offset = offset,
	};
	return rar4_decode(out);
}

static kernel_status rar4_block_keys(rar_pass *pass, const uint8_t *salt,
				     uint8_t key[16], uint8_t iv[16])
{
	uint8_t utf16[2 * 127];
	size_t utf16_length = 0;
	kernel_status status = kernel_password_to_utf16le(pass->password,
							  pass->password_length,
							  utf16, sizeof(utf16),
							  127, &utf16_length);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_rar4_header_keys(utf16, utf16_length, salt, key, iv);
	kernel_wipe(utf16, sizeof(utf16));
	return KERNEL_STATUS_OK;
}

static kernel_status rar4_header_encrypted(rar_pass *pass, size_t offset,
					   rar4_header *out)
{
	const kslice source = kslice_of_context(pass->list.context);
	kslice salt;
	kslice peek;
	if (!kcut(source, offset, 8, &salt) ||
	    !kcut(source, offset + 8, 16, &peek)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint8_t key[16];
	uint8_t iv[16];
	kernel_status status = rar4_block_keys(pass, salt.ptr, key, iv);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = rar_scratch(pass, 16);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = kernel_aes_cbc_decrypt(key, 16, iv, pass->scratch, peek.ptr,
					16);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const kslice head = { pass->scratch, 16 };
	uint16_t head_size = 0;
	if (!kle(head, 5, &head_size) || head_size < 7) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t enc_len = ((size_t)head_size + 15U) & ~(size_t)15U;
	if (!kfit(offset + 8, enc_len, source.len)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	status = rar_scratch(pass, enc_len);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (enc_len > 16) {
		kslice rest;
		if (!kcut(source, offset + 8 + 16, enc_len - 16, &rest)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		status = kernel_aes_cbc_decrypt(key, 16, peek.ptr,
						pass->scratch + 16, rest.ptr,
						enc_len - 16);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	*out = (rar4_header){
		.source = pass->scratch,
		.source_size = enc_len,
	};
	return rar4_decode(out);
}

static kernel_status rar4_file(rar_pass *pass, const rar4_header *header,
			       bool staged)
{
	if ((header->flags & (0x0001 | 0x0002)) != 0) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const kslice source = rar4_slice(header);
	const size_t end = header->offset + header->head_size;
	if (!kfit(header->fields_offset, 21, end)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const uint8_t *fields = source.ptr + header->fields_offset;
	const uint32_t unpacked_low = kload32le(fields);
	const uint8_t unpack_version = fields[13];
	const uint8_t method = fields[14];
	const uint16_t name_size = kload16le(fields + 15);
	size_t position = header->fields_offset + 21;
	uint64_t unpacked_size = unpacked_low;
	if ((header->flags & 0x0100) != 0) {
		uint32_t unpacked_high = 0;
		if (!kle(source, position + 4, &unpacked_high) ||
		    !kfit(position, 8, end)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		unpacked_size |= (uint64_t)unpacked_high << 32;
		position += 8;
	}
	kslice name;
	if (!kcut(source, position, name_size, &name) ||
	    !kfit(position, name_size, end)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if ((header->flags & 0x00E0) == 0x00E0) {
		return KERNEL_STATUS_OK;
	}
	if (method < 0x30 || method > 0x35) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (unpack_version != 20 && unpack_version != 26 &&
	    unpack_version != 29 && unpack_version != 36) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	return rar_emit(pass, name.ptr, name.len, unpacked_size,
			header->data_size, (header->flags & 0x0004) != 0,
			staged);
}

static void rar4_reset(void *state)
{
	rar_pass *pass = state;
	pass->scratch = NULL;
	pass->cursor = 0;
	pass->seen_main = false;
	pass->header_encrypted = false;
	klist_need(&pass->list, pass->scratch_want);
}

static kernel_status rar4_step(void *state, bool *out_done)
{
	rar_pass *pass = state;
	const kslice source = kslice_of_context(pass->list.context);
	if (pass->cursor >= source.len) {
		if (!pass->seen_main) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		*out_done = true;
		return KERNEL_STATUS_OK;
	}
	if (source.len - pass->cursor < 7) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const bool encrypted_block = pass->header_encrypted;
	rar4_header header = { 0 };
	kernel_status status =
		encrypted_block ?
			rar4_header_encrypted(pass, pass->cursor, &header) :
			rar4_header_at(pass->list.context, pass->cursor,
				       &header);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	switch (header.type) {
	case 0x72:
		break;
	case 0x73:
		if ((header.flags & 0x0001) != 0) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		if ((header.flags & 0x0080) != 0) {
			if (pass->password == NULL) {
				return KERNEL_STATUS_UNSUPPORTED;
			}
			pass->header_encrypted = true;
		}
		pass->seen_main = true;
		break;
	case 0x74:
		if (!pass->seen_main) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		status = rar4_file(pass, &header, encrypted_block);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		break;
	case 0x7B:
		if (!pass->seen_main) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		*out_done = true;
		return KERNEL_STATUS_OK;
	default:
		break;
	}
	size_t next = 0;
	if (encrypted_block) {
		const size_t enc_len = (header.head_size + 15U) & ~(size_t)15U;
		if (!kadd(pass->cursor, 8 + enc_len, source.len, &next)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
	} else if (!kadd(pass->cursor, header.head_size, source.len, &next)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	size_t data_size = 0;
	if (!ksize_from(header.data_size, &data_size) ||
	    !kfit(next, data_size, source.len)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	pass->cursor = next + data_size;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_rar_open_with_password(struct kernel_context *context,
					    const uint8_t *password,
					    size_t password_length)
{
	const kslice source = kslice_of_context(context);
	const bool rar5 =
		khas(source, 0, kernel_magic_rar5, sizeof(kernel_magic_rar5));
	const bool rar4 =
		khas(source, 0, kernel_magic_rar4, sizeof(kernel_magic_rar4));
	if (!rar5 && !rar4) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	size_t scratch_size = 0;
	if (password != NULL) {
		size_t bound = 0;
		if (!kadd(context->size, 16, SIZE_MAX, &bound)) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
		const size_t family = rar5 ? RAR5_HEADER_SCRATCH :
					     RAR4_HEADER_SCRATCH;
		scratch_size = family < bound ? family : bound;
	}
	rar_pass pass = {
		.list = { .context = context },
		.password = password,
		.password_length = password_length,
		.scratch_want = scratch_size,
	};
	const kwalk walk = { .list = &pass.list,
			     .state = &pass,
			     .reset = rar5 ? rar5_reset : rar4_reset,
			     .step = rar5 ? rar5_step : rar4_step };
	return kernel_listing(context, walk);
}

kernel_status kernel_rar_open(struct kernel_context *context)
{
	return kernel_rar_open_with_password(context, NULL, 0);
}
