#ifndef KERNEL_ARENA_H
#define KERNEL_ARENA_H

#include "base.h"

static inline size_t karena_round(size_t length)
{
	return kalign_up(length, _Alignof(max_align_t));
}

typedef struct karena {
	uint8_t *base;
	size_t capacity;
	size_t used;
	size_t sealed;
	size_t need;
} karena;

typedef size_t karena_mark;

static inline karena_mark karena_mark_here(const karena *arena)
{
	return arena->used;
}

static inline void karena_rewind(karena *arena, karena_mark mark)
{
	arena->used = mark;
}

static inline void karena_commit(karena *arena)
{
	arena->sealed = arena->used;
	if (arena->need < arena->used) {
		arena->need = arena->used;
	}
}

static inline void karena_reclaim(karena *arena, karena_mark mark)
{
	arena->used = mark;
	arena->sealed = mark;
}

KERNEL_NODISCARD
kernel_status karena_begin(karena *arena, kernel_arena workspace, size_t header,
			   size_t align, void **out_block);
void *karena_claim(karena *arena, size_t size, size_t align);

#endif
