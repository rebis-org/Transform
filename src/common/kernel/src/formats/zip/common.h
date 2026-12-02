#ifndef KERNEL_ZIP_COMMON_H
#define KERNEL_ZIP_COMMON_H
#include "format.h"

#define ZIP_ZIP64_LOCATOR_SIZE ((size_t)20)
#define ZIP_ZIP64_RECORD_SIZE  ((size_t)56)
#define ZIP_EOCD_SIZE	       ((size_t)22)
#define ZIP_CENTRAL_HEADER     ((size_t)46)
#define ZIP_EXTRA_ZIP64	       0x0001U

typedef struct zip_directory {
	size_t record_offset;
	uint64_t total_entry_count;
	uint64_t directory_size;
	uint64_t directory_offset;
} zip_directory;

struct zip64_fields {
	uint64_t uncompressed;
	uint64_t compressed;
	uint64_t local;
	uint64_t disk;
	size_t local_at;
	size_t disk_at;
};

extern const uint8_t zip_central_magic[4];
extern const uint8_t zip_locator_magic[4];
extern const uint8_t zip_record_magic[4];

kernel_status zip_locate_eocd(kslice source, zip_directory *out);
kernel_status zip_extra_find(kslice source, size_t start, size_t end,
			     uint16_t field, kslice *out, bool *found);
kernel_status zip64_read(kslice extra, bool wide_uncompressed,
			 bool wide_compressed, bool wide_local, bool wide_disk,
			 struct zip64_fields *out);
#endif
