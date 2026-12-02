#ifndef KERNEL_H
#define KERNEL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define KERNEL_ABI_EPOCH 12

#ifdef __cplusplus
#define KERNEL_NODISCARD [[nodiscard]]
#elif defined(__STDC_VERSION__) && __STDC_VERSION__ >= 202311L
#define KERNEL_NODISCARD [[nodiscard]]
#elif defined(__GNUC__) || defined(__clang__)
#define KERNEL_NODISCARD __attribute__((warn_unused_result))
#else
#define KERNEL_NODISCARD
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum kernel_status {
	KERNEL_STATUS_OK = 0,
	KERNEL_STATUS_INVALID_CALL = 1,
	KERNEL_STATUS_UNSUPPORTED = 2,
	KERNEL_STATUS_INSUFFICIENT_CAPACITY = 3,
	KERNEL_STATUS_INVALID_DATA = 4,
	KERNEL_STATUS_INTEGRITY_FAILURE = 5,
	KERNEL_STATUS_IO_FAILURE = 6,
	KERNEL_STATUS_RESOURCE_LIMIT = 7,
	KERNEL_STATUS_INTERNAL_FAILURE = 8,
	KERNEL_STATUS_CANCELLED = 9,
	KERNEL_STATUS_CONFLICT = 10,
} kernel_status;

typedef struct kernel_slice {
	const uint8_t *ptr;
	size_t len;
} kernel_slice;

typedef struct kernel_slices {
	const kernel_slice *ptr;
	size_t count;
} kernel_slices;

typedef struct kernel_out {
	void *ptr;
	size_t capacity;
	size_t used;
} kernel_out;

static inline void kernel_out_put(kernel_out *out, const void *bytes,
				  size_t length)
{
	if (out->ptr != NULL && length != 0 && out->used < out->capacity) {
		const size_t room = out->capacity - out->used;
		const size_t take = length < room ? length : room;
		memcpy((uint8_t *)out->ptr + out->used, bytes, take);
	}
	out->used = out->used > SIZE_MAX - length ? SIZE_MAX :
						    out->used + length;
}

static inline void kernel_out_text(kernel_out *out, const char *text)
{
	kernel_out_put(out, text, strlen(text));
}

static inline void kernel_out_uint(kernel_out *out, uint64_t value,
				   unsigned width)
{
	char digits[20];
	size_t count = 0;
	do {
		digits[count++] = (char)('0' + (value % 10));
		value /= 10;
	} while (value != 0);
	for (; width > count; width--) {
		kernel_out_put(out, "0", 1);
	}
	while (count > 0) {
		kernel_out_put(out, &digits[--count], 1);
	}
}

static inline kernel_status kernel_out_status(const kernel_out *out)
{
	return out->used > out->capacity ? KERNEL_STATUS_INSUFFICIENT_CAPACITY :
					   KERNEL_STATUS_OK;
}

typedef struct kernel_arena {
	uint8_t *ptr;
	size_t capacity;
} kernel_arena;

typedef enum kernel_format {
	KERNEL_FORMAT_UNKNOWN = 0,
	KERNEL_FORMAT_ZIP = 1,
	KERNEL_FORMAT_RAR = 2,
	KERNEL_FORMAT_SEVENZIP = 3,
	KERNEL_FORMAT_TAR = 4,
	KERNEL_FORMAT_CPIO = 5,
	KERNEL_FORMAT_ISO = 6,
	KERNEL_FORMAT_XAR = 7,
	KERNEL_FORMAT_WIM = 8,
	KERNEL_FORMAT_SQUASHFS = 9,
	KERNEL_FORMAT_DWARFS = 10,
	KERNEL_FORMAT_XIP = 11,
	KERNEL_FORMAT_APFS = 12,
	KERNEL_FORMAT_PKG = 13,
	KERNEL_FORMAT_COUNT = 14,
} kernel_format;

enum {
	KERNEL_ENTRY_FILE = 0,
	KERNEL_ENTRY_DIRECTORY = 1,
	KERNEL_ENTRY_SYMLINK = 2,
	KERNEL_ENTRY_HARDLINK = 3,
};

typedef uint8_t kernel_entry_kind;

typedef enum kernel_codec {
	KERNEL_CODEC_BASE64 = 0,
	KERNEL_CODEC_HEX = 1,
} kernel_codec;

typedef uint8_t kernel_name_kind;

enum {
	KERNEL_NAME_KIND_NONE = 0
};

KERNEL_NODISCARD
kernel_status kernel_catalog_json(kernel_out *out);

typedef struct kernel_context kernel_context;

KERNEL_NODISCARD
kernel_status kernel_context_create(kernel_arena workspace,
				    kernel_context **out_context);
void kernel_context_destroy(kernel_context *context);
KERNEL_NODISCARD
size_t kernel_context_workspace_peak(const kernel_context *context);

typedef struct kernel_source_vtable {
	KERNEL_NODISCARD
	kernel_status (*read)(void *user, uint64_t offset, kernel_out *out);
	KERNEL_NODISCARD
	kernel_status (*size)(void *user, uint64_t *out_size);
	void (*close)(void *user);
} kernel_source_vtable;

typedef struct kernel_stream {
	const kernel_source_vtable *vtable;
	void *user;
} kernel_stream;

typedef enum kernel_open_kind {
	KERNEL_OPEN_IMAGE = 0,
	KERNEL_OPEN_STREAM = 1,
	KERNEL_OPEN_VOLUMES = 2,
} kernel_open_kind;

typedef struct kernel_open_request {
	kernel_open_kind kind;
	kernel_format hint;

	union {
		kernel_slice image;
		kernel_stream stream;
		kernel_slices volumes;
	} source;

	kernel_slice password;
} kernel_open_request;

static inline kernel_open_request
kernel_open_image_request(kernel_slice image, kernel_format hint,
			  kernel_slice password)
{
	kernel_open_request request;
	memset(&request, 0, sizeof(request));
	request.kind = KERNEL_OPEN_IMAGE;
	request.hint = hint;
	request.source.image = image;
	request.password = password;
	return request;
}

static inline kernel_open_request
kernel_open_stream_request(kernel_stream stream, kernel_format hint,
			   kernel_slice password)
{
	kernel_open_request request;
	memset(&request, 0, sizeof(request));
	request.kind = KERNEL_OPEN_STREAM;
	request.hint = hint;
	request.source.stream = stream;
	request.password = password;
	return request;
}

static inline kernel_open_request
kernel_open_volumes_request(kernel_slices volumes, kernel_slice password)
{
	kernel_open_request request;
	memset(&request, 0, sizeof(request));
	request.kind = KERNEL_OPEN_VOLUMES;
	request.source.volumes = volumes;
	request.password = password;
	return request;
}

KERNEL_NODISCARD
kernel_status kernel_open(kernel_context *context,
			  const kernel_open_request *request,
			  kernel_format *out_format);

typedef uint8_t kernel_name_encoding;
#define KERNEL_NAME_ENCODING_UTF8  0U
#define KERNEL_NAME_ENCODING_CP437 1U

typedef struct kernel_entry {
	kernel_slice name;
	kernel_slice link;
	uint64_t uncompressed_size;
	uint64_t compressed_size;
	uint64_t modification_time;
	uint16_t mode;
	uint16_t compression_method;
	kernel_entry_kind kind;
	bool is_encrypted;
	bool size_known;
	kernel_name_encoding name_encoding;
} kernel_entry;

typedef struct kernel_entry_view {
	kernel_entry entry;
	kernel_slice payload;
} kernel_entry_view;

typedef struct kernel_entry_page {
	size_t first;
	kernel_entry_view *entries;
	size_t capacity;
	size_t count;
	size_t total;
} kernel_entry_page;

KERNEL_NODISCARD
kernel_status kernel_page(const kernel_context *context,
			  kernel_entry_page *page);

KERNEL_NODISCARD
kernel_status kernel_method_name(uint16_t method, kernel_out *out);

KERNEL_NODISCARD
size_t kernel_volume_ordinal(kernel_slice name);
KERNEL_NODISCARD
kernel_status kernel_volume_member_name(kernel_slice name, size_t index,
					kernel_format *out_format,
					kernel_out *out);
KERNEL_NODISCARD
kernel_status kernel_volume_terminal_name(kernel_slice name, kernel_out *out);
KERNEL_NODISCARD
kernel_status kernel_volume_set(kernel_slice name, size_t reached,
				bool terminal, kernel_format *out_format);
KERNEL_NODISCARD
kernel_status kernel_volume_join(kernel_slices volumes, kernel_out *out);

KERNEL_NODISCARD
size_t kernel_codec_encoded_size(kernel_codec codec, size_t raw_length);
KERNEL_NODISCARD
kernel_status kernel_codec_encode(kernel_codec codec, kernel_slice raw,
				  kernel_out *out);
KERNEL_NODISCARD
kernel_status kernel_codec_decode(kernel_codec codec, kernel_slice text,
				  kernel_out *out);

KERNEL_NODISCARD
kernel_status kernel_name_kind_detect(kernel_slice name,
				      kernel_name_kind *out_kind);
KERNEL_NODISCARD
const char *kernel_name_kind_wire_name(kernel_name_kind kind);
KERNEL_NODISCARD
size_t kernel_compound_suffix_count(void);
KERNEL_NODISCARD
const char *kernel_compound_suffix(size_t index);

#define KERNEL_EXCLUSION_MAX_PATTERN   256
#define KERNEL_EXCLUSION_MAX_NODES     512
#define KERNEL_EXCLUSION_MAX_CLASSES   32
#define KERNEL_EXCLUSION_SET_MAX_RULES 64
#define KERNEL_EXCLUSION_SET_MAX_NODES 1024
#define KERNEL_EXCLUSION_SET_MAX_EDGES 2048

typedef struct kernel_exclusion_node {
	uint8_t op;
	uint8_t ch;
	uint16_t out;
	uint16_t out1;
	uint8_t class_bitmap[32];
} kernel_exclusion_node;

typedef struct kernel_exclusion_program {
	kernel_exclusion_node nodes[KERNEL_EXCLUSION_MAX_NODES];
	uint16_t start;
	uint16_t count;
	bool case_insensitive;
	bool literal;

	uint16_t literal_length;
	uint8_t literal_bytes[KERNEL_EXCLUSION_MAX_PATTERN];
	uint16_t required_length;
	uint8_t required_bytes[KERNEL_EXCLUSION_MAX_PATTERN];
} kernel_exclusion_program;

typedef struct kernel_exclusion_set_node {
	uint16_t edge_head;
	uint16_t edge_count;
	uint16_t failure;
	uint64_t output;
} kernel_exclusion_set_node;

typedef struct kernel_exclusion_set_edge {
	uint8_t byte;
	uint16_t node;
	uint16_t next;
} kernel_exclusion_set_edge;

typedef struct kernel_exclusion_set {
	kernel_exclusion_set_node nodes[KERNEL_EXCLUSION_SET_MAX_NODES];
	kernel_exclusion_set_edge edges[KERNEL_EXCLUSION_SET_MAX_EDGES];
	uint16_t root_goto[256];
	uint64_t always;
	uint16_t node_count;
	uint16_t edge_count;
	bool built;
	bool case_insensitive;
	uint8_t rule_count;
} kernel_exclusion_set;

KERNEL_NODISCARD
kernel_status kernel_exclusion_compile_regex(kernel_slice pattern,
					     bool case_insensitive,
					     kernel_exclusion_program *program);
KERNEL_NODISCARD
kernel_status kernel_exclusion_compile_glob(kernel_slice pattern,
					    bool case_insensitive,
					    kernel_exclusion_program *program);
KERNEL_NODISCARD
kernel_status kernel_exclusion_matches(const kernel_exclusion_program *program,
				       kernel_slice text, bool *out_matches);
KERNEL_NODISCARD
kernel_status kernel_exclusion_set_reset(kernel_exclusion_set *set);
KERNEL_NODISCARD
kernel_status kernel_exclusion_set_add(kernel_exclusion_set *set,
				       const kernel_exclusion_program *program);
KERNEL_NODISCARD
kernel_status kernel_exclusion_set_build(kernel_exclusion_set *set);
KERNEL_NODISCARD
kernel_status kernel_exclusion_set_candidates(const kernel_exclusion_set *set,
					      kernel_slice text,
					      uint64_t *out_mask);

#define KERNEL_PATH_LIMIT	     4096
#define KERNEL_PATH_MAX_SYMLINK_HOPS 40

typedef struct kernel_path_ops {
	bool (*exists)(const char *path, void *user);
	bool (*read_link)(const char *path, char *buf, size_t capacity,
			  void *user);
	bool (*real_path)(const char *path, char *buf, size_t capacity,
			  void *user);
} kernel_path_ops;

KERNEL_NODISCARD
kernel_status kernel_path_validate_symlink(kernel_slice target,
					   kernel_slice parent,
					   kernel_slice root,
					   const kernel_path_ops *ops,
					   void *user, bool *out_allowed);
KERNEL_NODISCARD
kernel_status kernel_fs_commit(const char *staging_path,
			       const char *target_path,
			       bool *out_rollback_failed);
KERNEL_NODISCARD
kernel_status kernel_fs_recover(const char *target_path, bool *out_recovered);
KERNEL_NODISCARD
kernel_status kernel_fs_discard(const char *staging_path);

typedef struct kernel_envelope kernel_envelope;
typedef struct kernel_env_plan kernel_env_plan;
typedef struct kernel_env_session kernel_env_session;

typedef enum kernel_env_slot_op {
	KERNEL_ENVELOPE_SCALAR = 0,
	KERNEL_ENVELOPE_BYTES = 1,
	KERNEL_ENVELOPE_VOLUME = 2,
	KERNEL_ENVELOPE_ENTRY_BEGIN = 3,
	KERNEL_ENVELOPE_ENTRY_SCALAR = 4,
	KERNEL_ENVELOPE_ENTRY_BYTES = 5,
	KERNEL_ENVELOPE_ENTRY_END = 6,
	KERNEL_ENVELOPE_MARKER = 7,
	KERNEL_ENVELOPE_OUT_SCALAR = 8,
	KERNEL_ENVELOPE_OUT_BYTES = 9,
	KERNEL_ENVELOPE_OUT_VOLUME = 10,
	KERNEL_ENVELOPE_SLOT_COUNT = 11,
} kernel_env_slot_op;

typedef struct kernel_env_slot {
	kernel_slice bytes;
	uint64_t word;
	kernel_env_slot_op op;
	uint16_t param;
} kernel_env_slot;

typedef enum kernel_env_source {
	KERNEL_ENVELOPE_SOURCE_COPY = 0,
	KERNEL_ENVELOPE_SOURCE_BORROW = 1,
} kernel_env_source;

typedef struct kernel_env_call {
	kernel_slice source;
	const kernel_env_slot *slots;
	size_t slot_count;
	size_t sink_capacity;
	uint64_t capabilities;
	uint64_t limit;
	uint64_t delivery;
	uint64_t planning_bound;
	uint16_t operation;
	uint16_t profile;
	uint16_t target;
	kernel_env_source source_kind;
} kernel_env_call;

typedef void (*kernel_env_done)(kernel_status status, void *user);

typedef struct kernel_executor {
	void *ptr;
	kernel_status (*run)(void *ptr, void *context,
			     kernel_status (*invoke)(void *context));
} kernel_executor;

KERNEL_NODISCARD
kernel_status kernel_env_create(kernel_arena workspace,
				kernel_envelope **out_env);
void kernel_env_destroy(kernel_envelope *env);
KERNEL_NODISCARD
kernel_status kernel_env_handshake(kernel_envelope *env, uint64_t *out_storage);
KERNEL_NODISCARD
kernel_status kernel_env_plan_create(kernel_envelope *env,
				     const kernel_env_call *call,
				     kernel_env_plan **out_plan);
KERNEL_NODISCARD
kernel_status kernel_env_plan_create_provider(kernel_envelope *env,
					      const kernel_env_call *call,
					      uint64_t provider,
					      kernel_env_plan **out_plan);
KERNEL_NODISCARD
kernel_status kernel_env_run(kernel_env_plan *plan,
			     const kernel_executor *scheduler,
			     kernel_env_done done, void *user);
KERNEL_NODISCARD
kernel_status kernel_env_plan_cancel(kernel_env_plan *plan);
KERNEL_NODISCARD
kernel_status kernel_env_plan_response(kernel_env_plan *plan,
				       kernel_slice *out_response);
KERNEL_NODISCARD
kernel_status kernel_env_plan_read_word(kernel_env_plan *plan, uint16_t param,
					size_t index, uint64_t *out_value);
KERNEL_NODISCARD
kernel_status kernel_env_plan_read_bytes(kernel_env_plan *plan, uint16_t param,
					 size_t index, kernel_out *out);
KERNEL_NODISCARD
kernel_status kernel_env_session_open(kernel_envelope *env,
				      const char *component, const char *verb,
				      kernel_env_session **out_session);
KERNEL_NODISCARD
kernel_status kernel_env_session_storage(kernel_env_session *session,
					 size_t *out_storage_bytes);
KERNEL_NODISCARD
kernel_status kernel_env_session_step(kernel_env_session *session,
				      kernel_slice in, bool end_of_input,
				      size_t *in_consumed, kernel_out *out,
				      bool *out_end);
KERNEL_NODISCARD
kernel_status kernel_env_session_failure(kernel_env_session *session,
					 kernel_status *out_status,
					 uint64_t *out_detail);
void kernel_env_session_destroy(kernel_env_session *session);

typedef enum kernel_edit_kind {
	KERNEL_EDIT_DELETE = 0,
	KERNEL_EDIT_RENAME = 1,
	KERNEL_EDIT_REPLACE = 2,
	KERNEL_EDIT_ADD = 3,
} kernel_edit_kind;

#define KERNEL_REWRITE_APPEND SIZE_MAX

typedef struct kernel_edit_op {
	kernel_slice name;
	kernel_slice payload;
	uint64_t modification_time;
	size_t index;
	kernel_edit_kind kind;
} kernel_edit_op;

typedef struct kernel_rewrite_budget {
	size_t source;
	size_t envelope;
} kernel_rewrite_budget;

KERNEL_NODISCARD
kernel_status kernel_rewrite_demand(kernel_context *source,
				    const kernel_edit_op *ops, size_t op_count,
				    kernel_rewrite_budget *out_budget);
KERNEL_NODISCARD
kernel_status kernel_rewrite_preview(kernel_envelope *env,
				     kernel_context *source,
				     const kernel_edit_op *ops, size_t op_count,
				     kernel_entry_view **out_items,
				     size_t *out_count);
KERNEL_NODISCARD
kernel_status kernel_rewrite_plan(kernel_envelope *env, kernel_context *source,
				  const kernel_edit_op *ops, size_t op_count,
				  kernel_env_plan **out_plan);
KERNEL_NODISCARD
kernel_status
kernel_rewrite_plan_provider(kernel_envelope *env, kernel_context *source,
			     uint64_t provider, const kernel_edit_op *ops,
			     size_t op_count, kernel_env_plan **out_plan);

#ifdef __cplusplus
}
#endif

#endif
