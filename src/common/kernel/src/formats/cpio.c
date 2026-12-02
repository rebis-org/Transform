#include "bytes.h"
#include "container.h"
#include "text.h"

enum cpio_variant {
	CPIO_NEWC = 0,
	CPIO_ODC,
	CPIO_BINARY_LE,
	CPIO_BINARY_BE,
};

#define CPIO_FIELDS 13

struct cpio_layout {
	uint8_t magic_length;
	uint8_t field_count;
	uint8_t width;
	uint8_t wide[2];
	uint8_t wide_width;
	uint8_t mode_field;
	uint8_t mtime_field;
	uint8_t size_field;
	uint8_t name_field;
	uint8_t radix;
	bool binary;
	bool little;
};

#define CPIO_NONE UINT8_MAX
static const struct cpio_layout cpio_layouts[4] = {
	[CPIO_NEWC] = { .magic_length = 6,
			.field_count = 13,
			.width = 8,
			.wide = { CPIO_NONE, CPIO_NONE },
			.wide_width = 8,
			.mode_field = 1,
			.mtime_field = 5,
			.size_field = 6,
			.name_field = 11,
			.radix = 16 },
	[CPIO_ODC] = { .magic_length = 6,
		       .field_count = 10,
		       .width = 6,
		       .wide = { 7, 9 },
		       .wide_width = 11,
		       .mode_field = 2,
		       .mtime_field = 7,
		       .size_field = 9,
		       .name_field = 8,
		       .radix = 8 },
	[CPIO_BINARY_LE] = { .magic_length = 2,
			     .field_count = 10,
			     .width = 2,
			     .wide = { 7, 9 },
			     .wide_width = 4,
			     .mode_field = 2,
			     .mtime_field = 7,
			     .size_field = 9,
			     .name_field = 8,
			     .radix = 16,
			     .binary = true,
			     .little = true },
	[CPIO_BINARY_BE] = { .magic_length = 2,
			     .field_count = 10,
			     .width = 2,
			     .wide = { 7, 9 },
			     .wide_width = 4,
			     .mode_field = 2,
			     .mtime_field = 7,
			     .size_field = 9,
			     .name_field = 8,
			     .radix = 16,
			     .binary = true },
};

static uint8_t cpio_field_width(const struct cpio_layout *layout, uint8_t field)
{
	return (field == layout->wide[0] || field == layout->wide[1]) ?
		       layout->wide_width :
		       layout->width;
}

static bool cpio_variant_at(kslice source, size_t at, enum cpio_variant *out)
{
	if (khas(source, at, kernel_magic_cpio_newc,
		 sizeof(kernel_magic_cpio_newc))) {
		*out = CPIO_NEWC;
		return true;
	}
	if (khas(source, at, kernel_magic_cpio_crc,
		 sizeof(kernel_magic_cpio_crc))) {
		*out = CPIO_NEWC;
		return true;
	}
	if (khas(source, at, kernel_magic_cpio_odc,
		 sizeof(kernel_magic_cpio_odc))) {
		*out = CPIO_ODC;
		return true;
	}
	if (khas(source, at, kernel_magic_cpio_binary_le,
		 sizeof(kernel_magic_cpio_binary_le))) {
		*out = CPIO_BINARY_LE;
		return true;
	}
	if (khas(source, at, kernel_magic_cpio_binary_be,
		 sizeof(kernel_magic_cpio_binary_be))) {
		*out = CPIO_BINARY_BE;
		return true;
	}
	return false;
}

typedef struct cpio_header {
	uint64_t mode;
	uint64_t filesize;
	uint64_t namesize;
	uint64_t mtime;
	size_t header_size;
	size_t name_offset;
} cpio_header;

static bool cpio_read_header(kslice source, size_t offset,
			     enum cpio_variant variant, cpio_header *out)
{
	const struct cpio_layout *layout = &cpio_layouts[variant];
	uint64_t value[CPIO_FIELDS] = { 0 };
	size_t at = offset + layout->magic_length;
	for (uint8_t field = 0; field < layout->field_count; field++) {
		kslice encoded;
		if (!kcut(source, at, cpio_field_width(layout, field),
			  &encoded)) {
			return false;
		}
		if (layout->binary) {
			if (layout->little &&
			    encoded.len == layout->wide_width) {
				value[field] = kload(encoded.ptr, 2, false)
						       << 16 |
					       kload(encoded.ptr + 2, 2, false);
			} else {
				value[field] = kload(encoded.ptr, encoded.len,
						     (bool)!layout->little);
			}
		} else if (!knumeric(encoded, layout->radix, &value[field])) {
			return false;
		}
		at += encoded.len;
	}
	const uint64_t namesize = value[layout->name_field];
	const uint64_t filesize = value[layout->size_field];
	if (namesize == 0 || namesize > source.len ||
	    !ksize_from(namesize, nullptr) || !ksize_from(filesize, nullptr)) {
		return false;
	}
	*out = (cpio_header){
		.mode = value[layout->mode_field],
		.filesize = filesize,
		.namesize = namesize,
		.mtime = value[layout->mtime_field],
		.header_size = at - offset,
		.name_offset = at,
	};
	return true;
}

static size_t cpio_pad(enum cpio_variant variant, size_t position)
{
	const size_t alignment = variant == CPIO_NEWC ? 4 :
				 variant == CPIO_ODC  ? 0 :
							2;
	return alignment == 0		 ? 0 :
	       position % alignment == 0 ? 0 :
					   alignment - (position % alignment);
}

static bool cpio_kind(uint64_t mode, kernel_entry_kind *out)
{
	switch (mode & 0170000U) {
	case 0100000U:
		*out = KERNEL_ENTRY_FILE;
		return true;
	case 0040000U:
		*out = KERNEL_ENTRY_DIRECTORY;
		return true;
	case 0120000U:
		*out = KERNEL_ENTRY_SYMLINK;
		return true;
	default:
		return false;
	}
}

typedef struct cpio_pass {
	klisting list;
	size_t cursor;
} cpio_pass;

static void cpio_reset(void *state)
{
	cpio_pass *pass = state;
	pass->cursor = 0;
}

static kernel_status cpio_step(void *state, bool *out_done)
{
	cpio_pass *pass = state;
	klisting *list = &pass->list;
	const kslice source = kslice_of_context(list->context);
	for (;;) {
		enum cpio_variant variant = CPIO_NEWC;
		if (!cpio_variant_at(source, pass->cursor, &variant)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		cpio_header header = { 0 };
		if (!cpio_read_header(source, pass->cursor, variant, &header)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		kslice name;
		if (!kcut(source, header.name_offset, (size_t)header.namesize,
			  &name) ||
		    name.ptr[name.len - 1] != 0) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t name_length = name.len - 1;
		if (name_length == 10 &&
		    memcmp(name.ptr, "TRAILER!!!", 10) == 0) {
			*out_done = true;
			return KERNEL_STATUS_OK;
		}
		const size_t data_offset =
			header.name_offset + name.len +
			cpio_pad(variant, header.name_offset + name.len);
		size_t record_end = 0;
		if (!kadd(data_offset, (size_t)header.filesize, source.len,
			  &record_end)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		pass->cursor = record_end + cpio_pad(variant, record_end);
		kernel_entry_kind kind = KERNEL_ENTRY_FILE;
		if (!cpio_kind(header.mode, &kind)) {
			continue;
		}
		struct kentry entry = {
			.e = {
				.name = (kslice){ name.ptr, name_length },
				.uncompressed_size = header.filesize,
				.compressed_size = header.filesize,
				.modification_time = header.mtime,
				.mode = (uint16_t)header.mode,
				.kind = kind,
				.size_known = true,
			},
			.payload = data_offset,
		};
		if (kind == KERNEL_ENTRY_SYMLINK &&
		    !kcut(source, data_offset, (size_t)header.filesize,
			  &entry.e.link)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		return klist_emit(list, &entry, nullptr);
	}
}

kernel_status kernel_cpio_open(struct kernel_context *context,
			       kernel_slice password)
{
	(void)password;
	cpio_pass pass = { .list = { .context = context } };
	return kernel_walk(context, &pass.list, &pass, cpio_reset, cpio_step);
}
