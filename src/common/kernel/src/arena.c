#include "arena.h"

kernel_status karena_begin(karena *arena, kernel_arena workspace, size_t header,
			   size_t align, void **out_block)
{
	*out_block = nullptr;
	if (align == 0 || (align & (align - 1)) != 0 ||
	    workspace.ptr == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (align < _Alignof(max_align_t)) {
		align = _Alignof(max_align_t);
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

static bool kclaim_end(const karena *arena, size_t size, size_t align,
		       size_t *out_offset, size_t *out_end)
{
	const uintptr_t current = (uintptr_t)arena->base + arena->used;
	const size_t padding =
		(size_t)((align - (current & (uintptr_t)(align - 1))) &
			 (uintptr_t)(align - 1));
	size_t offset = 0;
	size_t end = 0;
	if (kckd_add(&offset, arena->used, padding) ||
	    kckd_add(&end, offset, size)) {
		*out_offset = SIZE_MAX;
		*out_end = SIZE_MAX;
		return false;
	}
	*out_offset = offset;
	*out_end = end;
	return kfit(offset, size, arena->capacity);
}

void *karena_claim(karena *arena, size_t size, size_t align)
{
	if (align == 0 || (align & (align - 1)) != 0) {
		align = _Alignof(max_align_t);
	}
	if (align < _Alignof(max_align_t)) {
		align = _Alignof(max_align_t);
	}
	size_t offset = SIZE_MAX;
	size_t end = SIZE_MAX;
	const bool fits = (arena->base != nullptr &&
			   kclaim_end(arena, size, align, &offset, &end)) != 0;
	if (arena->need < end) {
		arena->need = end;
	}
	if (!fits) {
		return nullptr;
	}
	arena->used = end;
	return arena->base + offset;
}
