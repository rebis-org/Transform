#include "primitives.h"

kernel_status karena_begin(karena *arena, kernel_arena workspace, size_t header,
			   size_t align, void **out_block)
{
	*out_block = NULL;
	if (align == 0 || (align & (align - 1)) != 0 || workspace.ptr == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}

	const size_t slack =
		(align - ((uintptr_t)workspace.ptr & (align - 1))) &
		(align - 1);
	if (workspace.capacity < slack || workspace.capacity - slack < header) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	*arena = (karena){
		.base = workspace.ptr + slack,
		.capacity = workspace.capacity - slack,
		.used = header,
		.sealed = header,
		.need = header,
	};
	*out_block = arena->base;
	return KERNEL_STATUS_OK;
}

static bool kclaim_end(size_t used, size_t size, size_t align, size_t capacity,
		       size_t *out_offset, size_t *out_end)
{
	const size_t offset = kalign_up(used, align);
	if (offset == SIZE_MAX || size > SIZE_MAX - offset) {
		*out_offset = SIZE_MAX;
		*out_end = SIZE_MAX;
		return false;
	}
	*out_offset = offset;
	*out_end = offset + size;
	return kfit(offset, size, capacity);
}

void *karena_claim(karena *arena, size_t size, size_t align)
{
	if (align < _Alignof(max_align_t) || (align & (align - 1)) != 0) {
		align = _Alignof(max_align_t);
	}
	size_t offset = SIZE_MAX;
	size_t end = SIZE_MAX;
	const bool fits = (arena->base != NULL &&
			   kclaim_end(arena->used, size, align, arena->capacity,
				      &offset, &end)) != 0;
	if (arena->need < end) {
		arena->need = end;
	}
	if (!fits) {
		return NULL;
	}
	arena->used = end;
	return arena->base + offset;
}
