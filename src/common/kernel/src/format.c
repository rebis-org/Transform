#include "format.h"
#include "vocab.h"

#define KERNEL_MAGIC_DEFINE(name, ...)                                         \
	const uint8_t kernel_magic_##name[] = { __VA_ARGS__ };
KERNEL_MAGIC_SPELLINGS(KERNEL_MAGIC_DEFINE)
#undef KERNEL_MAGIC_DEFINE

_Static_assert(sizeof(kernel_entry_record) % _Alignof(max_align_t) == 0,
	       "the record stride MUST preserve the fill pass alignment");

void *kclaim(klisting *list, size_t size, size_t align)
{
	if (!list->fill) {
		kbook(&list->extra, size);
		return NULL;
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
	if (dst == NULL) {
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
	const uint8_t *bytes = NULL;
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
	const size_t records = ksat_mul(count, sizeof(kernel_entry_record));
	const size_t demand = ksat_add(ksat_add(aligned, records), extra);
	if (demand > context->arena.capacity || demand == SIZE_MAX) {
		context->entries = NULL;
		context->entry_total = 0;
		context->arena.used = context->data_prefix;
		context->arena.need = demand;
		return demand == SIZE_MAX ? KERNEL_STATUS_RESOURCE_LIMIT :
					    KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	context->entries =
		(kernel_entry_record *)(void *)(context->arena.base + aligned);
	context->entry_total = count;
	context->arena.used = aligned + records;
	return KERNEL_STATUS_OK;
}

static kernel_status kentry_stage(klisting *list, const struct kentry *entry,
				  const uint8_t **name, size_t *name_length,
				  const uint8_t **link)
{
	const bool qualified = entry->parent.len != 0;
	const size_t length = qualified ?
				      ksat_add(ksat_add(entry->parent.len, 1),
					       entry->name.len) :
				      entry->name.len;
	const kslice parts[3] = {
		qualified ? entry->parent : entry->name,
		{ (const uint8_t *)"/", qualified ? 1 : 0 },
		entry->name,
	};
	const kslice link_part[1] = { entry->link };
	kernel_status status = KERNEL_STATUS_OK;
	if (qualified || entry->staged) {
		if (length == SIZE_MAX) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
		status = kstage(list, parts, qualified ? 3 : 1, length, name);
	} else {
		*name = length == 0 ? kernel_absent(list->context) :
				      entry->name.ptr;
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (entry->staged) {
		status = kstage(list, link_part, 1, entry->link.len, link);
	} else {
		*link = entry->link.len == 0 ? kernel_absent(list->context) :
					       entry->link.ptr;
	}
	*name_length = length;
	return status;
}

kernel_status klist_emit(klisting *list, const struct kentry *entry,
			 kernel_entry_record **out_record)
{
	if (out_record != NULL) {
		*out_record = NULL;
	}
	const uint8_t *name = NULL;
	const uint8_t *link = NULL;
	size_t name_length = 0;
	const kernel_status status =
		kentry_stage(list, entry, &name, &name_length, &link);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (list->fill && list->used >= list->context->entry_total) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	kernel_entry_record *slot =
		list->fill ? &list->context->entries[list->used] : NULL;
	list->used++;
	if (slot == NULL) {
		return KERNEL_STATUS_OK;
	}
	*slot = (kernel_entry_record){
		.public_entry = {
			.name = { name, name_length },
			.link = { link, entry->link.len },
			.uncompressed_size = entry->size,
			.compressed_size = entry->compressed,
			.modification_time = entry->modification_time,
			.mode = entry->mode,
			.compression_method = entry->method,
			.kind = entry->kind,
			.is_encrypted = entry->encrypted,
			.size_known = entry->size_known,
			.name_encoding = entry->name_encoding,
		},
		.payload_offset = entry->payload,
	};
	if (out_record != NULL) {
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

kernel_status kernel_image_slice(const kernel_context *context, size_t offset,
				 uint64_t size, kernel_slice *out)
{
	size_t length = 0;
	if (!ksize_from(size, &length) ||
	    !kfit(offset, length, context->size)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*out = (kernel_slice){ context->data + offset, length };
	return KERNEL_STATUS_OK;
}

kernel_status kernel_stored_slice(const kernel_context *context,
				  const kernel_entry_record *record,
				  kernel_slice *out)
{
	size_t offset = 0;
	if (!ksize_from(record->payload_offset, &offset)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	return kernel_image_slice(context, offset,
				  record->public_entry.uncompressed_size, out);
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
	for (size_t at = 0; at < window; at++) {
		if (khas(source, heap + at, kernel_magic_pbxz,
			 sizeof(kernel_magic_pbxz))) {
			return KERNEL_FORMAT_XIP;
		}
	}
	return KERNEL_FORMAT_XAR;
}

#define KERNEL_FORMAT_ROWS(X)                                                  \
	X(ZIP, "zip", (KM(zip, 0)), KERNEL_PROFILE_ZIP, KVOLUME_JOIN, 0, 1,    \
	  kernel_zip_open, 0, kernel_zip_slice, 0)                             \
	X(RAR, "rar", (KM(rar, 0)), KERNEL_PROFILE_RAR, KVOLUME_ENGINE, 0, 0,  \
	  kernel_rar_open, kernel_rar_open_with_password, 0, 0)                \
	X(SEVENZIP, "sevenzip", (KM(sevenzip, 0)), KERNEL_PROFILE_SEVEN_ZIP,   \
	  KVOLUME_JOIN, 0, 0, kernel_sevenzip_open,                            \
	  kernel_sevenzip_open_with_password, 0, 0)                            \
	X(TAR, "tar", (KM(tar, 257)), KERNEL_PROFILE_TAR, KVOLUME_ENGINE, 0,   \
	  1, kernel_tar_open, 0, kernel_stored_slice, 0)                       \
	X(CPIO, "cpio",                                                        \
	  (KM(cpio_newc, 0) KM(cpio_crc, 0) KM(cpio_odc, 0)                    \
		   KM(cpio_binary_le, 0) KM(cpio_binary_be, 0)),               \
	  KERNEL_PROFILE_CPIO, KVOLUME_NONE, 0, 0, kernel_cpio_open, 0,        \
	  kernel_stored_slice, 0)                                              \
	X(ISO, "iso", (KM(iso, 16 * 2048)), KERNEL_PROFILE_ISO, KVOLUME_NONE,  \
	  0, 0, kernel_iso_open, 0, kernel_stored_slice, 0)                    \
	X(XAR, "xar", (KM(xar, 0)), KERNEL_PROFILE_XAR, KVOLUME_NONE, 1, 0,    \
	  kernel_inspect_open, 0, 0, xar_refine)                               \
	X(WIM, "wim", (KM(wim, 0)), KERNEL_PROFILE_WIM, KVOLUME_ENGINE, 0, 0,  \
	  kernel_inspect_open, 0, 0, 0)                                        \
	X(SQUASHFS, "squashfs", (KM(squashfs, 0)), KERNEL_PROFILE_SQUASHFS,    \
	  KVOLUME_NONE, 0, 0, kernel_inspect_open, 0, 0, 0)                    \
	X(DWARFS, "dwarfs", (KM(dwarfs, 0)), KERNEL_PROFILE_DWARFS,            \
	  KVOLUME_NONE, 0, 0, kernel_inspect_open, 0, 0, 0)                    \
	X(XIP, "xip", (), KERNEL_PROFILE_XIP, KVOLUME_NONE, 1, 0,              \
	  kernel_inspect_open, 0, 0, 0)                                        \
	X(APFS, "apfs", (KM(apfs, 0)), KERNEL_PROFILE_APFS, KVOLUME_NONE, 0,   \
	  0, kernel_inspect_open, 0, 0, 0)                                     \
	X(PKG, "pkg", (), KERNEL_PROFILE_PKG, KVOLUME_NONE, 1, 0,              \
	  kernel_inspect_open, 0, 0, 0)

#define KUNWRAP(...) __VA_ARGS__
#define KM(name, offset)                                                       \
	{ kernel_magic_##name, (uint8_t)sizeof(kernel_magic_##name),           \
	  (uint32_t)(offset) },
#define KPROBE_END	 { 0 },
#define KERNEL_MAGIC_MAX 6
#define KPROBES(fmt)	 kernel_magics[KERNEL_FORMAT_##fmt]
#define KPROBE_GROUP(fmt, name, probes, ...)                                   \
	[KERNEL_FORMAT_##fmt] = { KUNWRAP probes KPROBE_END },
#define KROW(fmt, k_name, probes, k_profile, k_volume, k_shell, k_writable,    \
	     k_open, k_password, k_slice, k_refine)                            \
	[KERNEL_FORMAT_##fmt] = { .name = (k_name),                            \
				  .magics = KPROBES(fmt),                      \
				  .profile = (k_profile),                      \
				  .volume = (k_volume),                        \
				  .shell = (k_shell),                          \
				  .writable = (k_writable),                    \
				  .open = (k_open),                            \
				  .open_password = (k_password),               \
				  .slice = (k_slice),                          \
				  .refine = (k_refine) },
static const struct kmagic kernel_magics[][KERNEL_MAGIC_MAX] = {
	KERNEL_FORMAT_ROWS(KPROBE_GROUP)
};
const struct kformat_row kernel_format_rows[] = {
	[KERNEL_FORMAT_UNKNOWN] = { 0 }, KERNEL_FORMAT_ROWS(KROW)
};
const size_t kernel_format_row_count = kcount(kernel_format_rows);
_Static_assert(kcount(kernel_magics) == kcount(kernel_format_rows),
	       "probe groups and rows MUST come from one manifest");

static inline bool kmagic_hit(kslice source, const struct kmagic *probe)
{
	kslice window;

	if (probe->length == 0 || probe->bytes == NULL) {
		return false;
	}
	return (kcut(source, probe->offset, probe->length, &window) &&
		window.ptr[0] == probe->bytes[0] &&
		memcmp(window.ptr, probe->bytes, probe->length) == 0) != 0;
}

kernel_status kernel_sniff_bytes(kslice source, kernel_format *out_format)
{
	if (out_format == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_format = KERNEL_FORMAT_UNKNOWN;
	for (size_t index = 0; index < kcount(kernel_magics); index++) {
		for (const struct kmagic *probe = kernel_magics[index];
		     probe->bytes != NULL; probe++) {
			if (!kmagic_hit(source, probe)) {
				continue;
			}
			const struct kformat_row *row =
				&kernel_format_rows[index];
			*out_format = row->refine != NULL ?
					      row->refine(source) :
					      (kernel_format)index;
			return KERNEL_STATUS_OK;
		}
	}
	return KERNEL_STATUS_UNSUPPORTED;
}

#ifndef KERNEL_HAVE_STDK
kernel_status kernel_inspect_open(struct kernel_context *context)
{
	(void)context;
	return KERNEL_STATUS_UNSUPPORTED;
}

kernel_status kernel_inspect_open_password(struct kernel_context *context,
					   const uint8_t *password,
					   size_t password_length)
{
	(void)password;
	(void)password_length;
	return kernel_inspect_open(context);
}
#endif

kernel_status kernel_name_kind_detect(kernel_slice name,
				      kernel_name_kind *out_kind)
{
	if ((name.ptr == NULL && name.len != 0) || out_kind == NULL) {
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
		     *alias != NULL; alias++) {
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
	if (out == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const char *separator = "";
	kernel_out_text(out, "{\"epoch\":");
	kernel_out_uint(out, KERNEL_ABI_EPOCH, 0);
	kernel_out_text(out, ",\"formats\":[");
	for (size_t index = 1; index < kernel_format_row_count; index++) {
		const char *name = kernel_format_rows[index].name;
		if (name == NULL || name[0] == '\0') {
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
