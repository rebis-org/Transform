#include "format.h"

static kernel_status kbyte(kcur *cursor, uint8_t *out)
{
	return kcur_le(cursor, out) ? KERNEL_STATUS_OK :
				      KERNEL_STATUS_INVALID_DATA;
}

static kernel_status kskip(kcur *cursor, uint64_t count)
{
	return kcur_skip(cursor, count) ? KERNEL_STATUS_OK :
					  KERNEL_STATUS_INVALID_DATA;
}

static kernel_status k7z_uint(kcur *cursor, uint64_t *out)
{
	uint8_t first = 0;
	if (!kcur_le(cursor, &first)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint64_t value = 0;
	uint8_t mask = 0x80;
	for (unsigned index = 0; index < 8; index++) {
		if ((first & mask) == 0) {
			value |= (uint64_t)(first & (uint8_t)(mask - 1))
				 << (8 * index);
			*out = value;
			return KERNEL_STATUS_OK;
		}
		uint8_t byte = 0;
		if (!kcur_le(cursor, &byte)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		value |= (uint64_t)byte << (8 * index);
		mask >>= 1;
	}
	*out = value;
	return KERNEL_STATUS_OK;
}

static kernel_status k7z_bit(kcur *cursor, uint8_t *byte, uint8_t *mask,
			     bool *out)
{
	kernel_status status = KERNEL_STATUS_OK;
	if (*mask == 0) {
		ktry(kbyte(cursor, byte));
		*mask = 0x80;
	}
	*out = (*byte & *mask) != 0;
	*mask >>= 1;
fail:
	return status;
}

static kernel_status k7z_walk_bits(kcur *cursor, uint64_t count, bool *values,
				   uint64_t *out_set_count)
{
	kernel_status status = KERNEL_STATUS_OK;
	uint8_t byte = 0;
	uint8_t mask = 0;
	uint64_t set_count = 0;
	for (uint64_t index = 0; index < count; index++) {
		bool bit = false;
		ktry(k7z_bit(cursor, &byte, &mask, &bit));
		if (bit) {
			set_count++;
		}
		if (values != NULL) {
			values[index] = bit;
		}
	}
	if (out_set_count != NULL) {
		*out_set_count = set_count;
	}
fail:
	return status;
}

typedef struct k7z_pass {
	klisting list;
	size_t parse_start;
	size_t header_end;
	uint64_t num_files;
	uint64_t num_folders;
	bool *empty_streams;
	size_t empty_stream_count;
	bool *empty_files;
	uint64_t *unpack_sizes;
	size_t unpack_count;
	uint64_t *substream_sizes;
	size_t substream_count;

	bool *folder_encrypted;

	size_t folders_start;
	size_t *substream_folder;
	const uint8_t **names;
	size_t *name_lengths;
	size_t name_count;
	bool names_external;

	kernel_status parse_status;
	size_t file;
	size_t size_index;
	size_t folder_index;
	size_t empty_index;
} k7z_pass;

typedef kernel_status (*k7z_prop_fn)(k7z_pass *scratch, kcur *cursor,
				     uint8_t property);

static kernel_status k7z_each_prop(kcur *cursor, k7z_pass *scratch,
				   k7z_prop_fn fn)
{
	kernel_status status = KERNEL_STATUS_OK;
	uint8_t property = 0;
	ktry(kbyte(cursor, &property));
	while (property != 0x00) {
		ktry(fn(scratch, cursor, property));
		ktry(kbyte(cursor, &property));
	}
fail:
	return status;
}

static void *k7z_alloc(k7z_pass *scratch, size_t size)
{
	return kclaim(&scratch->list, size, 0);
}

static kernel_status k7z_bit_vector(k7z_pass *scratch, kcur *cursor,
				    uint64_t count, bool **out_values,
				    uint64_t *out_set_count)
{
	kernel_status status = KERNEL_STATUS_OK;
	const uint64_t available = (uint64_t)(cursor->s.len - cursor->at);
	if (count / 8 > available ||
	    (count % 8 != 0 && count / 8 == available)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	bool *values = (bool *)k7z_alloc(
		scratch, (size_t)(count == 0 ? 1 : count) * sizeof(bool));
	uint64_t set_count = 0;
	ktry(k7z_walk_bits(cursor, count, scratch->list.fill ? values : NULL,
			   &set_count));
	if (out_set_count != NULL) {
		*out_set_count = set_count;
	}
	*out_values = values;
fail:
	return status;
}

static void k7z_emit(uint8_t *utf8, size_t *used, uint32_t scalar)
{
	if (scalar < 0x80) {
		utf8[(*used)++] = (uint8_t)scalar;
	} else if (scalar < 0x800) {
		utf8[(*used)++] = (uint8_t)(0xC0 | (scalar >> 6));
		utf8[(*used)++] = (uint8_t)(0x80 | (scalar & 0x3F));
	} else if (scalar < 0x10000) {
		utf8[(*used)++] = (uint8_t)(0xE0 | (scalar >> 12));
		utf8[(*used)++] = (uint8_t)(0x80 | ((scalar >> 6) & 0x3F));
		utf8[(*used)++] = (uint8_t)(0x80 | (scalar & 0x3F));
	} else {
		utf8[(*used)++] = (uint8_t)(0xF0 | (scalar >> 18));
		utf8[(*used)++] = (uint8_t)(0x80 | ((scalar >> 12) & 0x3F));
		utf8[(*used)++] = (uint8_t)(0x80 | ((scalar >> 6) & 0x3F));
		utf8[(*used)++] = (uint8_t)(0x80 | (scalar & 0x3F));
	}
}

static kernel_status k7z_name_decode(k7z_pass *scratch, const uint8_t *units,
				     size_t unit_count,
				     const uint8_t **out_bytes,
				     size_t *out_length)
{
	uint8_t *utf8 = kclaim(&scratch->list, (unit_count * 2) + 1, 0);
	if (!scratch->list.fill) {
		*out_bytes = NULL;
		*out_length = 0;
		return KERNEL_STATUS_OK;
	}
	if (utf8 == NULL) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	size_t used = 0;
	size_t index = 0;
	while (index + 1 < unit_count) {
		if (units[index + 1] == 0 && units[index] < 0x80) {
			while (index + 1 < unit_count &&
			       units[index + 1] == 0 && units[index] < 0x80) {
				utf8[used++] = units[index];
				index += 2;
			}
			continue;
		}
		const uint16_t code_unit = kload16le(&units[index]);
		index += 2;
		uint32_t scalar = code_unit;
		if (code_unit >= 0xD800 && code_unit < 0xDC00 &&
		    index + 1 < unit_count) {
			const uint16_t low = kload16le(&units[index]);
			if (low >= 0xDC00 && low < 0xE000) {
				index += 2;
				scalar = 0x10000U +
					 (((uint32_t)code_unit - 0xD800U) *
					  0x400U) +
					 ((uint32_t)low - 0xDC00U);
			}
		}
		k7z_emit(utf8, &used, scalar);
	}
	utf8[used] = 0;
	*out_bytes = utf8;
	*out_length = used;
	return KERNEL_STATUS_OK;
}

static kernel_status k7z_skip_prop(kcur *cursor)
{
	kernel_status status = KERNEL_STATUS_OK;
	uint64_t size = 0;
	ktry(k7z_uint(cursor, &size));
	status = kskip(cursor, size);
fail:
	return status;
}

static kernel_status k7z_skip_crcs(kcur *cursor, uint64_t count)
{
	kernel_status status = KERNEL_STATUS_OK;
	uint8_t all_defined = 0;
	ktry(kbyte(cursor, &all_defined));
	uint64_t defined = count;
	if (all_defined == 0) {
		ktry(k7z_walk_bits(cursor, count, NULL, &defined));
	}
	if (defined > UINT64_MAX / 4) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	status = kskip(cursor, defined * 4);
fail:
	return status;
}

static bool k7z_coder_is_aes(kslice id)
{
	static const uint8_t aes[] = { 0x06, 0xF1, 0x07, 0x01 };
	if (id.len != sizeof(aes)) {
		return false;
	}
	return memcmp(id.ptr, aes, sizeof(aes)) == 0;
}

#define K7Z_MAX_FOLDER_OUTPUTS 1024

static kernel_status k7z_read_folder(kcur *cursor, bool *out_encrypted,
				     uint32_t *out_outputs,
				     uint32_t *out_free_output)
{
	kernel_status status = KERNEL_STATUS_OK;
	uint64_t num_coders = 0;
	*out_encrypted = false;
	*out_outputs = 0;
	*out_free_output = 0;
	ktry(k7z_uint(cursor, &num_coders));
	uint64_t total_in = 0;
	uint64_t total_out = 0;
	for (uint64_t index = 0; index < num_coders; index++) {
		uint8_t flags = 0;
		ktry(kbyte(cursor, &flags));
		const uint64_t id_size = flags & 0x0F;
		if (id_size > 0) {
			kslice id;
			if (!kcut(cursor->s, cursor->at, (size_t)id_size,
				  &id)) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			if (k7z_coder_is_aes(id)) {
				*out_encrypted = true;
			}
			ktry(kskip(cursor, id_size));
		}
		if ((flags & 0x10) != 0) {
			uint64_t in_streams = 0;
			uint64_t out_streams = 0;
			ktry(k7z_uint(cursor, &in_streams));
			ktry(k7z_uint(cursor, &out_streams));
			if (total_in > UINT64_MAX - in_streams ||
			    total_out > UINT64_MAX - out_streams) {
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			total_in += in_streams;
			total_out += out_streams;
		} else {
			total_in++;
			total_out++;
		}
		if ((flags & 0x20) != 0) {
			uint64_t properties_size = 0;
			ktry(k7z_uint(cursor, &properties_size));
			ktry(kskip(cursor, properties_size));
		}
	}
	if (total_out < 1 || total_out - 1 > total_in) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (total_out > K7Z_MAX_FOLDER_OUTPUTS) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const uint64_t bind_pairs = total_out - 1;
	uint64_t out_index_sum = 0;
	for (uint64_t index = 0; index < bind_pairs; index++) {
		uint64_t in_index = 0;
		uint64_t out_index = 0;
		ktry(k7z_uint(cursor, &in_index));
		ktry(k7z_uint(cursor, &out_index));
		if (in_index >= total_in || out_index >= total_out) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		out_index_sum += out_index;
	}

	const uint64_t expected_sum = total_out * (total_out - 1) / 2;
	if (out_index_sum > expected_sum) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	const uint64_t free_output = expected_sum - out_index_sum;
	if (free_output >= total_out) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*out_outputs = (uint32_t)total_out;
	*out_free_output = (uint32_t)free_output;
	const uint64_t packed_streams = total_in - bind_pairs;
	if (packed_streams != 1) {
		for (uint64_t index = 0; index < packed_streams; index++) {
			uint64_t ignored = 0;
			ktry(k7z_uint(cursor, &ignored));
		}
	}
fail:
	return status;
}

static kernel_status k7z_parse_substreams(k7z_pass *scratch, kcur *cursor)
{
	kernel_status status = KERNEL_STATUS_OK;
	const uint64_t num_folders = scratch->num_folders;
	if (num_folders > (uint64_t)(cursor->s.len - cursor->at)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint64_t *counts = NULL;
	size_t counts_count = 0;
	uint64_t *partials = NULL;
	size_t partials_count = 0;
	uint64_t count_total = 0;
	uint64_t partial_total = 0;
	bool have_counts = false;
	uint8_t property = 0;
	ktry(kbyte(cursor, &property));
	while (property != 0x00) {
		switch (property) {
		case 0x0D: {
			const size_t folder_count = (size_t)num_folders;
			counts = (uint64_t *)k7z_alloc(
				scratch,
				(folder_count == 0 ? 1 : folder_count) *
					sizeof(uint64_t));
			if (scratch->list.fill && counts == NULL) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
			counts_count = folder_count;
			count_total = 0;
			partial_total = 0;
			for (size_t index = 0; index < counts_count; index++) {
				uint64_t value = 0;
				ktry(k7z_uint(cursor, &value));
				if (scratch->list.fill) {
					counts[index] = value;
				}
				if (count_total > UINT64_MAX - value) {
					return KERNEL_STATUS_RESOURCE_LIMIT;
				}
				count_total += value;
				if (value > 0) {
					if (partial_total >
					    UINT64_MAX - (value - 1)) {
						return KERNEL_STATUS_RESOURCE_LIMIT;
					}
					partial_total += value - 1;
				}
			}
			have_counts = true;
		} break;
		case 0x09: {
			const uint64_t total = have_counts ? partial_total : 0;
			if (total > (uint64_t)(SIZE_MAX / sizeof(uint64_t))) {
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			partials = (uint64_t *)k7z_alloc(
				scratch, (size_t)total * sizeof(uint64_t));
			if (scratch->list.fill && partials == NULL) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
			partials_count = (size_t)total;
			for (size_t index = 0; index < partials_count;
			     index++) {
				uint64_t value = 0;
				ktry(k7z_uint(cursor, &value));
				if (scratch->list.fill) {
					partials[index] = value;
				}
			}
			break;
		}
		case 0x0A:
			ktry(k7z_skip_crcs(cursor, have_counts ? count_total :
								 num_folders));
			break;
		default:
			ktry(k7z_skip_prop(cursor));
		}
		ktry(kbyte(cursor, &property));
	}
	const size_t total_folders = have_counts ? counts_count :
						   (size_t)num_folders;
	const uint64_t substream_total = have_counts ? count_total :
						       num_folders;
	if (substream_total > (uint64_t)(SIZE_MAX / sizeof(uint64_t))) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	uint64_t *sizes = (uint64_t *)k7z_alloc(
		scratch, (size_t)(substream_total == 0 ? 1 : substream_total) *
				 sizeof(uint64_t));
	if (substream_total > (uint64_t)(SIZE_MAX / sizeof(size_t))) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	size_t *folders = (size_t *)k7z_alloc(
		scratch, (size_t)(substream_total == 0 ? 1 : substream_total) *
				 sizeof(size_t));
	if (!scratch->list.fill) {
		scratch->substream_count = (size_t)substream_total;
		return KERNEL_STATUS_OK;
	}
	if (folders == NULL) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	scratch->substream_folder = folders;
	size_t partial_index = 0;
	size_t emitted = 0;
	for (size_t folder = 0; folder < total_folders; folder++) {
		const uint64_t sub_count = have_counts ? counts[folder] : 1;
		const bool folder_known = folder < scratch->unpack_count;
		const uint64_t folder_size =
			folder_known ? scratch->unpack_sizes[folder] : 0;
		uint64_t known_total = 0;
		const uint64_t missing = sub_count > 0 ? sub_count - 1 : 0;
		const size_t available_partials =
			partials_count - partial_index;
		const size_t known_partials = (uint64_t)available_partials <
							      missing ?
						      available_partials :
						      (size_t)missing;
		for (size_t index = 0; index < known_partials; index++) {
			const uint64_t partial =
				partials[partial_index + index];
			if (known_total > UINT64_MAX - partial) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			known_total += partial;
		}
		const bool have_remainder =
			(sub_count > (uint64_t)known_partials &&
			 folder_known) != 0;
		if (have_remainder && known_total > folder_size) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		for (size_t index = 0; index < known_partials; index++) {
			sizes[emitted + index] =
				partials[partial_index + index];
		}
		size_t collected = known_partials;
		if (have_remainder) {
			sizes[emitted + collected] = folder_size - known_total;
			collected++;
		}
		for (size_t index = 0; index < collected; index++) {
			folders[emitted + index] = folder;
		}
		partial_index += known_partials;
		emitted += collected;
	}
	scratch->substream_sizes = sizes;
	scratch->substream_count = emitted;
fail:
	return status;
}

static kernel_status k7z_unpack_prop(k7z_pass *scratch, kcur *cursor,
				     uint8_t property)
{
	kernel_status status = KERNEL_STATUS_OK;
	switch (property) {
	case 0x0B: {
		uint64_t num_folders = 0;
		uint64_t external = 0;
		ktry(k7z_uint(cursor, &num_folders));
		ktry(k7z_uint(cursor, &external));
		scratch->num_folders = num_folders;
		if (external == 0) {
			if (num_folders > (uint64_t)(SIZE_MAX / sizeof(bool))) {
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			const size_t folder_count = (size_t)num_folders;
			scratch->folders_start = cursor->at;
			bool *encrypted = (bool *)k7z_alloc(
				scratch,
				(folder_count == 0 ? 1 : folder_count) *
					sizeof(bool));
			if (scratch->list.fill && encrypted == NULL) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
			scratch->folder_encrypted = encrypted;
			for (size_t index = 0; index < folder_count; index++) {
				bool value = false;
				uint32_t stream_count = 0;
				uint32_t free_output = 0;
				ktry(k7z_read_folder(cursor, &value,
						     &stream_count,
						     &free_output));
				if (scratch->list.fill) {
					encrypted[index] = value;
				}
			}
		} else {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		return KERNEL_STATUS_OK;
	}
	case 0x0C: {
		const size_t folder_count = (size_t)scratch->num_folders;
		if (folder_count > 0 && scratch->folders_start == 0) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		scratch->unpack_sizes = (uint64_t *)k7z_alloc(
			scratch, (folder_count == 0 ? 1 : folder_count) *
					 sizeof(uint64_t));
		scratch->unpack_count = folder_count;
		if (scratch->list.fill && scratch->unpack_sizes == NULL) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		kcur folders = kcur_at(cursor->s, scratch->folders_start);
		for (size_t folder = 0; folder < folder_count; folder++) {
			bool encrypted = false;
			uint32_t outputs = 0;
			uint32_t free_output = 0;
			ktry(k7z_read_folder(&folders, &encrypted, &outputs,
					     &free_output));
			if (outputs == 0 || free_output >= outputs) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			for (uint32_t stream = 0; stream < outputs; stream++) {
				uint64_t value = 0;
				ktry(k7z_uint(cursor, &value));
				if (stream == free_output &&
				    scratch->list.fill) {
					scratch->unpack_sizes[folder] = value;
				}
			}
		}
		return KERNEL_STATUS_OK;
	}
	default:
		return k7z_skip_prop(cursor);
	}
fail:
	return status;
}

static kernel_status k7z_skip_digests(kcur *cursor, uint64_t num_streams)
{
	kernel_status status = KERNEL_STATUS_OK;
	uint8_t sub = 0;
	ktry(kbyte(cursor, &sub));
	while (sub != 0x00) {
		if (sub == 0x09) {
			for (uint64_t index = 0; index < num_streams; index++) {
				uint64_t ignored = 0;
				ktry(k7z_uint(cursor, &ignored));
			}
		} else {
			ktry(k7z_skip_prop(cursor));
		}
		ktry(kbyte(cursor, &sub));
	}
fail:
	return status;
}

static kernel_status k7z_streams_prop(k7z_pass *scratch, kcur *cursor,
				      uint8_t property)
{
	kernel_status status = KERNEL_STATUS_OK;
	switch (property) {
	case 0x06: {
		uint64_t ignored = 0;
		uint64_t num_streams = 0;
		ktry(k7z_uint(cursor, &ignored));
		ktry(k7z_uint(cursor, &num_streams));
		return k7z_skip_digests(cursor, num_streams);
	}
	case 0x07:
		return k7z_each_prop(cursor, scratch, k7z_unpack_prop);
	case 0x08:
		return k7z_parse_substreams(scratch, cursor);
	default:
		return k7z_skip_prop(cursor);
	}
fail:
	return status;
}

static kernel_status k7z_parse_names(k7z_pass *scratch, kcur *cursor,
				     size_t property_end)
{
	kernel_status status = KERNEL_STATUS_OK;
	if (cursor->at >= property_end) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint8_t external = 0;
	ktry(kbyte(cursor, &external));
	if (external != 0) {
		scratch->names_external = true;
		uint64_t ignored = 0;
		ktry(k7z_uint(cursor, &ignored));
		return KERNEL_STATUS_OK;
	}
	size_t capacity_names = (property_end - cursor->at) / 2;
	if (capacity_names > scratch->num_files) {
		capacity_names = (size_t)scratch->num_files;
	}
	if (capacity_names > SIZE_MAX / sizeof(uint8_t *) ||
	    capacity_names > SIZE_MAX / sizeof(size_t)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	scratch->names = (const uint8_t **)k7z_alloc(
		scratch,
		(capacity_names == 0 ? 1 : capacity_names) * sizeof(uint8_t *));
	scratch->name_lengths = (size_t *)k7z_alloc(
		scratch,
		(capacity_names == 0 ? 1 : capacity_names) * sizeof(size_t));
	scratch->name_count = capacity_names;
	for (size_t index = 0; index < capacity_names; index++) {
		const size_t unit_start = cursor->at;
		bool terminated = false;
		while (cursor->at + 1 < property_end) {
			uint16_t pair = 0;
			if (!kcur_le(cursor, &pair)) {
				return KERNEL_STATUS_INVALID_DATA;
			}
			if (pair == 0) {
				terminated = true;
				break;
			}
		}
		size_t unit_bytes = cursor->at - unit_start;
		if (terminated && unit_bytes >= 2) {
			unit_bytes -= 2;
		}
		const uint8_t *bytes = NULL;
		size_t length = 0;
		ktry(k7z_name_decode(scratch, cursor->s.ptr + unit_start,
				     unit_bytes, &bytes, &length));
		if (scratch->list.fill) {
			scratch->names[index] = bytes;
			scratch->name_lengths[index] = length;
		}
	}
fail:
	return status;
}

static kernel_status k7z_parse_files(k7z_pass *scratch, kcur *cursor)
{
	kernel_status status = KERNEL_STATUS_OK;
	ktry(k7z_uint(cursor, &scratch->num_files));
	uint8_t property = 0;
	ktry(kbyte(cursor, &property));
	while (property != 0x00) {
		uint64_t size = 0;
		ktry(k7z_uint(cursor, &size));
		const size_t start = cursor->at;
		if (size > (uint64_t)(cursor->s.len - start)) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		const size_t property_end = start + (size_t)size;
		switch (property) {
		case 0x0E: {
			uint64_t empty_count = 0;
			ktry(k7z_bit_vector(scratch, cursor, scratch->num_files,
					    &scratch->empty_streams,
					    &empty_count));
			if (empty_count > (uint64_t)SIZE_MAX) {
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			scratch->empty_stream_count = (size_t)empty_count;
		} break;
		case 0x0F:
			ktry(k7z_bit_vector(scratch, cursor,
					    scratch->empty_stream_count,
					    &scratch->empty_files, NULL));
			break;
		case 0x10: {
			bool *ignored = NULL;
			ktry(k7z_bit_vector(scratch, cursor,
					    scratch->empty_stream_count,
					    &ignored, NULL));
		} break;
		case 0x11:
			ktry(k7z_parse_names(scratch, cursor, property_end));
			break;
		default:
			break;
		}
		if (property_end < cursor->at) {
			return KERNEL_STATUS_INVALID_DATA;
		}
		cursor->at = property_end;
		ktry(kbyte(cursor, &property));
	}
fail:
	return status;
}

static kernel_status k7z_drop_prop(k7z_pass *scratch, kcur *cursor,
				   uint8_t property)
{
	(void)scratch;
	(void)property;
	return k7z_skip_prop(cursor);
}

static kernel_status k7z_skip_props(kcur *cursor, k7z_pass *scratch)
{
	return k7z_each_prop(cursor, scratch, k7z_drop_prop);
}

static kernel_status k7z_top_prop(k7z_pass *scratch, kcur *cursor,
				  uint8_t property)
{
	switch (property) {
	case 0x02:
		return k7z_skip_props(cursor, scratch);
	case 0x03:
		return KERNEL_STATUS_UNSUPPORTED;
	case 0x04:
		return k7z_each_prop(cursor, scratch, k7z_streams_prop);
	case 0x05:
		return k7z_parse_files(scratch, cursor);
	default:
		return k7z_skip_prop(cursor);
	}
}

static void k7z_reset(k7z_pass *pass)
{
	const klisting list = pass->list;
	const size_t parse_start = pass->parse_start;
	const size_t header_end = pass->header_end;
	memset(pass, 0, sizeof(*pass));
	pass->list = list;
	pass->parse_start = parse_start;
	pass->header_end = header_end;
}

static kernel_status k7z_run(k7z_pass *pass)
{
	kcur cursor =
		kcur_at((kslice){ pass->list.context->data, pass->header_end },
			pass->parse_start);
	k7z_reset(pass);
	return k7z_each_prop(&cursor, pass, k7z_top_prop);
}

static kernel_status sevenzip_start(struct kernel_context *context,
				    size_t *parse_start, size_t *header_end,
				    bool *encoded)
{
	const kslice source = kslice_of_context(context);
	if (!khas(source, 0, kernel_magic_sevenzip,
		  sizeof(kernel_magic_sevenzip)) ||
	    context->size < 32) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	uint64_t next_offset = 0;
	uint64_t next_size = 0;
	size_t next_at = 0;
	size_t next_length = 0;
	if (!kle(source, 12, &next_offset) || !kle(source, 20, &next_size) ||
	    !ksize_from(next_offset, &next_at) ||
	    !ksize_from(next_size, &next_length)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	size_t start = 0;
	size_t end = 0;
	if (!kadd(32, next_at, context->size, &start) ||
	    !kadd(start, next_length, context->size, &end)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*parse_start = start;
	*header_end = end;
	*encoded = false;
	if (next_size == 0) {
		return KERNEL_STATUS_OK;
	}
	kslice first;
	if (!kcut(source, start, 1, &first)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*encoded = first.ptr[0] == 0x17;
	if (!*encoded && first.ptr[0] == 0x01) {
		*parse_start = start + 1;
	}
	return KERNEL_STATUS_OK;
}

static void k7z_entry_facts(k7z_pass *pass, size_t file,
			    kernel_entry_kind *out_kind, uint64_t *out_size,
			    bool *out_size_known, bool *out_encrypted,
			    size_t *size_index, size_t *folder_index,
			    size_t *empty_index)
{
	const bool empty = (bool)(pass->empty_streams != NULL &&
				  pass->empty_streams[file]);
	*out_kind = KERNEL_ENTRY_FILE;
	*out_size = 0;
	*out_size_known = true;
	*out_encrypted = false;
	if (empty) {
		const bool file_kind = (bool)(pass->empty_files != NULL &&
					      pass->empty_files[*empty_index]);
		(*empty_index)++;
		*out_kind = file_kind ? KERNEL_ENTRY_FILE :
					KERNEL_ENTRY_DIRECTORY;
		*out_size_known = file_kind;
		return;
	}
	if (*size_index < pass->substream_count) {
		const size_t index = (*size_index)++;
		*out_size = pass->substream_sizes[index];
		if (pass->substream_folder != NULL &&
		    index < pass->substream_count) {
			const size_t folder = pass->substream_folder[index];
			if (pass->folder_encrypted != NULL &&
			    (uint64_t)folder < pass->num_folders) {
				*out_encrypted = pass->folder_encrypted[folder];
			}
		}
		return;
	}
	if (*folder_index < pass->unpack_count) {
		const size_t folder = (*folder_index)++;
		*out_size = pass->unpack_sizes[folder];
		if (pass->folder_encrypted != NULL &&
		    (uint64_t)folder < pass->num_folders) {
			*out_encrypted = pass->folder_encrypted[folder];
		}
		return;
	}
	*out_size_known = false;
}

static kernel_status sevenzip_emit(k7z_pass *pass)
{
	if (!pass->list.fill) {
		pass->file++;
		return klist_emit(&pass->list,
				  &(struct kentry){ .size_known = true }, NULL);
	}
	const size_t file = pass->file++;
	kernel_entry_kind kind = KERNEL_ENTRY_FILE;
	uint64_t size = 0;
	bool size_known = true;
	bool encrypted = false;
	k7z_entry_facts(pass, file, &kind, &size, &size_known, &encrypted,
			&pass->size_index, &pass->folder_index,
			&pass->empty_index);
	const size_t name_length = pass->name_lengths[file];
	if (name_length > 0 && pass->names[file][name_length - 1] == '/') {
		kind = KERNEL_ENTRY_DIRECTORY;
	}
	return klist_emit(&pass->list,
			  &(struct kentry){
				  .name = { pass->names[file], name_length },
				  .size = size,
				  .kind = kind,
				  .size_known = size_known,
				  .encrypted = encrypted,
			  },
			  NULL);
}

static void sevenzip_reset(void *state)
{
	k7z_pass *pass = state;
	pass->parse_status = k7z_run(pass);
	pass->file = 0;
	pass->size_index = 0;
	pass->folder_index = 0;
	pass->empty_index = 0;
	if (pass->parse_status != KERNEL_STATUS_OK) {
		return;
	}
	if (pass->name_count == 0) {
		if (pass->num_files != 0) {
			pass->parse_status = KERNEL_STATUS_INVALID_DATA;
		}
		return;
	}
	if (pass->names_external) {
		pass->parse_status = KERNEL_STATUS_UNSUPPORTED;
		return;
	}
	if (pass->name_count != (size_t)pass->num_files) {
		pass->parse_status = KERNEL_STATUS_INVALID_DATA;
	}
}

static kernel_status sevenzip_step(void *state, bool *out_done)
{
	k7z_pass *pass = state;
	if (pass->parse_status != KERNEL_STATUS_OK) {
		return pass->parse_status;
	}
	if (pass->file >= pass->name_count) {
		*out_done = true;
		return KERNEL_STATUS_OK;
	}
	return sevenzip_emit(pass);
}

static kernel_status sevenzip_open(struct kernel_context *context,
				   const uint8_t *password,
				   size_t password_length)
{
	size_t parse_start = 0;
	size_t header_end = 0;
	bool encoded = false;
	kernel_status status =
		sevenzip_start(context, &parse_start, &header_end, &encoded);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (encoded) {
		return kernel_inspect_open_password(context, password,
						    password_length);
	}
	k7z_pass pass = {
		.list = { .context = context },
		.parse_start = parse_start,
		.header_end = header_end,
	};
	const kwalk walk = { .list = &pass.list,
			     .state = &pass,
			     .reset = sevenzip_reset,
			     .step = sevenzip_step };
	return kernel_listing(context, walk);
}

kernel_status kernel_sevenzip_open(struct kernel_context *context)
{
	return sevenzip_open(context, NULL, 0);
}

kernel_status kernel_sevenzip_open_with_password(struct kernel_context *context,
						 const uint8_t *password,
						 size_t password_length)
{
	return sevenzip_open(context, password, password_length);
}
