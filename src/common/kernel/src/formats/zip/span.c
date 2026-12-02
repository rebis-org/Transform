#include <string.h>

#include "common.h"
#include "volumes.h"

typedef struct zip_span_layout {
	kernel_volume_base_fn base_of;
	void *user;
	size_t drop;
	size_t eocd;
	size_t locator;
	size_t record;
	size_t directory;
	size_t directory_end;
	uint64_t count;
	bool wide;
} zip_span_layout;

static bool zip_span_offset(const zip_span_layout *layout, uint64_t disk,
			    uint64_t relative, size_t *out)
{
	size_t relative_at = 0;
	if (disk > UINT16_MAX || !ksize_from(relative, &relative_at)) {
		return false;
	}
	size_t base = 0;
	if (!layout->base_of(layout->user, (uint16_t)disk, &base) ||
	    !kadd(base, relative_at, SIZE_MAX, &base) || base < layout->drop) {
		return false;
	}
	*out = base - layout->drop;
	return true;
}

static kernel_status zip_span_locate(kslice source,
				     kernel_volume_base_fn base_of, void *user,
				     size_t drop, zip_span_layout *out)
{
	zip_directory found = { 0 };
	kernel_status status = zip_locate_eocd(source, &found);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	*out = (zip_span_layout){
		.base_of = base_of,
		.user = user,
		.drop = drop,
		.eocd = found.record_offset,
	};
	uint16_t directory_disk = 0;
	uint16_t entries_here = 0;
	uint16_t entries_total = 0;
	uint32_t directory_size = 0;
	uint32_t directory_offset = 0;
	if (!kle(source, out->eocd + 6, &directory_disk) ||
	    !kle(source, out->eocd + 8, &entries_here) ||
	    !kle(source, out->eocd + 10, &entries_total) ||
	    !kle(source, out->eocd + 12, &directory_size) ||
	    !kle(source, out->eocd + 16, &directory_offset)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint64_t wide_count = entries_total;
	uint64_t wide_size = directory_size;
	uint64_t wide_offset = directory_offset;
	uint64_t wide_disk = directory_disk;
	out->wide = (bool)(entries_total == UINT16_MAX ||
			   entries_here == UINT16_MAX ||
			   directory_size == UINT32_MAX ||
			   directory_offset == UINT32_MAX);
	if (out->wide) {
		uint32_t record_disk = 0;
		uint64_t record_offset = 0;
		if (out->eocd < ZIP_ZIP64_LOCATOR_SIZE ||
		    !khas(source, out->eocd - ZIP_ZIP64_LOCATOR_SIZE,
			  zip_locator_magic, sizeof(zip_locator_magic))) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		out->locator = out->eocd - ZIP_ZIP64_LOCATOR_SIZE;
		if (!kle(source, out->locator + 4, &record_disk) ||
		    !kle(source, out->locator + 8, &record_offset) ||
		    !zip_span_offset(out, record_disk, record_offset,
				     &out->record) ||
		    !kfit(out->record, ZIP_ZIP64_RECORD_SIZE, source.len) ||
		    !khas(source, out->record, zip_record_magic,
			  sizeof(zip_record_magic))) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		uint32_t record_directory_disk = 0;
		if (!kle(source, out->record + 20, &record_directory_disk) ||
		    !kle(source, out->record + 32, &wide_count) ||
		    !kle(source, out->record + 40, &wide_size) ||
		    !kle(source, out->record + 48, &wide_offset)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		wide_disk = record_directory_disk;
	}
	if (!zip_span_offset(out, wide_disk, wide_offset, &out->directory) ||
	    out->directory > source.len ||
	    wide_size > (uint64_t)(source.len - out->directory)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	out->directory_end = out->directory + (size_t)wide_size;
	out->count = wide_count;
	return KERNEL_STATUS_OK;
}

static kernel_status zip_span_rewrite(uint8_t *image, size_t size,
				      zip_span_layout *layout, size_t *size_io)
{
	const kslice source = { image, size };
	kernel_status status = KERNEL_STATUS_OK;
	size_t cursor = layout->directory;
	for (uint64_t index = 0; index < layout->count; index++) {
		uint16_t name_length = 0;
		uint16_t extra_length = 0;
		uint16_t comment_length = 0;
		uint16_t entry_disk = 0;
		uint32_t compressed = 0;
		uint32_t uncompressed = 0;
		uint32_t local = 0;
		if (!kfit(cursor, ZIP_CENTRAL_HEADER, layout->directory_end) ||
		    !khas(source, cursor, zip_central_magic,
			  sizeof(zip_central_magic)) ||
		    !kle(source, cursor + 20, &compressed) ||
		    !kle(source, cursor + 24, &uncompressed) ||
		    !kle(source, cursor + 28, &name_length) ||
		    !kle(source, cursor + 30, &extra_length) ||
		    !kle(source, cursor + 32, &comment_length) ||
		    !kle(source, cursor + 34, &entry_disk) ||
		    !kle(source, cursor + 42, &local)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		size_t extra_start = 0;
		size_t extra_end = 0;
		if (!kadd(cursor + ZIP_CENTRAL_HEADER, name_length,
			  layout->directory_end, &extra_start) ||
		    !kadd(extra_start, extra_length, layout->directory_end,
			  &extra_end)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		uint64_t resolved_disk = entry_disk;
		uint64_t resolved_local = local;
		size_t local_field = 0;
		size_t disk_field = 0;
		if (entry_disk == UINT16_MAX || local == UINT32_MAX) {
			kslice field;
			bool found = false;
			ktry(zip_extra_find(source, extra_start, extra_end,
					    ZIP_EXTRA_ZIP64, &field, &found));
			if (!found) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			struct zip64_fields wide = {
				.local = local,
				.disk = entry_disk,
			};
			const size_t payload = (size_t)(field.ptr - image);
			ktry(zip64_read(field, uncompressed == UINT32_MAX,
					compressed == UINT32_MAX,
					local == UINT32_MAX,
					entry_disk == UINT16_MAX, &wide));
			resolved_local = wide.local;
			resolved_disk = wide.disk;
			if (wide.local_at != SIZE_MAX) {
				local_field = payload + wide.local_at;
			}
			if (wide.disk_at != SIZE_MAX) {
				disk_field = payload + wide.disk_at;
			}
		}
		size_t absolute = 0;
		if (!zip_span_offset(layout, resolved_disk, resolved_local,
				     &absolute)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		kstore16le(image + cursor + 34, 0);
		if (local_field != 0) {
			kstore64le(image + local_field, absolute);
		} else if (absolute > UINT32_MAX) {
			return KERNEL_STATUS_UNSUPPORTED;
		} else {
			kstore32le(image + cursor + 42, (uint32_t)absolute);
		}
		if (disk_field != 0) {
			kstore32le(image + disk_field, 0);
		}
		size_t next = 0;
		if (!kadd(extra_end, comment_length, layout->directory_end,
			  &next)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		cursor = next;
	}
	const uint64_t directory = (uint64_t)layout->directory;
	const uint64_t entries = layout->count;
	const uint64_t directory_size =
		(uint64_t)(layout->directory_end - layout->directory);
	if (!layout->wide && (directory > UINT32_MAX || entries > UINT16_MAX ||
			      directory_size > UINT32_MAX)) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	kstore16le(image + layout->eocd + 4, 0);
	kstore16le(image + layout->eocd + 6, 0);

	if (layout->wide && directory <= UINT32_MAX &&
	    directory_size <= UINT32_MAX && entries <= UINT16_MAX &&
	    layout->record == layout->locator - ZIP_ZIP64_RECORD_SIZE) {
		uint32_t recorded_size = 0;
		if (kle(source, layout->record + 4, &recorded_size) &&
		    recorded_size == ZIP_ZIP64_RECORD_SIZE - (uint32_t)12) {
			const size_t pair =
				ZIP_ZIP64_LOCATOR_SIZE + ZIP_ZIP64_RECORD_SIZE;
			const size_t eocd = layout->eocd - pair;
			const size_t tail = source.len - layout->eocd;
			memmove(image + eocd, image + layout->eocd, tail);
			kstore16le(image + eocd + 8, (uint16_t)entries);
			kstore16le(image + eocd + 10, (uint16_t)entries);
			kstore32le(image + eocd + 12, (uint32_t)directory_size);
			kstore32le(image + eocd + 16, (uint32_t)directory);
			*size_io = source.len - pair;
			return KERNEL_STATUS_OK;
		}
	}
	kstore16le(image + layout->eocd + 8,
		   entries > UINT16_MAX ? UINT16_MAX : (uint16_t)entries);
	kstore32le(image + layout->eocd + 12, directory_size > UINT32_MAX ?
						      UINT32_MAX :
						      (uint32_t)directory_size);
	if (layout->wide) {
		kstore16le(image + layout->eocd + 10, UINT16_MAX);
		kstore32le(image + layout->eocd + 16, UINT32_MAX);
		kstore32le(image + layout->record + 16, 0);
		kstore32le(image + layout->record + 20, 0);
		kstore64le(image + layout->record + 24, entries);
		kstore64le(image + layout->record + 32, entries);
		kstore64le(image + layout->record + 48, directory);
		kstore32le(image + layout->locator + 4, 0);
		kstore64le(image + layout->locator + 8, layout->record);
		kstore32le(image + layout->locator + 16, 1);
	} else {
		kstore32le(image + layout->eocd + 16, (uint32_t)directory);
	}
	return KERNEL_STATUS_OK;
fail:
	return status;
}

kernel_status kernel_zip_span_join(uint8_t *image, size_t size,
				   kernel_volume_base_fn base_of, void *user,
				   size_t drop, size_t *size_io)
{
	const kslice source = { image, size };
	zip_span_layout layout = { 0 };
	kernel_status status =
		zip_span_locate(source, base_of, user, drop, &layout);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	*size_io = size;
	return zip_span_rewrite(image, size, &layout, size_io);
}
