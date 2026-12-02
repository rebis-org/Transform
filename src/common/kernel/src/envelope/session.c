#include <string.h>
#include "envelope.h"
#include "stdk.h"

struct kernel_env_session {
	uint8_t live;
	uint8_t *storage;
	uint64_t storage_length;
};

static bool session_live(const kernel_env_session *session)
{
	return (session != nullptr && session->live != 0) != 0;
}

static const struct kernel_vocab_session_entry *
session_pair(const char *component, const char *verb)
{
	if (component == nullptr || verb == nullptr) {
		return nullptr;
	}
	for (size_t index = 0; index < kcount(kernel_vocab_sessions); index++) {
		const struct kernel_vocab_session_entry *pair =
			&kernel_vocab_sessions[index];
		if (strcmp(pair->component, component) == 0 &&
		    strcmp(pair->verb, verb) == 0) {
			return pair;
		}
	}
	return nullptr;
}

kernel_status kernel_env_session_open(kernel_envelope *env,
				      const char *component, const char *verb,
				      kernel_env_session **out_session)
{
	if (!envelope_live(env) || out_session == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_session = nullptr;
	const struct kernel_vocab_session_entry *pair =
		session_pair(component, verb);
	if (pair == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const uint64_t storage_length =
		stdk_session_storage(pair->component, pair->verb);
	if (storage_length == 0) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (storage_length > (uint64_t)env->arena.capacity) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	const karena_mark before = karena_mark_here(&env->arena);
	const size_t storage = (size_t)storage_length;
	if (storage > SIZE_MAX - sizeof(kernel_env_session)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_env_session *session =
		karena_claim(&env->arena, sizeof(*session) + storage, 8);
	if (session == nullptr) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}

	const uint32_t created =
		stdk_session_create(pair->component, pair->verb,
				    (uint8_t *)(session + 1), storage_length);
	if (created != STDK_STATUS_OK) {
		karena_rewind(&env->arena, before);
		return created == STDK_STATUS_INSUFFICIENT_CAPACITY ?
			       KERNEL_STATUS_INSUFFICIENT_CAPACITY :
			       KERNEL_STATUS_INTERNAL_FAILURE;
	}
	session->live = 1;
	session->storage = (uint8_t *)(session + 1);
	session->storage_length = storage_length;
	karena_commit(&env->arena);
	*out_session = session;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_session_storage(kernel_env_session *session,
					 size_t *out_storage_bytes)
{
	if (!session_live(session) || out_storage_bytes == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_storage_bytes = (size_t)session->storage_length;
	return KERNEL_STATUS_OK;
}

#define SESSION_STEP_INPUT_LIMIT 131064

static bool session_ranges_overlap(const void *left, size_t left_length,
				   const void *right, size_t right_length)
{
	const uintptr_t a = (uintptr_t)left;
	const uintptr_t b = (uintptr_t)right;
	if (left == nullptr || right == nullptr || left_length == 0 ||
	    right_length == 0) {
		return false;
	}
	if (a <= b) {
		return b - a < left_length;
	}
	return a - b < right_length;
}

kernel_status kernel_env_session_step(kernel_env_session *session,
				      kernel_slice in, bool end_of_input,
				      size_t *in_consumed, kernel_out *out,
				      bool *out_end)
{
	if (!session_live(session) || (in.ptr == nullptr && in.len != 0) ||
	    in_consumed == nullptr || out == nullptr || out_end == nullptr ||
	    (out->ptr == nullptr && out->capacity != 0)) {
		return KERNEL_STATUS_INVALID_CALL;
	}

	if (session_ranges_overlap(in.ptr, in.len, out->ptr, out->capacity) ||
	    session_ranges_overlap(in.ptr, in.len, session->storage,
				   (size_t)session->storage_length) ||
	    session_ranges_overlap(out->ptr, out->capacity, session->storage,
				   (size_t)session->storage_length)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint8_t *const output = out->ptr;
	size_t consumed_total = 0;
	size_t used_total = 0;
	for (;;) {
		const size_t remaining = in.len - consumed_total;
		const size_t chunk = remaining > SESSION_STEP_INPUT_LIMIT ?
					     SESSION_STEP_INPUT_LIMIT :
					     remaining;

		const int last = (end_of_input && chunk == remaining) ? 1 : 0;
		uint64_t counts[2] = { 0, 0 };
		int state = 0;
		const uint8_t *const input_at =
			in.ptr == nullptr ? nullptr : in.ptr + consumed_total;
		uint8_t *const output_at =
			output == nullptr ? nullptr : output + used_total;
		const uint32_t status = stdk_session_step(
			session->storage, input_at, chunk, output_at,
			out->capacity - used_total, last, counts, &state);
		if (counts[0] > chunk ||
		    counts[1] > out->capacity - used_total) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
		consumed_total += (size_t)counts[0];
		used_total += (size_t)counts[1];
		*in_consumed = consumed_total;
		out->used = used_total;
		if (state < 0) {
			return KERNEL_STATUS_INTERNAL_FAILURE;
		}
		const kernel_status mapped = envelope_status(status);
		if (mapped != KERNEL_STATUS_OK) {
			return mapped;
		}
		if (state != 0 || consumed_total == in.len ||
		    (counts[0] == 0 && counts[1] == 0)) {
			*out_end = state != 0;
			return KERNEL_STATUS_OK;
		}
	}
}

kernel_status kernel_env_session_failure(kernel_env_session *session,
					 kernel_status *out_status,
					 uint64_t *out_detail)
{
	if (!session_live(session) || out_status == nullptr ||
	    out_detail == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint32_t status = 0;
	uint64_t detail = 0;
	const uint32_t read =
		stdk_session_failure(session->storage, &status, &detail);
	if (read != STDK_STATUS_OK) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	*out_status = envelope_status(status);
	*out_detail = detail;
	return KERNEL_STATUS_OK;
}

void kernel_env_session_destroy(kernel_env_session *session)
{
	if (!session_live(session)) {
		return;
	}
	(void)stdk_session_destroy(session->storage);
	session->live = 0;
}
