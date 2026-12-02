#include <string.h>

#include "envelope.h"
#include "stdk.h"

bool envelope_live(const kernel_envelope *env)
{
	if (env == nullptr) {
		return false;
	}
	return env->live != 0;
}

bool envelope_plan_live(const kernel_env_plan *plan)
{
	if (plan == nullptr) {
		return false;
	}
	return envelope_live(plan->env);
}

kernel_status kernel_env_create(kernel_arena workspace,
				kernel_envelope **out_env)
{
	if (out_env == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_env = nullptr;
	void *block = nullptr;
	karena arena;
	const kernel_status status =
		karena_begin(&arena, workspace, sizeof(kernel_envelope),
			     _Alignof(max_align_t), &block);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_envelope *env = block;
	env->live = 1;
	env->arena = arena;
	*out_env = env;
	return KERNEL_STATUS_OK;
}

void kernel_env_destroy(kernel_envelope *env)
{
	if (env != nullptr) {
		env->live = 0;
	}
}

kernel_status kernel_env_handshake(kernel_envelope *env, uint64_t *out_storage)
{
	if (!envelope_live(env) || out_storage == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	stdk_call_envelope call;
	memset(&call, 0, sizeof(call));
	call.structure_size = sizeof(call);
	call.operation.low = 0;

	call.workspace = env->arena.base + env->arena.used;
	call.workspace_capacity = env->arena.capacity - env->arena.used;
	if (stdk_call(&call) == STDK_STATUS_OK) {
		return KERNEL_STATUS_INTEGRITY_FAILURE;
	}
	const uint64_t storage = stdk_session_storage("gzip", "decode");
	if (storage == 0 || storage > (uint64_t)1 << 40) {
		return KERNEL_STATUS_INTEGRITY_FAILURE;
	}
	*out_storage = storage;
	return KERNEL_STATUS_OK;
}

static bool
envelope_slot_kind_matches(const struct envelope_slot_traits *traits,
			   const struct kernel_vocab_param_entry *meta)
{
	return (traits->kind == ENVELOPE_META_ANY ||
		meta->kind == traits->kind) != 0;
}

static kernel_status envelope_slot_validate(const kernel_env_slot *slot,
					    bool *entry_open)
{
	const struct envelope_slot_traits *traits = envelope_traits(slot->op);
	if (traits == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (slot->op == KERNEL_ENVELOPE_ENTRY_BEGIN) {
		if (*entry_open) {
			return KERNEL_STATUS_INVALID_CALL;
		}
		*entry_open = true;
		return KERNEL_STATUS_OK;
	}
	if (slot->op == KERNEL_ENVELOPE_ENTRY_END) {
		if (!*entry_open) {
			return KERNEL_STATUS_INVALID_CALL;
		}
		*entry_open = false;
		return KERNEL_STATUS_OK;
	}
	const bool needs_scope = traits->scope == ENVELOPE_SCOPE_ENTRY;
	if ((needs_scope && !*entry_open) || (!needs_scope && *entry_open)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const struct kernel_vocab_param_entry *meta =
		kernel_vocab_param_find(slot->param);
	if (meta == nullptr || !envelope_slot_kind_matches(traits, meta)) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (traits->request) {
		return (slot->bytes.ptr == nullptr && slot->bytes.len != 0) ?
			       KERNEL_STATUS_INVALID_CALL :
			       KERNEL_STATUS_OK;
	}
	return slot->bytes.ptr != nullptr ? KERNEL_STATUS_INVALID_CALL :
					    KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_create_provider(kernel_envelope *env,
					      const kernel_env_call *call,
					      uint64_t provider,
					      kernel_env_plan **out_plan)
{
	if (!envelope_live(env) || call == nullptr || out_plan == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_plan = nullptr;
	if (kernel_vocab_find(kernel_vocab_operations,
			      kcount(kernel_vocab_operations),
			      call->operation) == nullptr ||
	    kernel_vocab_find(kernel_vocab_profiles,
			      kcount(kernel_vocab_profiles),
			      call->profile) == nullptr ||
	    (call->target != 0 &&
	     kernel_vocab_find(kernel_vocab_operations,
			       kcount(kernel_vocab_operations),
			       call->target) == nullptr)) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if ((call->slots == nullptr && call->slot_count != 0) ||
	    (call->source.ptr == nullptr && call->source.len != 0)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const karena_mark before = karena_mark_here(&env->arena);
	size_t bytes = 0;
	if (kckd_mul(&bytes, call->slot_count,
		     sizeof(struct kernel_env_param_slot))) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_env_plan *plan =
		karena_claim(&env->arena, sizeof(*plan), _Alignof(max_align_t));
	struct kernel_env_param_slot *slots = nullptr;
	if (plan == nullptr) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (call->slot_count != 0) {
		slots = karena_claim(&env->arena, bytes, _Alignof(max_align_t));
		if (slots == nullptr) {
			karena_rewind(&env->arena, before);
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
	}
	bool entry_open = false;
	for (size_t index = 0; index < call->slot_count; index++) {
		const kernel_status status = envelope_slot_validate(
			&call->slots[index], &entry_open);
		if (status != KERNEL_STATUS_OK) {
			karena_rewind(&env->arena, before);
			return status;
		}
		slots[index] = (struct kernel_env_param_slot){
			.spec = call->slots[index],
		};
	}
	if (entry_open) {
		karena_rewind(&env->arena, before);
		return KERNEL_STATUS_INVALID_CALL;
	}
	*plan = (kernel_env_plan){
		.env = env,
		.source = call->source,
		.slots = slots,
		.slot_count = call->slot_count,
		.operation = call->operation,
		.profile = call->profile,
		.target = call->target,
		.sink_capacity = call->sink_capacity,
		.budget = call->limit,
		.capabilities = call->capabilities != 0 ?
					call->capabilities :
					KERNEL_CAP_DIRECT_BUFFER,
		.delivery_mode = call->delivery,
		.planning_bound = call->planning_bound,
		.provider = provider,
		.source_borrowed = call->source_kind ==
				   KERNEL_ENVELOPE_SOURCE_BORROW,
		.outcome = KERNEL_STATUS_INVALID_CALL,
	};
	karena_commit(&env->arena);
	*out_plan = plan;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_create(kernel_envelope *env,
				     const kernel_env_call *call,
				     kernel_env_plan **out_plan)
{
	return kernel_env_plan_create_provider(env, call, 0, out_plan);
}
