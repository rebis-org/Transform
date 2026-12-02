#include "bytes.h"
#include "civil.h"
#include "container.h"
#define ISO_SECTOR    2048U
#define ISO_MAX_DEPTH 64U

static bool iso_both(kslice source, size_t at, size_t width, uint64_t *out)
{
	kslice little;
	kslice big;
	if (!kcut(source, at, width, &little) ||
	    !kcut(source, at + width, width, &big)) {
		return false;
	}
	const uint64_t value = kload(little.ptr, width, false);
	if (value != kload(big.ptr, width, true)) {
		return false;
	}
	*out = value;
	return true;
}

static uint64_t iso_time(kslice record, size_t at)
{
	kslice field;
	int64_t seconds = 0;
	if (!kcut(record, at, 7, &field) ||
	    !kcivil_seconds(1900 + (int)field.ptr[0], field.ptr[1],
			    field.ptr[2], field.ptr[3], field.ptr[4],
			    field.ptr[5], &seconds)) {
		return 0;
	}
	seconds -= ((int64_t)(int8_t)field.ptr[6] * 15) * 60;
	return seconds > 0 ? (uint64_t)seconds : 0;
}

typedef struct iso_frame {
	uint64_t extent;
	uint64_t size;
	const uint8_t *prefix;
	size_t prefix_length;
	size_t cursor;
} iso_frame;

typedef struct iso_root {
	uint64_t extent;
	uint64_t size;
	uint64_t block_size;
} iso_root;

static size_t iso_trim_name(const uint8_t *name, size_t length)
{
	size_t end = length;
	while (end > 0 && name[end - 1] >= '0' && name[end - 1] <= '9') {
		end--;
	}
	if (end > 0 && end < length && name[end - 1] == ';') {
		end--;
	} else {
		end = length;
	}
	while (end > 0 && name[end - 1] == '.') {
		end--;
	}
	return end;
}

static bool iso_record(kslice source, size_t at, uint64_t block_size,
		       struct kentry *out, bool *out_multi_extent,
		       size_t *out_length)
{
	kslice head;
	if (!kcut(source, at, 34, &head) || head.ptr[0] < 34) {
		return false;
	}
	kslice record;
	if (!kcut(source, at, head.ptr[0], &record)) {
		return false;
	}
	const size_t name_length = record.ptr[32];
	if (name_length == 0 ||
	    record.len < 33 + name_length + (name_length % 2 == 0 ? 1U : 0U)) {
		return false;
	}
	const uint8_t *name = record.ptr + 33;
	if (name_length == 1 && (name[0] == 0 || name[0] == 1)) {
		return false;
	}
	uint64_t extent = 0;
	uint64_t size = 0;
	if (!iso_both(source, at + 2, 4, &extent) ||
	    !iso_both(source, at + 10, 4, &size)) {
		return false;
	}
	const size_t trimmed = iso_trim_name(name, name_length);
	if (trimmed == 0) {
		return false;
	}
	if (!ksize_from(extent, nullptr) || extent > UINT64_MAX / block_size) {
		return false;
	}
	*out = (struct kentry){
		.e = {
			.name = (kslice){ name, trimmed },
			.uncompressed_size = size,
			.compressed_size = size,
			.modification_time = iso_time(record, 18),
			.kind = (record.ptr[25] & 0x02) != 0 ?
					KERNEL_ENTRY_DIRECTORY :
					KERNEL_ENTRY_FILE,
			.size_known = true,
		},
		.payload = extent * block_size,
	};
	*out_multi_extent = (record.ptr[25] & 0x80) != 0;
	*out_length = record.len;
	return true;
}

typedef struct iso_pass {
	klisting list;
	iso_root root;
	size_t depth;
	iso_frame stack[ISO_MAX_DEPTH + 1];
} iso_pass;

static void iso_reset(void *state)
{
	iso_pass *pass = state;
	pass->depth = 0;
	pass->stack[0] = (iso_frame){ .extent = pass->root.extent,
				      .size = pass->root.size };
}

static kernel_status iso_step(void *state, bool *out_done)
{
	iso_pass *pass = state;
	klisting *list = &pass->list;
	const kslice source = kslice_of_context(list->context);
	const uint64_t block_size = pass->root.block_size;
	for (;;) {
		iso_frame *frame = &pass->stack[pass->depth];
		if (frame->cursor >= frame->size) {
			if (pass->depth == 0) {
				*out_done = true;
				return KERNEL_STATUS_OK;
			}
			pass->depth--;
			continue;
		}

		const uint64_t start =
			(frame->extent * block_size) + (uint64_t)frame->cursor;
		if (start > (uint64_t)source.len) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t at = (size_t)start;
		kslice peek;
		if (!kcut(source, at, 34, &peek)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (peek.ptr[0] == 0) {
			frame->cursor = frame->size;
			continue;
		}
		if (peek.ptr[32] == 1 &&
		    (peek.ptr[33] == 0 || peek.ptr[33] == 1)) {
			frame->cursor += peek.ptr[0];
			continue;
		}
		struct kentry entry = { 0 };
		bool multi_extent = false;
		size_t record_length = 0;
		if (!iso_record(source, at, block_size, &entry, &multi_extent,
				&record_length)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		frame->cursor += record_length;
		if (multi_extent) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		entry.parent = (kslice){ frame->prefix, frame->prefix_length };
		const size_t published =
			frame->prefix_length == 0 ?
				entry.e.name.len :
				frame->prefix_length + 1 + entry.e.name.len;
		kernel_entry *record = nullptr;
		const kernel_status status = klist_emit(list, &entry, &record);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (entry.e.kind == KERNEL_ENTRY_DIRECTORY) {
			if (pass->depth == ISO_MAX_DEPTH) {
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			pass->depth++;
			pass->stack[pass->depth] = (iso_frame){
				.extent = entry.payload / block_size,
				.size = entry.e.uncompressed_size,
				.prefix = record == nullptr ? nullptr :
							      record->name.ptr,
				.prefix_length = published,
			};
		}
		return KERNEL_STATUS_OK;
	}
}

kernel_status kernel_iso_open(struct kernel_context *context,
			      kernel_slice password)
{
	(void)password;
	const kslice source = kslice_of_context(context);
	uint64_t block_size = 0;
	uint64_t root_extent = 0;
	uint64_t root_size = 0;
	bool found = false;
	for (size_t sector = 16; sector < 65552 && !found; sector++) {
		const size_t at = sector * ISO_SECTOR;
		kslice descriptor;
		if (!kcut(source, at, 7, &descriptor)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (memcmp(descriptor.ptr + 1, kernel_magic_iso + 1, 5) != 0) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (descriptor.ptr[0] == 255) {
			break;
		}
		if (descriptor.ptr[0] != 1) {
			continue;
		}
		if (!iso_both(source, at + 128, 2, &block_size) ||
		    block_size == 0) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (!iso_both(source, at + 156 + 2, 4, &root_extent) ||
		    !iso_both(source, at + 156 + 10, 4, &root_size)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (root_extent > UINT64_MAX / block_size) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		found = true;
	}
	if (!found) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	iso_pass pass = {
		.list = { .context = context },
		.root = {
			.extent = root_extent,
			.size = root_size,
			.block_size = block_size,
		},
	};
	return kernel_walk(context, &pass.list, &pass, iso_reset, iso_step);
}
