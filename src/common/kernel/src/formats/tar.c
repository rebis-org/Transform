#include "bytes.h"
#include "container.h"
#include "text.h"
#define TAR_BLOCK	    512U
#define TAR_MAGIC_OFFSET    257U
#define TAR_CHECKSUM_OFFSET 148U
#define TAR_CHECKSUM_WIDTH  8U

typedef struct tar_override {
	const uint8_t *bytes;
	size_t length;
	bool pax;
	bool present;
} tar_override;

typedef struct tar_pending {
	tar_override name;
	tar_override link;
} tar_pending;

typedef struct tar_pass {
	klisting list;
	tar_pending pending;
	size_t cursor;
} tar_pass;

static bool tar_zero_block(const uint8_t *block, size_t length)
{
	size_t index = 0;
	for (; index + 8 <= length; index += 8) {
		if (kload64le(block + index) != 0) {
			return false;
		}
	}
	for (; index < length; index++) {
		if (block[index] != 0) {
			return false;
		}
	}
	return true;
}

static uint64_t tar_byte_sum(const uint8_t *bytes, size_t length)
{
	uint64_t sum = 0;
	size_t index = 0;
	for (; index + 8 <= length; index += 8) {
		uint64_t word = kload64le(bytes + index);
		word = (word & UINT64_C(0x00FF00FF00FF00FF)) +
		       ((word >> 8) & UINT64_C(0x00FF00FF00FF00FF));
		word = (word & UINT64_C(0x0000FFFF0000FFFF)) +
		       ((word >> 16) & UINT64_C(0x0000FFFF0000FFFF));
		word = (word & UINT64_C(0x00000000FFFFFFFF)) +
		       ((word >> 32) & UINT64_C(0x00000000FFFFFFFF));
		sum += word;
	}
	for (; index < length; index++) {
		sum += bytes[index];
	}
	return sum;
}

static bool tar_number(kslice header, size_t at, size_t width, uint64_t *out)
{
	kslice field;
	if (!kcut(header, at, width, &field)) {
		return false;
	}
	if ((field.ptr[0] & 0x80) == 0) {
		return knumeric(field, 8, out);
	}
	uint64_t value = field.ptr[0] & 0x7F;
	for (size_t index = 1; index < width; index++) {
		if (value >> 56 != 0) {
			return false;
		}
		value = (value << 8) | field.ptr[index];
	}
	*out = value;
	return true;
}

static uint64_t tar_optional(kslice header, size_t at, size_t width)
{
	uint64_t value = 0;
	(void)tar_number(header, at, width, &value);
	return value;
}

static bool tar_checksum_ok(kslice header, uint64_t stored)
{
	const uint64_t sum =
		tar_byte_sum(header.ptr, TAR_CHECKSUM_OFFSET) +
		tar_byte_sum(
			header.ptr + TAR_CHECKSUM_OFFSET + TAR_CHECKSUM_WIDTH,
			TAR_BLOCK - TAR_CHECKSUM_OFFSET - TAR_CHECKSUM_WIDTH);
	const uint64_t spaces = TAR_CHECKSUM_WIDTH * (uint8_t)' ';
	return sum + spaces == stored;
}

static kslice tar_text(kslice header, size_t at, size_t capacity)
{
	kslice field;
	if (!kcut(header, at, capacity, &field)) {
		return (kslice){ header.ptr, 0 };
	}
	const uint8_t *const end = memchr(field.ptr, 0, capacity);
	const size_t length = end == nullptr ? capacity :
					       (size_t)(end - field.ptr);
	return (kslice){ field.ptr, length };
}

static kernel_entry_kind tar_kind(uint8_t typeflag)
{
	switch (typeflag) {
	case '1':
		return KERNEL_ENTRY_HARDLINK;
	case '2':
		return KERNEL_ENTRY_SYMLINK;
	case '5':
		return KERNEL_ENTRY_DIRECTORY;
	default:
		return KERNEL_ENTRY_FILE;
	}
}

static kernel_status tar_pax_pairs(kslice records, tar_pending *pending)
{
	size_t at = 0;
	while (at < records.len) {
		const uint8_t *base = records.ptr + at;
		const uint8_t *space = memchr(base, ' ', records.len - at);
		if (space == nullptr) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t digits = (size_t)(space - base);
		uint64_t record_length = 0;
		if (digits == 0 || digits > 20 ||
		    !knumeric(kslice_of(base, digits), 10, &record_length) ||
		    record_length == 0 || record_length > records.len - at) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t start = at + digits + 1;
		size_t end = at + (size_t)record_length;
		if (records.ptr[end - 1] == '\n' || records.ptr[end - 1] == 0) {
			end--;
		}
		if (start >= end) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const uint8_t *entry = records.ptr + start;
		const uint8_t *equals = memchr(entry, '=', end - start);
		if (equals == nullptr) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t key_length = (size_t)(equals - entry);
		const uint8_t *value = equals + 1;
		const size_t value_length = end - (size_t)(value - records.ptr);
		if (key_length == 4 && memcmp(entry, "path", 4) == 0 &&
		    !pending->name.pax) {
			pending->name = (tar_override){ value, value_length,
							true, true };
		} else if (key_length == 8 &&
			   memcmp(entry, "linkpath", 8) == 0 &&
			   !pending->link.pax) {
			pending->link = (tar_override){ value, value_length,
							true, true };
		}
		at += (size_t)record_length;
	}
	return KERNEL_STATUS_OK;
}

static kernel_status tar_publish(klisting *list, kslice header,
				 uint8_t typeflag, const tar_pending *pending,
				 uint64_t size, size_t data_start)
{
	struct kentry entry = {
		.e = {
			.uncompressed_size = size,
			.compressed_size = size,
			.modification_time = tar_optional(header, 136, 12),
			.mode = (uint16_t)tar_optional(header, 100, 8),
			.kind = tar_kind(typeflag),
			.size_known = true,
		},
		.payload = data_start,
	};
	if (pending->name.present) {
		entry.e.name =
			(kslice){ pending->name.bytes, pending->name.length };
	} else {
		entry.parent = tar_text(header, 345, 155);
		entry.e.name = tar_text(header, 0, 100);
	}
	if (typeflag == '1' || typeflag == '2') {
		entry.e.link = pending->link.present ?
				       (kslice){ pending->link.bytes,
						 pending->link.length } :
				       tar_text(header, 157, 100);
	}
	return klist_emit(list, &entry, nullptr);
}

static bool tar_override_kind(uint8_t typeflag)
{
	return (typeflag == 'L' || typeflag == 'K' || typeflag == 'x' ||
		typeflag == 'g') != 0;
}

static kernel_status tar_override_read(tar_pass *pass, uint8_t typeflag,
				       kslice payload)
{
	tar_override *slot = typeflag == 'L' ? &pass->pending.name :
					       &pass->pending.link;
	if (slot->pax) {
		return KERNEL_STATUS_OK;
	}
	size_t length = payload.len;
	if (length > 0 && payload.ptr[length - 1] == 0) {
		length--;
	}
	const uint8_t *copy = nullptr;
	kernel_status status = kstage(&pass->list, &payload, 1, length, &copy);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	*slot = (tar_override){ copy, length, false, true };
	return KERNEL_STATUS_OK;
}

static void tar_reset(void *state)
{
	tar_pass *pass = state;
	pass->cursor = 0;
	pass->pending = (tar_pending){ 0 };
}

static kernel_status tar_step(void *state, bool *out_done)
{
	tar_pass *pass = state;
	klisting *list = &pass->list;
	const kslice source = kslice_of_context(list->context);
	while (kfit(pass->cursor, TAR_BLOCK, source.len)) {
		const kslice header = { source.ptr + pass->cursor, TAR_BLOCK };
		if (tar_zero_block(header.ptr, TAR_BLOCK)) {
			break;
		}
		uint64_t size = 0;
		if (!tar_number(header, 124, 12, &size) ||
		    size > (uint64_t)(source.len - pass->cursor - TAR_BLOCK)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t data_start = pass->cursor + TAR_BLOCK;
		const uint64_t padded =
			((size + (TAR_BLOCK - 1)) / TAR_BLOCK) * TAR_BLOCK;
		if (padded > (uint64_t)(source.len - data_start)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const uint8_t typeflag = header.ptr[156];
		uint64_t stored = 0;
		if (!tar_override_kind(typeflag) &&
		    tar_number(header, TAR_CHECKSUM_OFFSET, TAR_CHECKSUM_WIDTH,
			       &stored) &&
		    !tar_checksum_ok(header, stored)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const kslice payload = { source.ptr + data_start,
					 (size_t)size };
		pass->cursor = data_start + (size_t)padded;
		if (typeflag == 'L' || typeflag == 'K') {
			const kernel_status status =
				tar_override_read(pass, typeflag, payload);
			if (status != KERNEL_STATUS_OK) {
				return status;
			}
			continue;
		}
		if (typeflag == 'x') {
			const kernel_status status =
				tar_pax_pairs(payload, &pass->pending);
			if (status != KERNEL_STATUS_OK) {
				return status;
			}
			continue;
		}
		if (typeflag == 'g') {
			continue;
		}
		const kernel_status status = tar_publish(list, header, typeflag,
							 &pass->pending, size,
							 data_start);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		pass->pending = (tar_pending){ 0 };
		return KERNEL_STATUS_OK;
	}
	*out_done = true;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_tar_open(struct kernel_context *context,
			      kernel_slice password)
{
	(void)password;
	tar_pass pass = { .list = { .context = context } };
	return kernel_walk(context, &pass.list, &pass, tar_reset, tar_step);
}
