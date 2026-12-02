#ifndef SUBSTRATE_ATOMIC_H
#define SUBSTRATE_ATOMIC_H
#include <stdint.h>

int32_t substrate_thread_count_adjust(int32_t delta);
int32_t substrate_thread_count_read(void);

#endif
