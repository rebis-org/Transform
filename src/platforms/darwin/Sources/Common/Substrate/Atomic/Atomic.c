#include "include/Atomic.h"
#include <stdatomic.h>

_Static_assert(sizeof(_Atomic(int32_t)) == sizeof(int),
	       "int32_t must have the width ATOMIC_INT_LOCK_FREE describes");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2,
	       "the signal handler requires a lock-free atomic");

static _Atomic(int32_t) substrate_thread_count = 1;

int32_t substrate_thread_count_adjust(int32_t delta)
{
	return atomic_fetch_add_explicit(&substrate_thread_count, delta,
					 memory_order_relaxed);
}

int32_t substrate_thread_count_read(void)
{
	return atomic_load_explicit(&substrate_thread_count,
				    memory_order_relaxed);
}
