#ifndef KERNEL_FORMAT_H
#define KERNEL_FORMAT_H

#include "arena.h"
#include "bytes.h"
#include "tables.h"

struct kformat_row;

struct kernel_context {
	karena arena;
	size_t data_prefix;
	const uint8_t *data;
	size_t size;
	kernel_entry *entries;
	uint64_t *payloads;
	size_t entry_total;
	const struct kformat_row *route;
	const kernel_slice *volume_tail;
	size_t volume_count;
	kernel_format format;
	uint8_t empty;
};

static inline kslice kslice_of_context(const struct kernel_context *context)
{
	return (kslice){ context->data, context->size };
}

static inline const uint8_t *kernel_absent(const struct kernel_context *context)
{
	return &context->empty;
}

static inline void kernel_context_reset(struct kernel_context *context)
{
	const size_t header = sizeof(*context);
	uint8_t *base = context->arena.base;
	const size_t capacity = context->arena.capacity;
	*context = (struct kernel_context){
		.data_prefix = header,
		.arena = { .base = base,
			   .capacity = capacity,
			   .used = header,
			   .sealed = header,
			   .need = header },
	};
}

static inline void kernel_seal(struct kernel_context *context)
{
	karena_commit(&context->arena);
}

static inline void *kernel_bump(struct kernel_context *context, size_t length,
				kernel_status *status)
{
	void *block =
		karena_claim(&context->arena, length, _Alignof(max_align_t));
	*status = block == nullptr ? KERNEL_STATUS_INSUFFICIENT_CAPACITY :
				     KERNEL_STATUS_OK;
	return block;
}

KERNEL_NODISCARD
kernel_status kernel_reserve(struct kernel_context *context, size_t count,
			     size_t extra);
KERNEL_NODISCARD
kernel_status kernel_dup(struct kernel_context *context, kernel_slice source,
			 kernel_slice *out);

typedef struct klisting {
	struct kernel_context *context;
	bool fill;
	size_t used;
	size_t extra;
} klisting;

static inline void kbook(size_t *budget, size_t length)
{
	*budget = ksat_add(*budget, karena_round(length));
}

static inline void klist_need(klisting *list, size_t bytes)
{
	if (!list->fill) {
		kbook(&list->extra, bytes);
	}
}

void *kclaim(klisting *list, size_t size, size_t align);

KERNEL_NODISCARD
kernel_status kstage(klisting *list, const kslice *parts, size_t count,
		     size_t length, const uint8_t **out);

struct kentry {
	kernel_entry e;
	kslice parent;
	uint64_t payload;
	bool staged;
};

KERNEL_NODISCARD
kernel_status klist_emit(klisting *list, const struct kentry *entry,
			 kernel_entry **out_record);

typedef struct kwalk {
	klisting *list;
	void *state;
	void (*reset)(void *state);
	kernel_status (*step)(void *state, bool *out_done);
} kwalk;

KERNEL_NODISCARD
kernel_status kernel_listing(struct kernel_context *context, kwalk walk);

static inline kernel_status
kernel_walk(struct kernel_context *context, klisting *list, void *state,
	    void (*reset)(void *state),
	    kernel_status (*step)(void *state, bool *out_done))
{
	const kwalk walk = { list, state, reset, step };
	return kernel_listing(context, walk);
}

static inline kernel_status kentry_payload(const kernel_entry *entry)
{
	return !entry->size_known  ? KERNEL_STATUS_INVALID_DATA :
	       entry->is_encrypted ? KERNEL_STATUS_UNSUPPORTED :
				     KERNEL_STATUS_OK;
}

static inline kernel_status kentry_stored(const kernel_entry *entry)
{
	const kernel_status status = kentry_payload(entry);
	return status != KERNEL_STATUS_OK     ? status :
	       entry->compression_method != 0 ? KERNEL_STATUS_UNSUPPORTED :
						KERNEL_STATUS_OK;
}

#define KERNEL_MAGIC_SPELLINGS(X)                                              \
	X(zip, 'P', 'K', 3, 4)                                                 \
	X(zip_spanned, 'P', 'K', 7, 8)                                         \
	X(rar, 'R', 'a', 'r', '!')                                             \
	X(rar5, 'R', 'a', 'r', '!', 0x1A, 0x07, 0x01, 0x00)                    \
	X(rar4, 'R', 'a', 'r', '!', 0x1A, 0x07, 0x00)                          \
	X(sevenzip, 0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C)                        \
	X(tar, 'u', 's', 't', 'a', 'r')                                        \
	X(cpio_newc, '0', '7', '0', '7', '0', '1')                             \
	X(cpio_crc, '0', '7', '0', '7', '0', '2')                              \
	X(cpio_odc, '0', '7', '0', '7', '0', '7')                              \
	X(cpio_binary_le, 0xC7, 0x71)                                          \
	X(cpio_binary_be, 0x71, 0xC7)                                          \
	X(iso, 1, 'C', 'D', '0', '0', '1')                                     \
	X(xar, 'x', 'a', 'r', '!')                                             \
	X(pbxz, 'p', 'b', 'z', 'x')                                            \
	X(wim, 'M', 'S', 'W', 'I', 'M', 0, 0, 0)                               \
	X(squashfs, 'h', 's', 'q', 's')                                        \
	X(dwarfs, 'D', 'W', 'A', 'R', 'F', 'S')                                \
	X(apfs, 'N', 'X', 'S', 'B')
#define KMAGIC_LEN(...) sizeof((const uint8_t[]){ __VA_ARGS__ })
#define KERNEL_MAGIC_DECLARE(name, ...)                                        \
	extern const uint8_t kernel_magic_##name[KMAGIC_LEN(__VA_ARGS__)];
KERNEL_MAGIC_SPELLINGS(KERNEL_MAGIC_DECLARE)
#undef KERNEL_MAGIC_DECLARE
#undef KMAGIC_LEN

enum kvolume_route {
	KVOLUME_NONE = 0,
	KVOLUME_JOIN,
	KVOLUME_ENGINE,
};

struct kmagic {
	const uint8_t *bytes;
	uint8_t length;
	uint32_t offset;
};

typedef kernel_status (*kernel_join_fn)(uint8_t *image, size_t size,
					kernel_slices parts, size_t drop,
					size_t *size_io);

struct kformat_row {
	const char *name;
	const struct kmagic *magics;
	kernel_status (*open)(struct kernel_context *context,
			      kernel_slice password);
	kernel_status (*slice)(const struct kernel_context *context,
			       uint64_t payload, uint64_t size,
			       kernel_slice *out);
	kernel_status (*join)(uint8_t *image, size_t size, kernel_slices parts,
			      size_t drop, size_t *size_io);
	kernel_format (*refine)(kslice source);
	const uint8_t *spanned;
	uint16_t profile;
	uint8_t volume;
	uint8_t spanned_length;
	bool shell;
	bool writable;
};

extern const struct kformat_row kernel_formats[];

static inline const struct kformat_row *kernel_format_row(kernel_format format)
{
	return (size_t)format < (size_t)KERNEL_FORMAT_COUNT ?
		       &kernel_formats[format] :
		       nullptr;
}

static inline bool kernel_format_shell(kernel_format format)
{
	const struct kformat_row *row = kernel_format_row(format);
	return (row != nullptr && row->shell) != 0;
}

KERNEL_NODISCARD
kernel_status kernel_sniff_bytes(kslice source, kernel_format *out_format);
KERNEL_NODISCARD
kernel_status kernel_volume_format(kslice head, kernel_format *out_format);
KERNEL_NODISCARD
kernel_status kernel_image_slice(const struct kernel_context *context,
				 size_t offset, uint64_t size,
				 kernel_slice *out);
KERNEL_NODISCARD
kernel_status kernel_stored_slice(const struct kernel_context *context,
				  uint64_t payload, uint64_t size,
				  kernel_slice *out);
KERNEL_NODISCARD
kernel_status kernel_zip_slice(const struct kernel_context *context,
			       uint64_t payload, uint64_t size,
			       kernel_slice *out);
KERNEL_NODISCARD
kernel_status kernel_zip_span_join(uint8_t *image, size_t size,
				   kernel_slices parts, size_t drop,
				   size_t *size_io);
KERNEL_NODISCARD
kernel_status kernel_engine_open(struct kernel_context *context,
				 kernel_slice password);
KERNEL_NODISCARD
kernel_status kernel_zip_open(struct kernel_context *context,
			      kernel_slice password);
KERNEL_NODISCARD
kernel_status kernel_tar_open(struct kernel_context *context,
			      kernel_slice password);
KERNEL_NODISCARD
kernel_status kernel_cpio_open(struct kernel_context *context,
			       kernel_slice password);
KERNEL_NODISCARD
kernel_status kernel_iso_open(struct kernel_context *context,
			      kernel_slice password);
KERNEL_NODISCARD
kernel_status kernel_sevenzip_open(struct kernel_context *context,
				   kernel_slice password);
KERNEL_NODISCARD
kernel_status kernel_rar_open(struct kernel_context *context,
			      kernel_slice password);

#endif
