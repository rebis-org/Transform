#include <string.h>

#include "civil.h"
#include "container.h"

#define ZIP_EOCD_SIZE	       ((size_t)22)
#define ZIP_LOCAL_HEADER       ((size_t)30)
#define ZIP_CENTRAL_HEADER     ((size_t)46)
#define ZIP_ZIP64_LOCATOR_SIZE ((size_t)20)
#define ZIP_ZIP64_RECORD_SIZE  ((size_t)56)
#define ZIP_EXTRA_ZIP64	       0x0001U
#define ZIP_EXTRA_AES	       0x9901U
#define ZIP_AES_METHOD	       99U
#define ZIP_AES_DATA_LENGTH    ((size_t)7)
#define ZIP_FLAG_MASKED	       0x2000U
#define ZIP_FLAG_UTF8	       0x0800U
#define ZIP_LINK_LIMIT	       ((uint64_t)4096)

static const uint8_t zip_eocd_magic[4] = { 0x50, 0x4B, 0x05, 0x06 };
static const uint8_t zip_central_magic[4] = { 0x50, 0x4B, 0x01, 0x02 };
static const uint8_t zip_locator_magic[4] = { 0x50, 0x4B, 0x06, 0x07 };
static const uint8_t zip_record_magic[4] = { 0x50, 0x4B, 0x06, 0x06 };

typedef struct zip_directory {
	size_t record_offset;
	uint64_t total_entry_count;
	uint64_t directory_size;
	uint64_t directory_offset;
} zip_directory;

struct zip64_fields {
	uint64_t uncompressed;
	uint64_t compressed;
	uint64_t local;
	uint64_t disk;
	size_t local_at;
	size_t disk_at;
};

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

static kernel_status zip_locate_eocd(kslice source, zip_directory *out)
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

static kernel_status zip_extra_find(kslice source, size_t start, size_t end,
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

static kernel_status zip64_read(kslice extra, bool wide_uncompressed,
				bool wide_compressed, bool wide_local,
				bool wide_disk, struct zip64_fields *out)
{
	size_t at = 0;
	out->local_at = SIZE_MAX;
	out->disk_at = SIZE_MAX;
	if (wide_uncompressed) {
		if (!kle(extra, at, &out->uncompressed)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		at += 8;
	}
	if (wide_compressed) {
		if (!kle(extra, at, &out->compressed)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		at += 8;
	}
	if (wide_local) {
		if (extra.len - at < 8 || !kle(extra, at, &out->local)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		out->local_at = at;
		at += 8;
	}
	if (wide_disk) {
		uint32_t value = 0;
		if (extra.len - at < 4 || !kle(extra, at, &value)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		out->disk = value;
		out->disk_at = at;
	}
	return KERNEL_STATUS_OK;
}

static bool zip_locate_zip64(kslice source, const zip_directory *eocd,
			     zip_directory *out)
{
	if (eocd->record_offset < ZIP_ZIP64_LOCATOR_SIZE) {
		return false;
	}
	const size_t locator = eocd->record_offset - ZIP_ZIP64_LOCATOR_SIZE;
	uint64_t record_offset = 0;
	uint64_t total = 0;
	uint64_t size = 0;
	uint64_t offset = 0;
	size_t record_at = 0;
	if (!khas(source, locator, zip_locator_magic,
		  sizeof(zip_locator_magic)) ||
	    !kle(source, locator + 8, &record_offset) ||
	    !ksize_from(record_offset, &record_at) ||
	    !khas(source, record_at, zip_record_magic,
		  sizeof(zip_record_magic)) ||
	    !kle(source, record_at + 32, &total) ||
	    !kle(source, record_at + 40, &size) ||
	    !kle(source, record_at + 48, &offset)) {
		return false;
	}
	*out = (zip_directory){
		.record_offset = record_at,
		.total_entry_count = total,
		.directory_size = size,
		.directory_offset = offset,
	};
	return true;
}

static uint64_t zip_time(uint16_t time, uint16_t date)
{
	if (time == 0 && date == 0) {
		return 0;
	}
	int64_t seconds = 0;
	if (!kcivil_seconds(1980 + (date >> 9), (date >> 5) & 0x0F, date & 0x1F,
			    (time >> 11) & 0x1F, (time >> 5) & 0x3F,
			    (time & 0x1F) * 2, &seconds)) {
		return 0;
	}
	return (uint64_t)seconds;
}

struct zip_stamp {
	uint32_t key;
	uint64_t seconds;
	bool valid;
};

static uint64_t zip_time_cached(struct zip_stamp *cache, uint16_t time,
				uint16_t date)
{
	const uint32_t key = ((uint32_t)time << 16) | date;
	if (cache->valid && cache->key == key) {
		return cache->seconds;
	}
	cache->key = key;
	cache->seconds = zip_time(time, date);
	cache->valid = true;
	return cache->seconds;
}

static bool zip_method_supported(uint16_t method)
{
	switch (method) {
	case 0:
	case 8:
	case 9:
	case 12:
	case 14:
	case 93:
	case 95:
	case 98:
		return true;
	default:
		return false;
	}
}

static kernel_status zip64_central(kslice source, size_t begin, size_t end,
				   uint32_t uncompressed32,
				   uint32_t compressed32, uint32_t local32,
				   struct zip64_fields *out)
{
	*out = (struct zip64_fields){
		.uncompressed = uncompressed32,
		.compressed = compressed32,
		.local = local32,
		.local_at = SIZE_MAX,
		.disk_at = SIZE_MAX,
	};
	kslice field;
	bool found = false;
	kernel_status status = zip_extra_find(source, begin, end,
					      ZIP_EXTRA_ZIP64, &field, &found);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (!found) {
		const bool sentinel = (uncompressed32 == UINT32_MAX ||
				       compressed32 == UINT32_MAX ||
				       local32 == UINT32_MAX) != 0;
		return sentinel ? KERNEL_STATUS_INVALID_DATA : KERNEL_STATUS_OK;
	}
	return zip64_read(field, uncompressed32 == UINT32_MAX,
			  compressed32 == UINT32_MAX, local32 == UINT32_MAX,
			  false, out);
}

static bool zip_payload_start(kslice source, size_t local, size_t *out)
{
	uint16_t name_length = 0;
	uint16_t extra_length = 0;
	size_t end = 0;
	if (!kfit(local, ZIP_LOCAL_HEADER, source.len) ||
	    !khas(source, local, kernel_magic_zip, sizeof(kernel_magic_zip)) ||
	    !kle(source, local + 26, &name_length) ||
	    !kle(source, local + 28, &extra_length) ||
	    !kadd(local + ZIP_LOCAL_HEADER, (size_t)name_length + extra_length,
		  source.len, &end)) {
		return false;
	}
	*out = end;
	return true;
}

kernel_status kernel_zip_slice(const struct kernel_context *context,
			       uint64_t payload, uint64_t size,
			       kernel_slice *out)
{
	size_t local = 0;
	if (!ksize_from(payload, &local)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	size_t start = 0;
	if (!zip_payload_start(kslice_of_context(context), local, &start)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	return kernel_image_slice(context, start, size, out);
}

static kernel_status zip_central(kslice source, size_t at, size_t directory_end,
				 struct zip_stamp *stamp, size_t *out_next,
				 struct kentry *out)
{
	uint16_t flags = 0;
	uint16_t method = 0;
	uint16_t mod_time = 0;
	uint16_t mod_date = 0;
	uint32_t compressed32 = 0;
	uint32_t uncompressed32 = 0;
	uint16_t name_length = 0;
	uint16_t extra_length = 0;
	uint16_t comment_length = 0;
	uint32_t attributes = 0;
	uint32_t local32 = 0;
	if (!kfit(at, ZIP_CENTRAL_HEADER, directory_end) ||
	    !khas(source, at, zip_central_magic, sizeof(zip_central_magic)) ||
	    !kle(source, at + 8, &flags) || !kle(source, at + 10, &method) ||
	    !kle(source, at + 12, &mod_time) ||
	    !kle(source, at + 14, &mod_date) ||
	    !kle(source, at + 20, &compressed32) ||
	    !kle(source, at + 24, &uncompressed32) ||
	    !kle(source, at + 28, &name_length) ||
	    !kle(source, at + 30, &extra_length) ||
	    !kle(source, at + 32, &comment_length) ||
	    !kle(source, at + 38, &attributes) ||
	    !kle(source, at + 42, &local32)) {
		return KERNEL_STATUS_INVALID_DATA;
	}

	if ((flags & ZIP_FLAG_MASKED) != 0) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	size_t name_end = 0;
	size_t extra_end = 0;
	size_t next = 0;
	if (!kadd(at + ZIP_CENTRAL_HEADER, name_length, directory_end,
		  &name_end) ||
	    !kadd(name_end, extra_length, directory_end, &extra_end) ||
	    !kadd(extra_end, comment_length, directory_end, &next)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	struct zip64_fields wide;
	kernel_status status = zip64_central(source, name_end, extra_end,
					     uncompressed32, compressed32,
					     local32, &wide);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (method == ZIP_AES_METHOD) {
		kslice field;
		bool found = false;
		status = zip_extra_find(source, name_end, extra_end,
					ZIP_EXTRA_AES, &field, &found);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (!found || field.len != ZIP_AES_DATA_LENGTH) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (field.ptr[2] != 'A' || field.ptr[3] != 'E') {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		const uint8_t strength = field.ptr[4];
		if (strength < 1 || strength > 3) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		uint16_t inner = 0;
		if (!kle(field, 5, &inner)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (!zip_method_supported(inner)) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		method = inner;
	}
	const uint64_t uncompressed = wide.uncompressed;
	const uint64_t compressed = wide.compressed;
	kslice name;
	if (!kcut(source, at + ZIP_CENTRAL_HEADER, name_length, &name)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const uint32_t mode = attributes >> 16;
	kernel_entry_kind kind = KERNEL_ENTRY_FILE;
	if ((mode & 0xF000) == 0x4000 ||
	    (name.len > 0 && name.ptr[name.len - 1] == '/')) {
		kind = KERNEL_ENTRY_DIRECTORY;
	} else if ((mode & 0xF000) == 0xA000) {
		kind = KERNEL_ENTRY_SYMLINK;
	}
	kslice link = { nullptr, 0 };
	size_t local = 0;
	if (kind == KERNEL_ENTRY_SYMLINK && method == 0 && uncompressed > 0 &&
	    uncompressed <= ZIP_LINK_LIMIT && ksize_from(wide.local, &local)) {
		size_t start = 0;
		if (zip_payload_start(source, local, &start)) {
			(void)kcut(source, start, (size_t)uncompressed, &link);
		}
	}
	const bool descriptor = (flags & 0x08) != 0;
	*out = (struct kentry){
		.e = {
			.name = name,
			.link = link,
			.uncompressed_size = uncompressed,
			.compressed_size = compressed,
			.modification_time =
				zip_time_cached(stamp, mod_time, mod_date),
			.mode = (uint16_t)mode,
			.compression_method = method,
			.kind = kind,
			.is_encrypted = (flags & 0x01) != 0,
			.size_known = (bool)(!descriptor || uncompressed != 0),
			.name_encoding = (flags & ZIP_FLAG_UTF8) != 0 ?
						 KERNEL_NAME_ENCODING_UTF8 :
						 KERNEL_NAME_ENCODING_CP437,
		},
		.payload = wide.local,
	};
	*out_next = next;
	return KERNEL_STATUS_OK;
}

typedef struct zip_pass {
	klisting list;
	size_t directory;
	size_t directory_end;
	size_t cursor;
	size_t walked;
	size_t count;
	struct zip_stamp stamp;
} zip_pass;

static void zip_reset(void *state)
{
	zip_pass *pass = state;
	pass->cursor = pass->directory;
	pass->walked = 0;
	pass->stamp = (struct zip_stamp){ 0 };
}

static kernel_status zip_step(void *state, bool *out_done)
{
	zip_pass *pass = state;
	klisting *list = &pass->list;
	if (pass->cursor >= pass->directory_end) {
		if (pass->walked != pass->count) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		*out_done = true;
		return KERNEL_STATUS_OK;
	}
	const kslice source = kslice_of_context(list->context);
	struct kentry entry = { 0 };
	size_t next = 0;
	const kernel_status status = zip_central(source, pass->cursor,
						 pass->directory_end,
						 &pass->stamp, &next, &entry);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	pass->cursor = next;
	pass->walked++;
	return klist_emit(list, &entry, nullptr);
}

kernel_status kernel_zip_open(struct kernel_context *context,
			      kernel_slice password)
{
	(void)password;
	const kslice source = kslice_of_context(context);
	zip_directory eocd = { 0 };
	kernel_status status = zip_locate_eocd(source, &eocd);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	zip_directory zip64 = { 0 };
	if (zip_locate_zip64(source, &eocd, &zip64)) {
		eocd = zip64;
	}
	if (eocd.directory_offset > (uint64_t)source.len ||
	    eocd.directory_size >
		    (uint64_t)source.len - eocd.directory_offset) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	zip_pass pass = {
		.list = { .context = context },
		.directory = (size_t)eocd.directory_offset,
		.count = (size_t)eocd.total_entry_count,
	};
	pass.directory_end = pass.directory + (size_t)eocd.directory_size;
	return kernel_walk(context, &pass.list, &pass, zip_reset, zip_step);
}

typedef struct zip_span_layout {
	kernel_slices parts;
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
	if (disk > UINT16_MAX || (size_t)disk >= layout->parts.count ||
	    !ksize_from(relative, &relative_at)) {
		return false;
	}
	size_t base = 0;
	for (size_t index = 0; index < (size_t)disk; index++) {
		if (!kadd(base, layout->parts.ptr[index].len, SIZE_MAX,
			  &base)) {
			return false;
		}
	}
	if (!kadd(base, relative_at, SIZE_MAX, &base) || base < layout->drop) {
		return false;
	}
	*out = base - layout->drop;
	return true;
}

static kernel_status zip_span_locate(kslice source, kernel_slices parts,
				     size_t drop, zip_span_layout *out)
{
	zip_directory found = { 0 };
	kernel_status status = zip_locate_eocd(source, &found);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	*out = (zip_span_layout){
		.parts = parts,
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
			   directory_disk == UINT16_MAX ||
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
				   kernel_slices parts, size_t drop,
				   size_t *size_io)
{
	const kslice source = { image, size };
	zip_span_layout layout = { 0 };
	kernel_status status = zip_span_locate(source, parts, drop, &layout);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	*size_io = size;
	return zip_span_rewrite(image, size, &layout, size_io);
}
