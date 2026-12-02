#include "container.h"

kernel_status kernel_context_create(kernel_arena workspace,
				    kernel_context **out_context)
{
	if (out_context == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_context = nullptr;
	void *block = nullptr;
	karena arena;
	const kernel_status status =
		karena_begin(&arena, workspace, sizeof(struct kernel_context),
			     _Alignof(max_align_t), &block);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_context *context = block;
	*context = (kernel_context){ .arena = arena };
	*out_context = context;
	return KERNEL_STATUS_OK;
}

void kernel_context_destroy(kernel_context *context)
{
	(void)context;
}

static kernel_status kernel_open_failed(struct kernel_context *context,
					kernel_status status)
{
	context->entries = nullptr;
	context->payloads = nullptr;
	context->entry_total = 0;
	context->format = KERNEL_FORMAT_UNKNOWN;
	context->route = nullptr;
	return status;
}

static kernel_status kernel_resolve_format(struct kernel_context *context,
					   kernel_format hint,
					   kernel_format *out_format)
{
	kernel_format sniffed = KERNEL_FORMAT_UNKNOWN;
	const bool sniffed_ok =
		kernel_sniff_bytes(kslice_of_context(context), &sniffed) ==
		KERNEL_STATUS_OK;
	if (hint == KERNEL_FORMAT_UNKNOWN) {
		if (!sniffed_ok) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		*out_format = sniffed;
		return KERNEL_STATUS_OK;
	}
	if (sniffed_ok && sniffed != hint &&
	    !(kernel_format_shell(hint) && kernel_format_shell(sniffed))) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	*out_format = hint;
	return KERNEL_STATUS_OK;
}

static kernel_status kernel_open_parsed(struct kernel_context *context,
					kernel_format hint,
					kernel_slice password,
					kernel_format *out_format)
{
	kernel_format format = KERNEL_FORMAT_UNKNOWN;
	const kernel_status status =
		kernel_resolve_format(context, hint, &format);
	*out_format = format;
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const struct kformat_row *route = kernel_format_row(format);
	if (format == KERNEL_FORMAT_UNKNOWN || route == nullptr ||
	    route->open == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	context->format = format;
	context->route = route;
	return route->open(context, password);
}

static kernel_status kernel_open_image(struct kernel_context *context,
				       const kernel_open_request *request,
				       kernel_slice password,
				       kernel_format *out_format)
{
	if (request->source.image.ptr == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (request->source.image.len == 0) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	kernel_context_reset(context);
	context->data = request->source.image.ptr;
	context->size = request->source.image.len;
	return kernel_open_parsed(context, request->hint, password, out_format);
}

static kernel_status ksource_transfer(const kernel_stream *source, uint8_t *dst,
				      uint64_t total, uint8_t *scratch,
				      size_t scratch_capacity,
				      uint64_t *out_total)
{
	uint64_t offset = 0;
	for (;;) {
		const size_t capacity = dst == nullptr ?
						scratch_capacity :
						(size_t)(total - offset);
		if (capacity == 0) {
			break;
		}
		kernel_out window = { dst == nullptr ? scratch : dst + offset,
				      capacity, 0 };
		kernel_status status =
			source->vtable->read(source->user, offset, &window);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (window.used > capacity) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
		if (window.used == 0) {
			if (dst == nullptr) {
				break;
			}
			return KERNEL_STATUS_INVALID_DATA;
		}
		if (offset > UINT64_MAX - window.used) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
		offset += window.used;
	}
	*out_total = offset;
	return KERNEL_STATUS_OK;
}

static kernel_status ksource_measure(const kernel_stream *source,
				     uint64_t *out_total)
{
	uint8_t scratch[65536];
	uint64_t total = 0;
	const kernel_status status = ksource_transfer(
		source, nullptr, 0, scratch, sizeof(scratch), &total);
	*out_total = total;
	return status;
}

static kernel_status kernel_open_stream(struct kernel_context *context,
					const kernel_open_request *request,
					kernel_slice password,
					kernel_format *out_format)
{
	const kernel_stream *source = &request->source.stream;
	if (source->vtable == nullptr || source->vtable->read == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint64_t total = 0;
	const bool sized = (source->vtable->size != nullptr &&
			    source->vtable->size(source->user, &total) ==
				    KERNEL_STATUS_OK) != 0;
	kernel_status status = KERNEL_STATUS_OK;
	if (!sized) {
		status = ksource_measure(source, &total);
	}
	if (status == KERNEL_STATUS_OK && (total == 0 || total > SIZE_MAX)) {
		status = KERNEL_STATUS_INVALID_DATA;
	}
	uint8_t *image = nullptr;
	if (status == KERNEL_STATUS_OK) {
		kernel_context_reset(context);
		image = kernel_bump(context, (size_t)total, &status);
		if (image != nullptr) {
			context->data_prefix = context->arena.used;
			status = ksource_transfer(source, image, total, nullptr,
						  0, &total);
		}
	}
	if (source->vtable->close != nullptr) {
		source->vtable->close(source->user);
	}
	if (status != KERNEL_STATUS_OK) {
		*out_format = KERNEL_FORMAT_UNKNOWN;
		return status;
	}
	context->data = image;
	context->size = (size_t)total;
	return kernel_open_parsed(context, request->hint, password, out_format);
}

static kernel_status kernel_open_set(struct kernel_context *context,
				     const kernel_open_request *request,
				     kernel_slice password,
				     kernel_format *out_format)
{
	const kernel_slice *volumes = request->source.volumes.ptr;
	const size_t count = request->source.volumes.count;
	if (volumes == nullptr || count < 2) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	for (size_t index = 0; index < count; index++) {
		if (volumes[index].ptr == nullptr || volumes[index].len == 0) {
			return KERNEL_STATUS_INVALID_DATA;
		}
	}
	kernel_format format = KERNEL_FORMAT_UNKNOWN;
	(void)kernel_sniff_bytes(volumes[0], &format);
	*out_format = format;
	const struct kformat_row *route = kernel_format_row(format);
	if (route == nullptr || route->volume != KVOLUME_ENGINE ||
	    route->open == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	kernel_context_reset(context);
	context->data = volumes[0].ptr;
	context->size = volumes[0].len;
	context->format = format;
	context->route = route;
	context->volume_tail = volumes + 1;
	context->volume_count = count - 1;
	return kernel_engine_open(context, password);
}

kernel_status kernel_open(struct kernel_context *context,
			  const kernel_open_request *request,
			  kernel_format *out_format)
{
	if (context == nullptr || request == nullptr || out_format == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_format = KERNEL_FORMAT_UNKNOWN;
	if (request->password.ptr == nullptr && request->password.len != 0) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const kernel_slice password = request->password.len != 0 ?
					      request->password :
					      (kernel_slice){ nullptr, 0 };
	kernel_status status = KERNEL_STATUS_INVALID_CALL;
	switch (request->kind) {
	case KERNEL_OPEN_IMAGE:
		status = kernel_open_image(context, request, password,
					   out_format);
		break;
	case KERNEL_OPEN_STREAM:
		status = kernel_open_stream(context, request, password,
					    out_format);
		break;
	case KERNEL_OPEN_VOLUMES:
		status =
			kernel_open_set(context, request, password, out_format);
		break;
	}
	return status == KERNEL_STATUS_OK ? status :
					    kernel_open_failed(context, status);
}

kernel_status kernel_page(const kernel_context *context,
			  kernel_entry_page *page)
{
	if (context == nullptr || page == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (page->first > context->entry_total ||
	    (page->entries == nullptr && page->capacity > 0)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	page->total = context->entry_total;
	const size_t available = context->entry_total - page->first;
	page->count = page->capacity < available ? page->capacity : available;
	const struct kformat_row *route = context->route;
	const bool borrowed = (route != nullptr && route->slice != nullptr &&
			       context->volume_count == 0) != 0;
	kernel_status first_failure = KERNEL_STATUS_OK;
	for (size_t offset = 0; offset < page->count; offset++) {
		const size_t index = page->first + offset;
		const kernel_entry *record = &context->entries[index];
		kernel_entry_view *view = &page->entries[offset];
		view->entry = *record;
		view->payload = (kernel_slice){ nullptr, 0 };
		if (!borrowed || record->kind == KERNEL_ENTRY_DIRECTORY ||
		    kentry_stored(record) != KERNEL_STATUS_OK) {
			continue;
		}
		const kernel_status status =
			route->slice(context, context->payloads[index],
				     record->uncompressed_size, &view->payload);
		if (status != KERNEL_STATUS_OK) {
			view->payload = (kernel_slice){ nullptr, 0 };
			if (first_failure == KERNEL_STATUS_OK) {
				first_failure = status;
			}
		}
	}
	return first_failure;
}

struct kmethod {
	uint16_t id;
	const char *name;
};
static const struct kmethod kernel_methods[] = {
	{ 0, "Store" },	   { 1, "Shrink" },	{ 6, "Imploded" },
	{ 8, "Deflate" },  { 9, "Deflate-64" }, { 12, "Bzip2" },
	{ 14, "LZMA" },	   { 95, "XZ" },	{ 96, "JPEG" },
	{ 97, "WavPack" }, { 98, "PPMd" },	{ 99, "AES" },
};

static const char *kernel_method_lookup(uint16_t method)
{
	for (size_t index = 0; index < kcount(kernel_methods); index++) {
		if (kernel_methods[index].id == method) {
			return kernel_methods[index].name;
		}
	}
	return nullptr;
}

kernel_status kernel_method_name(uint16_t method, kernel_out *out)
{
	if (out == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const char *name = kernel_method_lookup(method);
	if (name != nullptr) {
		kernel_out_text(out, name);
	} else {
		kernel_out_uint(out, method, 0);
	}
	return kernel_out_status(out);
}

size_t kernel_context_workspace_peak(const kernel_context *context)
{
	return context == nullptr ? 0 : context->arena.need;
}
