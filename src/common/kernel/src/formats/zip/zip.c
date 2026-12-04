#include "common.h"
#include "format.h"
#include "primitives.h"
#define ZIP_LOCAL_HEADER    ((size_t)30)
#define ZIP_EXTRA_AES	    0x9901U
#define ZIP_AES_METHOD	    99U
#define ZIP_AES_DATA_LENGTH ((size_t)7)
#define ZIP_FLAG_MASKED	    0x2000U
#define ZIP_FLAG_UTF8	    0x0800U
#define ZIP_LINK_LIMIT	    ((uint64_t)4096)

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
	if (status != KERNEL_STATUS_OK || !found) {
		return status;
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

kernel_status kernel_zip_slice(const kernel_context *context,
			       const kernel_entry_record *record,
			       kernel_slice *out)
{
	size_t start = 0;
	if (!zip_payload_start(kslice_of_context(context),
			       (size_t)record->payload_offset, &start)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	return kernel_image_slice(context, start,
				  record->public_entry.uncompressed_size, out);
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
	kslice link = { NULL, 0 };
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
		.name = name,
		.link = link,
		.size = uncompressed,
		.compressed = compressed,
		.modification_time = zip_time_cached(stamp, mod_time, mod_date),
		.mode = mode,
		.method = method,
		.kind = kind,
		.encrypted = (flags & 0x01) != 0,
		.size_known = (bool)(!descriptor || uncompressed != 0),
		.name_encoding = (flags & ZIP_FLAG_UTF8) != 0 ?
					 KERNEL_NAME_ENCODING_UTF8 :
					 KERNEL_NAME_ENCODING_CP437,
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
	return klist_emit(list, &entry, NULL);
}

kernel_status kernel_zip_open(struct kernel_context *context)
{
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
	const kwalk walk = { .list = &pass.list,
			     .state = &pass,
			     .reset = zip_reset,
			     .step = zip_step };
	return kernel_listing(context, walk);
}
