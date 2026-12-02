#ifndef KERNEL_VOLUMES_H
#define KERNEL_VOLUMES_H

#include "format.h"

typedef bool (*kernel_volume_base_fn)(void *user, uint16_t disk, size_t *out);
kernel_status kernel_zip_span_join(uint8_t *image, size_t size,
				   kernel_volume_base_fn base_of, void *user,
				   size_t drop, size_t *size_io);
#endif
