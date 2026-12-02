#include "container.h"
#include "text.h"
#include "vocab.h"

#define KERNEL_MAGIC_DEFINE(name, ...)                                         \
	const uint8_t kernel_magic_##name[] = { __VA_ARGS__ };
KERNEL_MAGIC_SPELLINGS(KERNEL_MAGIC_DEFINE)
#undef KERNEL_MAGIC_DEFINE

void *kclaim(klisting *list, size_t size, size_t align)
{
	if (!list->fill) {
		kbook(&list->extra, size);
		return nullptr;
	}
	return karena_claim(&list->context->arena, size, align);
}

kernel_status kstage(klisting *list, const kslice *parts, size_t count,
		     size_t length, const uint8_t **out)
{
	*out = kernel_absent(list->context);
	if (length == 0) {
		return KERNEL_STATUS_OK;
	}
	uint8_t *dst = kclaim(list, length, _Alignof(max_align_t));
	if (!list->fill) {
		return KERNEL_STATUS_OK;
	}
	if (dst == nullptr) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	size_t at = 0;
	for (size_t index = 0; index < count; index++) {
		if (parts[index].len != 0) {
			memcpy(dst + at, parts[index].ptr, parts[index].len);
		}
		at += parts[index].len;
	}
	*out = dst;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_dup(struct kernel_context *context, kernel_slice source,
			 kernel_slice *out)
{
	klisting one = { .context = context, .fill = true };
	const uint8_t *bytes = nullptr;
	const kernel_status status =
		kstage(&one, &source, 1, source.len, &bytes);
	*out = (kernel_slice){ bytes, source.len };
	return status;
}

kernel_status kernel_reserve(struct kernel_context *context, size_t count,
			     size_t extra)
{
	const size_t aligned =
		kalign_up(context->data_prefix, _Alignof(max_align_t));
	const size_t entries = ksat_mul(count, sizeof(kernel_entry));
	const size_t payloads = ksat_mul(count, sizeof(uint64_t));
	const size_t demand =
		ksat_add(ksat_add(ksat_add(aligned, entries), payloads), extra);
	if (demand > context->arena.capacity || demand == SIZE_MAX) {
		context->entries = nullptr;
		context->payloads = nullptr;
		context->entry_total = 0;
		context->arena.used = context->data_prefix;
		context->arena.need = demand;
		return demand == SIZE_MAX ? KERNEL_STATUS_RESOURCE_LIMIT :
					    KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	uint8_t *const base = context->arena.base + aligned;
	context->entries = (kernel_entry *)(void *)base;
	context->payloads = (uint64_t *)(void *)(base + entries);
	context->entry_total = count;
	context->arena.used = aligned + entries + payloads;
	return KERNEL_STATUS_OK;
}

static kernel_status kentry_stage(klisting *list, const struct kentry *entry,
				  const uint8_t **name, size_t *name_length,
				  const uint8_t **link)
{
	const bool qualified = entry->parent.len != 0;
	const size_t length = qualified ?
				      ksat_add(ksat_add(entry->parent.len, 1),
					       entry->e.name.len) :
				      entry->e.name.len;
	const kslice parts[3] = {
		qualified ? entry->parent : entry->e.name,
		{ (const uint8_t *)"/", qualified ? 1 : 0 },
		entry->e.name,
	};
	const kslice link_part[1] = { entry->e.link };
	kernel_status status = KERNEL_STATUS_OK;
	if (qualified || entry->staged) {
		if (length == SIZE_MAX) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
		status = kstage(list, parts, qualified ? 3 : 1, length, name);
	} else {
		*name = length == 0 ? kernel_absent(list->context) :
				      entry->e.name.ptr;
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (entry->staged) {
		status = kstage(list, link_part, 1, entry->e.link.len, link);
	} else {
		*link = entry->e.link.len == 0 ? kernel_absent(list->context) :
						 entry->e.link.ptr;
	}
	*name_length = length;
	return status;
}

kernel_status klist_emit(klisting *list, const struct kentry *entry,
			 kernel_entry **out_record)
{
	if (out_record != nullptr) {
		*out_record = nullptr;
	}
	const uint8_t *name = nullptr;
	const uint8_t *link = nullptr;
	size_t name_length = 0;
	const kernel_status status =
		kentry_stage(list, entry, &name, &name_length, &link);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (list->fill && list->used >= list->context->entry_total) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	kernel_entry *slot = list->fill ? &list->context->entries[list->used] :
					  nullptr;
	const size_t index = list->used++;
	if (slot == nullptr) {
		return KERNEL_STATUS_OK;
	}
	*slot = entry->e;
	slot->name = (kernel_slice){ name, name_length };
	slot->link = (kernel_slice){ link, entry->e.link.len };
	list->context->payloads[index] = entry->payload;
	if (out_record != nullptr) {
		*out_record = slot;
	}
	return KERNEL_STATUS_OK;
}

static kernel_status klisting_run(kwalk *walk)
{
	walk->reset(walk->state);
	for (;;) {
		bool done = false;
		const kernel_status status = walk->step(walk->state, &done);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (done) {
			return KERNEL_STATUS_OK;
		}
	}
}

kernel_status kernel_listing(struct kernel_context *context, kwalk walk)
{
	walk.list->context = context;
	walk.list->fill = false;
	walk.list->used = 0;
	walk.list->extra = 0;
	kernel_status status = klisting_run(&walk);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (walk.list->used == 0) {
		kernel_seal(context);
		return KERNEL_STATUS_OK;
	}
	status = kernel_reserve(context, walk.list->used, walk.list->extra);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	walk.list->fill = true;
	walk.list->used = 0;
	status = klisting_run(&walk);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (walk.list->used != context->entry_total) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	kernel_seal(context);
	return KERNEL_STATUS_OK;
}

kernel_status kernel_image_slice(const struct kernel_context *context,
				 size_t offset, uint64_t size,
				 kernel_slice *out)
{
	size_t length = 0;
	if (!ksize_from(size, &length) ||
	    !kfit(offset, length, context->size)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*out = (kernel_slice){ context->data + offset, length };
	return KERNEL_STATUS_OK;
}

kernel_status kernel_stored_slice(const struct kernel_context *context,
				  uint64_t payload, uint64_t size,
				  kernel_slice *out)
{
	size_t offset = 0;
	if (!ksize_from(payload, &offset)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	return kernel_image_slice(context, offset, size, out);
}

#define KERNEL_XIP_SNIFF_WINDOW ((size_t)4096)

static kernel_format xar_refine(kslice source)
{
	uint16_t header_size = 0;
	uint64_t toc_length = 0;
	if (!kbe(source, 4, &header_size) || header_size < 28 ||
	    !kbe(source, 8, &toc_length) ||
	    toc_length > (uint64_t)(SIZE_MAX - header_size)) {
		return KERNEL_FORMAT_XAR;
	}
	const size_t heap = (size_t)header_size + (size_t)toc_length;
	if (heap > source.len) {
		return KERNEL_FORMAT_XAR;
	}
	const size_t available = source.len - heap;
	const size_t window = available < KERNEL_XIP_SNIFF_WINDOW ?
				      available :
				      KERNEL_XIP_SNIFF_WINDOW;
	for (size_t at = 0; at < window;) {
		const uint8_t *hit = memchr(source.ptr + heap + at,
					    kernel_magic_pbxz[0], window - at);
		if (hit == nullptr) {
			break;
		}
		at = (size_t)(hit - (source.ptr + heap));
		if (khas(source, heap + at, kernel_magic_pbxz,
			 sizeof(kernel_magic_pbxz))) {
			return KERNEL_FORMAT_XIP;
		}
		at++;
	}
	return KERNEL_FORMAT_XAR;
}

static const struct kmagic zip_probes[] = {
	{ kernel_magic_zip, (uint8_t)sizeof(kernel_magic_zip), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic rar_probes[] = {
	{ kernel_magic_rar, (uint8_t)sizeof(kernel_magic_rar), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic sevenzip_probes[] = {
	{ kernel_magic_sevenzip, (uint8_t)sizeof(kernel_magic_sevenzip), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic tar_probes[] = {
	{ kernel_magic_tar, (uint8_t)sizeof(kernel_magic_tar), 257 },
	{ nullptr, 0, 0 },
};

static const struct kmagic cpio_probes[] = {
	{ kernel_magic_cpio_newc, (uint8_t)sizeof(kernel_magic_cpio_newc), 0 },
	{ kernel_magic_cpio_crc, (uint8_t)sizeof(kernel_magic_cpio_crc), 0 },
	{ kernel_magic_cpio_odc, (uint8_t)sizeof(kernel_magic_cpio_odc), 0 },
	{ kernel_magic_cpio_binary_le,
	  (uint8_t)sizeof(kernel_magic_cpio_binary_le), 0 },
	{ kernel_magic_cpio_binary_be,
	  (uint8_t)sizeof(kernel_magic_cpio_binary_be), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic iso_probes[] = {
	{ kernel_magic_iso, (uint8_t)sizeof(kernel_magic_iso), 16 * 2048 },
	{ nullptr, 0, 0 },
};

static const struct kmagic xar_probes[] = {
	{ kernel_magic_xar, (uint8_t)sizeof(kernel_magic_xar), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic wim_probes[] = {
	{ kernel_magic_wim, (uint8_t)sizeof(kernel_magic_wim), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic squashfs_probes[] = {
	{ kernel_magic_squashfs, (uint8_t)sizeof(kernel_magic_squashfs), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic dwarfs_probes[] = {
	{ kernel_magic_dwarfs, (uint8_t)sizeof(kernel_magic_dwarfs), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic apfs_probes[] = {
	{ kernel_magic_apfs, (uint8_t)sizeof(kernel_magic_apfs), 0 },
	{ nullptr, 0, 0 },
};

static const struct kmagic shell_probes[] = {
	{ nullptr, 0, 0 },
};

#ifndef KERNEL_HAVE_STDK
kernel_status kernel_engine_open(struct kernel_context *context,
				 kernel_slice password)
{
	(void)context;
	(void)password;
	return KERNEL_STATUS_UNSUPPORTED;
}
#endif

const struct kformat_row kernel_formats[KERNEL_FORMAT_COUNT] = {
	[KERNEL_FORMAT_ZIP] = { .name = "zip",
				.magics = zip_probes,
				.open = kernel_zip_open,
				.slice = kernel_zip_slice,
				.join = kernel_zip_span_join,
				.spanned = kernel_magic_zip_spanned,
				.spanned_length = (uint8_t)sizeof(
					kernel_magic_zip_spanned),
				.profile = KERNEL_PROFILE_ZIP,
				.volume = KVOLUME_JOIN,
				.writable = true },
	[KERNEL_FORMAT_RAR] = { .name = "rar",
				.magics = rar_probes,
				.open = kernel_rar_open,
				.profile = KERNEL_PROFILE_RAR,
				.volume = KVOLUME_ENGINE },
	[KERNEL_FORMAT_SEVENZIP] = { .name = "sevenzip",
				     .magics = sevenzip_probes,
				     .open = kernel_sevenzip_open,
				     .profile = KERNEL_PROFILE_SEVEN_ZIP,
				     .volume = KVOLUME_JOIN },
	[KERNEL_FORMAT_TAR] = { .name = "tar",
				.magics = tar_probes,
				.open = kernel_tar_open,
				.slice = kernel_stored_slice,
				.profile = KERNEL_PROFILE_TAR,
				.volume = KVOLUME_ENGINE,
				.writable = true },
	[KERNEL_FORMAT_CPIO] = { .name = "cpio",
				 .magics = cpio_probes,
				 .open = kernel_cpio_open,
				 .slice = kernel_stored_slice,
				 .profile = KERNEL_PROFILE_CPIO },
	[KERNEL_FORMAT_ISO] = { .name = "iso",
				.magics = iso_probes,
				.open = kernel_iso_open,
				.slice = kernel_stored_slice,
				.profile = KERNEL_PROFILE_ISO },
	[KERNEL_FORMAT_XAR] = { .name = "xar",
				.magics = xar_probes,
				.open = kernel_engine_open,
				.refine = xar_refine,
				.profile = KERNEL_PROFILE_XAR,
				.shell = true },
	[KERNEL_FORMAT_WIM] = { .name = "wim",
				.magics = wim_probes,
				.open = kernel_engine_open,
				.profile = KERNEL_PROFILE_WIM,
				.volume = KVOLUME_ENGINE },
	[KERNEL_FORMAT_SQUASHFS] = { .name = "squashfs",
				     .magics = squashfs_probes,
				     .open = kernel_engine_open,
				     .profile = KERNEL_PROFILE_SQUASHFS },
	[KERNEL_FORMAT_DWARFS] = { .name = "dwarfs",
				   .magics = dwarfs_probes,
				   .open = kernel_engine_open,
				   .profile = KERNEL_PROFILE_DWARFS },
	[KERNEL_FORMAT_XIP] = { .name = "xip",
				.magics = shell_probes,
				.open = kernel_engine_open,
				.profile = KERNEL_PROFILE_XIP,
				.shell = true },
	[KERNEL_FORMAT_APFS] = { .name = "apfs",
				 .magics = apfs_probes,
				 .open = kernel_engine_open,
				 .profile = KERNEL_PROFILE_APFS },
	[KERNEL_FORMAT_PKG] = { .name = "pkg",
				.magics = shell_probes,
				.open = kernel_engine_open,
				.profile = KERNEL_PROFILE_PKG,
				.shell = true },
};

static inline bool kmagic_hit(kslice source, const struct kmagic *probe)
{
	kslice window;

	if (probe->length == 0 || probe->bytes == nullptr) {
		return false;
	}
	return (kcut(source, probe->offset, probe->length, &window) &&
		window.ptr[0] == probe->bytes[0] &&
		memcmp(window.ptr, probe->bytes, probe->length) == 0) != 0;
}

kernel_status kernel_sniff_bytes(kslice source, kernel_format *out_format)
{
	if (out_format == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_format = KERNEL_FORMAT_UNKNOWN;
	for (size_t index = 1; index < (size_t)KERNEL_FORMAT_COUNT; index++) {
		const struct kformat_row *row = &kernel_formats[index];
		if (row->magics == nullptr) {
			continue;
		}
		for (const struct kmagic *probe = row->magics;
		     probe->bytes != nullptr; probe++) {
			if (!kmagic_hit(source, probe)) {
				continue;
			}
			*out_format = row->refine != nullptr ?
					      row->refine(source) :
					      (kernel_format)index;
			return KERNEL_STATUS_OK;
		}
	}
	return KERNEL_STATUS_UNSUPPORTED;
}

kernel_status kernel_volume_format(kslice head, kernel_format *out_format)
{
	for (size_t index = 1; index < (size_t)KERNEL_FORMAT_COUNT; index++) {
		const struct kformat_row *row = &kernel_formats[index];
		if (row->spanned != nullptr &&
		    khas(head, 0, row->spanned, row->spanned_length)) {
			*out_format = (kernel_format)index;
			return KERNEL_STATUS_OK;
		}
	}
	return kernel_sniff_bytes(head, out_format);
}

kernel_status kernel_name_kind_detect(kernel_slice name,
				      kernel_name_kind *out_kind)
{
	if ((name.ptr == nullptr && name.len != 0) || out_kind == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_kind = KERNEL_NAME_KIND_NONE;
	if (name.len == 0) {
		return KERNEL_STATUS_OK;
	}
	const char *text = (const char *)(const void *)name.ptr;
	size_t dot = 0;
	bool dotted = false;
	for (size_t at = name.len; at > 0; at--) {
		if (text[at - 1] == '/') {
			break;
		}
		if (!dotted && text[at - 1] == '.') {
			dot = at - 1;
			dotted = true;
		}
	}
	for (size_t index = 0; index < kernel_compound_suffix_count();
	     index++) {
		if (kname_suffix_word(text, name.len,
				      kernel_compound_suffix(index))) {
			*out_kind = kernel_kind_compounds[index].kind;
			return KERNEL_STATUS_OK;
		}
	}
	if (!dotted || dot + 1 == name.len) {
		return KERNEL_STATUS_OK;
	}
	const char *extension = text + dot + 1;
	const size_t length = name.len - dot - 1;
	for (size_t row = 0; row < kernel_kind_count; row++) {
		for (const char *const *alias = kernel_kind_table[row].aliases;
		     *alias != nullptr; alias++) {
			if (kname_word(extension, length, *alias)) {
				*out_kind = (kernel_name_kind)(row + 1);
				return KERNEL_STATUS_OK;
			}
		}
	}
	return KERNEL_STATUS_OK;
}

const char *kernel_name_kind_wire_name(kernel_name_kind kind)
{
	return kind == KERNEL_NAME_KIND_NONE || kind > kernel_kind_count ?
		       "" :
		       kernel_kind_table[kind - 1].wire_name;
}

size_t kernel_compound_suffix_count(void)
{
	return kernel_kind_compound_count;
}

const char *kernel_compound_suffix(size_t index)
{
	return index < kernel_kind_compound_count ?
		       kernel_kind_compounds[index].suffix :
		       "";
}

kernel_status kernel_catalog_json(kernel_out *out)
{
	if (out == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const char *separator = "";
	kernel_out_text(out, "{\"epoch\":");
	kernel_out_uint(out, KERNEL_ABI_EPOCH, 0);
	kernel_out_text(out, ",\"formats\":[");
	for (size_t index = 1; index < (size_t)KERNEL_FORMAT_COUNT; index++) {
		const char *name = kernel_formats[index].name;
		if (name == nullptr || name[0] == '\0') {
			continue;
		}
		kernel_out_text(out, separator);
		kernel_out_put(out, "\"", 1);
		kernel_out_text(out, name);
		kernel_out_put(out, "\"", 1);
		separator = ",";
	}
	kernel_out_text(out, "]}");
	return kernel_out_status(out);
}
