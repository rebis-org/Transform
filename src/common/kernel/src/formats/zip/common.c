#include "common.h"
static const uint8_t zip_eocd_magic[4] = { 0x50, 0x4B, 0x05, 0x06 };
const uint8_t zip_central_magic[4] = { 0x50, 0x4B, 0x01, 0x02 };
const uint8_t zip_locator_magic[4] = { 0x50, 0x4B, 0x06, 0x07 };
const uint8_t zip_record_magic[4] = { 0x50, 0x4B, 0x06, 0x06 };

static bool zip_eocd_at(kslice source, size_t at, zip_directory *out)
{
	if (!khas(source, at, zip_eocd_magic, sizeof(zip_eocd_magic))) {
		return false;
	}
	uint16_t total = 0;
	uint32_t size = 0;
	uint32_t offset = 0;
	if (!kle(source, at + 10, &total) || !kle(source, at + 12, &size) ||
	    !kle(source, at + 16, &offset)) {
		return false;
	}
	*out = (zip_directory){
		.record_offset = at,
		.total_entry_count = total,
		.directory_size = size,
		.directory_offset = offset,
	};
	return true;
}

kernel_status zip_locate_eocd(kslice source, zip_directory *out)
{
	const size_t window = source.len < ZIP_EOCD_SIZE + 65536 ?
				      source.len :
				      ZIP_EOCD_SIZE + 65536;
	if (window < ZIP_EOCD_SIZE) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t floor = source.len - window;
	size_t scan = source.len - ZIP_EOCD_SIZE;
	while (scan >= floor + 7) {
		uint64_t block = 0;
		memcpy(&block, source.ptr + scan - 7, sizeof(block));
		uint64_t masked = block ^ UINT64_C(0x5050505050505050);
		masked = (masked - UINT64_C(0x0101010101010101)) & ~masked &
			 UINT64_C(0x8080808080808080);
		if (masked != 0) {
			uint8_t flags[8];
			memcpy(flags, &masked, sizeof(flags));
			for (int index = 7; index >= 0; index--) {
				if ((flags[index] & 0x80) == 0) {
					continue;
				}
				const size_t probe = scan - 7 + (size_t)index;
				if (zip_eocd_at(source, probe, out)) {
					return KERNEL_STATUS_OK;
				}
			}
		}
		scan = scan - floor < 8 ? floor : scan - 8;
	}
	for (;;) {
		if (zip_eocd_at(source, scan, out)) {
			return KERNEL_STATUS_OK;
		}
		if (scan == floor) {
			break;
		}
		scan--;
	}
	return KERNEL_STATUS_INVALID_DATA;
}

kernel_status zip_extra_find(kslice source, size_t start, size_t end,
			     uint16_t field, kslice *out, bool *found)
{
	size_t cursor = start;
	*found = false;
	while (kfit(cursor, 4, end)) {
		uint16_t id = 0;
		uint16_t length = 0;
		if (!kle(source, cursor, &id) ||
		    !kle(source, cursor + 2, &length) ||
		    length > end - (cursor + 4)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (id == field) {
			*out = (kslice){ source.ptr + cursor + 4, length };
			*found = true;
			return KERNEL_STATUS_OK;
		}
		cursor += 4 + (size_t)length;
	}
	return KERNEL_STATUS_OK;
}

kernel_status zip64_read(kslice extra, bool wide_uncompressed,
			 bool wide_compressed, bool wide_local, bool wide_disk,
			 struct zip64_fields *out)
{
	const kslice field = extra;
	size_t at = 0;
	out->local_at = SIZE_MAX;
	out->disk_at = SIZE_MAX;
	if (wide_uncompressed) {
		if (!kle(field, at, &out->uncompressed)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		at += 8;
	}
	if (wide_compressed) {
		if (!kle(field, at, &out->compressed)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		at += 8;
	}
	if (wide_local) {
		if (field.len - at < 8 || !kle(field, at, &out->local)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		out->local_at = at;
		at += 8;
	}
	if (wide_disk) {
		uint32_t value = 0;
		if (field.len - at < 4 || !kle(field, at, &value)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		out->disk = value;
		out->disk_at = at;
	}
	return KERNEL_STATUS_OK;
}
