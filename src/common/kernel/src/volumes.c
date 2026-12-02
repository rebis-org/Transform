#include "volumes.h"
#include "format.h"
#include "primitives.h"
#include "tables.h"

enum kvolume_join {
	KVOLUME_JOIN_SLICE,
	KVOLUME_JOIN_SPANNED_ZIP,
};

typedef struct kscheme_hit {
	const struct kernel_volume_scheme *scheme;
	size_t stem;
	size_t suffix_at;
	kernel_format format;
	size_t ordinal;
	bool terminal;
} kscheme_hit;

static bool trailing_digits(const char *name, size_t end, size_t minimum,
			    size_t *out_start, size_t *out_value)
{
	size_t digits = 0;
	while (digits < end && name[end - 1 - digits] >= '0' &&
	       name[end - 1 - digits] <= '9') {
		digits++;
	}
	if (digits < minimum) {
		return false;
	}
	size_t value = 0;
	for (size_t index = end - digits; index < end; index++) {
		const size_t digit = (size_t)(name[index] - '0');
		size_t scaled = 0;
		if (kckd_mul(&scaled, value, 10) ||
		    kckd_add(&value, scaled, digit)) {
			return false;
		}
	}
	*out_start = end - digits;
	*out_value = value;
	return true;
}

static bool byte_split_format(const char *name, size_t stem,
			      kernel_format *out_format)
{
	for (size_t row = 0; row < kernel_volume_base_count; row++) {
		const size_t width = strlen(kernel_volume_bases[row].base);
		if (stem >= width &&
		    kname_equals(name + stem - width, width,
				 kernel_volume_bases[row].base, width)) {
			*out_format = kernel_volume_bases[row].format;
			return true;
		}
	}
	return false;
}

static bool prefix_precedes(const char *name, size_t limit, const char *prefix,
			    size_t length)
{
	for (size_t at = 0; at + length <= limit; at++) {
		if (kname_equals(name + at, length, prefix, length)) {
			return true;
		}
	}
	return false;
}

static bool scheme_at(const char *name, size_t length, kscheme_hit *out)
{
	for (size_t row = 0; row < kernel_volume_scheme_count; row++) {
		const struct kernel_volume_scheme *scheme =
			&kernel_volume_schemes[row];
		if (scheme->terminal != NULL) {
			const size_t terminal = strlen(scheme->terminal);
			if (kname_suffix(name, length, scheme->terminal,
					 terminal)) {
				*out = (kscheme_hit){ scheme,
						      length - terminal,
						      length - terminal,
						      scheme->format,
						      0,
						      true };
				return true;
			}
		}
		const size_t suffix = strlen(scheme->suffix);
		if (!kname_suffix(name, length, scheme->suffix, suffix)) {
			continue;
		}
		const size_t end = length - suffix;
		size_t start = 0;
		size_t ordinal = 0;
		if (!trailing_digits(name, end, scheme->minimum, &start,
				     &ordinal)) {
			continue;
		}
		const size_t prefix = strlen(scheme->prefix);
		if (start < prefix ||
		    !kname_equals(name + start - prefix, prefix, scheme->prefix,
				  prefix)) {
			continue;
		}
		if (!scheme->byte_split && prefix > 0 &&
		    prefix_precedes(name, start - prefix, scheme->prefix,
				    prefix)) {
			continue;
		}
		const size_t stem = start - prefix;
		kernel_format format = scheme->format;
		if (scheme->byte_split &&
		    !byte_split_format(name, stem, &format)) {
			continue;
		}
		*out = (kscheme_hit){
			scheme, stem, end, format, ordinal, false
		};
		return true;
	}
	return false;
}

static size_t scheme_base(const kscheme_hit *hit, const char *name)
{
	size_t base = hit->stem;
	if (hit->scheme->bare_head) {
		while (base > 0 && name[base - 1] >= '0' &&
		       name[base - 1] <= '9') {
			base--;
		}
	}
	return base;
}

size_t kernel_volume_ordinal(kernel_slice name)
{
	if (name.ptr == NULL || name.len == 0) {
		return 0;
	}
	kscheme_hit hit;
	if (!scheme_at((const char *)(const void *)name.ptr, name.len, &hit)) {
		return 0;
	}
	return hit.terminal ? 0 : hit.ordinal;
}

kernel_status kernel_volume_member_name(kernel_slice name, size_t index,
					kernel_format *out_format,
					kernel_out *out)
{
	if (name.ptr == NULL || name.len == 0 || index == 0 || out == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const char *text = (const char *)(const void *)name.ptr;
	const size_t length = name.len;
	kscheme_hit hit;
	if (!scheme_at(text, length, &hit)) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const struct kernel_volume_scheme *scheme = hit.scheme;
	const size_t base = scheme_base(&hit, text);
	const char *suffix = scheme->bare_head ? text + hit.suffix_at :
						 scheme->suffix;
	const size_t suffix_length = scheme->bare_head ?
					     length - hit.suffix_at :
					     strlen(scheme->suffix);
	kernel_out_put(out, text, base);
	kernel_out_text(out, scheme->prefix);
	if (!(scheme->bare_head && index == 1)) {
		kernel_out_uint(out, index, scheme->width);
	}
	kernel_out_put(out, suffix, suffix_length);
	if (out_format != NULL) {
		*out_format = hit.format;
	}
	return kernel_out_status(out);
}

kernel_status kernel_volume_terminal_name(kernel_slice name, kernel_out *out)
{
	if (name.ptr == NULL || name.len == 0 || out == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const char *text = (const char *)(const void *)name.ptr;
	kscheme_hit hit;
	if (!scheme_at(text, name.len, &hit) || hit.scheme->terminal == NULL) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	kernel_out_put(out, text, hit.stem);
	kernel_out_text(out, hit.scheme->terminal);
	return kernel_out_status(out);
}

kernel_status kernel_volume_set(kernel_slice name, size_t reached,
				bool terminal, kernel_format *out_format)
{
	if (name.ptr == NULL || name.len == 0 || out_format == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	kscheme_hit hit;
	if (!scheme_at((const char *)(const void *)name.ptr, name.len, &hit)) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (hit.scheme->terminal != NULL) {
		if (reached == 0 || !terminal) {
			return KERNEL_STATUS_INVALID_DATA;
		}
	} else if (reached < hit.scheme->run_floor || reached < hit.ordinal) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*out_format = hit.format;
	return KERNEL_STATUS_OK;
}

typedef struct volume_bases {
	const kernel_slice *volumes;
	size_t count;
} volume_bases;

static bool volume_base(void *user, uint16_t disk, size_t *out)
{
	const volume_bases *bases = user;
	if ((size_t)disk >= bases->count) {
		return false;
	}
	size_t total = 0;
	for (size_t index = 0; index < (size_t)disk; index++) {
		if (!kadd(total, bases->volumes[index].len, SIZE_MAX, &total)) {
			return false;
		}
	}
	*out = total;
	return true;
}

static kernel_status volume_join(kernel_format format, enum kvolume_join *out)
{
	const struct kformat_row *row = kernel_format_row(format);
	if (row == NULL || row->volume != KVOLUME_JOIN) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	*out = format == KERNEL_FORMAT_ZIP ? KVOLUME_JOIN_SPANNED_ZIP :
					     KVOLUME_JOIN_SLICE;
	return KERNEL_STATUS_OK;
}

static kernel_status volume_format(kslice head, kernel_format *out_format,
				   bool *out_spanned)
{
	*out_spanned = khas(head, 0, kernel_magic_zip_spanned,
			    sizeof(kernel_magic_zip_spanned));
	if (*out_spanned) {
		*out_format = KERNEL_FORMAT_ZIP;
		return KERNEL_STATUS_OK;
	}
	return kernel_sniff_bytes(head, out_format);
}

kernel_status kernel_volumes_image(kernel_slices volumes, kernel_out *out)
{
	if (out == NULL || volumes.ptr == NULL || volumes.count == 0) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	out->used = 0;
	size_t total = 0;
	for (size_t index = 0; index < volumes.count; index++) {
		if (volumes.ptr[index].ptr == NULL ||
		    volumes.ptr[index].len == 0) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (!kadd(total, volumes.ptr[index].len, SIZE_MAX, &total)) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
	}
	kernel_format format = KERNEL_FORMAT_UNKNOWN;
	bool spanned = false;
	if (volume_format(volumes.ptr[0], &format, &spanned) !=
	    KERNEL_STATUS_OK) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	enum kvolume_join join = KVOLUME_JOIN_SLICE;
	kernel_status status = volume_join(format, &join);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const size_t drop = spanned ? sizeof(kernel_magic_zip_spanned) : 0;
	if (total <= drop) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const size_t required = total - drop;
	if (out->ptr == NULL || out->capacity < required) {
		out->used = required;
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	uint8_t *dst = out->ptr;
	size_t at = 0;
	for (size_t index = 0; index < volumes.count; index++) {
		const kernel_slice part = volumes.ptr[index];

		const size_t skip = index == 0 ? drop : 0;
		memcpy(dst + at, part.ptr + skip, part.len - skip);
		at += part.len - skip;
	}
	out->used = required;
	if (join == KVOLUME_JOIN_SPANNED_ZIP) {
		volume_bases bases = { volumes.ptr, volumes.count };
		size_t joined = required;
		status = kernel_zip_span_join(dst, required, volume_base,
					      (void *)&bases, drop, &joined);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		out->used = joined;
	}
	return KERNEL_STATUS_OK;
}
