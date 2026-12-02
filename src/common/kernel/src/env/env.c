#include "env.h"
#include <string.h>
#include "stdk.h"

bool env_live(const kernel_env *env)
{
	if (env == NULL) {
		return false;
	}
	return env->live != 0;
}

bool env_plan_live(const kernel_env_plan *plan)
{
	if (plan == NULL) {
		return false;
	}
	return env_live(plan->env);
}

stdk_node *env_build_diagnostic(const struct env_response_chain *chain,
				uint16_t id)
{
	const struct kernel_vocab_id *row = kernel_vocab_find(
		kernel_vocab_diagnostics, kcount(kernel_vocab_diagnostics), id);
	return row == NULL ? NULL :
			     chain->diagnostics[row - kernel_vocab_diagnostics];
}

kernel_status kernel_env_create(kernel_arena workspace, kernel_env **out_env)
{
	if (out_env == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_env = NULL;
	void *block = NULL;
	karena arena;
	const kernel_status status =
		karena_begin(&arena, workspace, sizeof(kernel_env),
			     _Alignof(max_align_t), &block);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_env *env = block;
	env->live = 1;
	env->arena = arena;
	*out_env = env;
	return KERNEL_STATUS_OK;
}

void kernel_env_destroy(kernel_env *env)
{
	if (env != NULL) {
		env->live = 0;
	}
}

kernel_status kernel_env_handshake(kernel_env *env, uint64_t *out_storage)
{
	if (!env_live(env) || out_storage == NULL) {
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

static bool env_slot_kind_matches(const struct env_slot_traits *traits,
				  const struct kernel_vocab_param_entry *meta)
{
	return (traits->kind == ENV_META_ANY || meta->kind == traits->kind) !=
	       0;
}

static kernel_status env_call_validate(const kernel_env_call *call)
{
	if (kernel_vocab_find(kernel_vocab_operations,
			      kcount(kernel_vocab_operations),
			      call->operation) == NULL ||
	    kernel_vocab_find(kernel_vocab_profiles,
			      kcount(kernel_vocab_profiles),
			      call->profile) == NULL) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (call->target != 0 &&
	    kernel_vocab_find(kernel_vocab_operations,
			      kcount(kernel_vocab_operations),
			      call->target) == NULL) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (call->slots == NULL && call->slot_count != 0) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (call->source.ptr == NULL && call->source.len != 0) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	bool entry_open = false;
	for (size_t index = 0; index < call->slot_count; index++) {
		const kernel_env_slot *slot = &call->slots[index];
		const struct env_slot_traits *traits = env_traits(slot->op);
		if (traits == NULL) {
			return KERNEL_STATUS_INVALID_CALL;
		}
		if (slot->op == KERNEL_ENV_ENTRY_BEGIN) {
			if (entry_open) {
				return KERNEL_STATUS_INVALID_CALL;
			}
			entry_open = true;
			continue;
		}
		if (slot->op == KERNEL_ENV_ENTRY_END) {
			if (!entry_open) {
				return KERNEL_STATUS_INVALID_CALL;
			}
			entry_open = false;
			continue;
		}
		const bool needs_scope = traits->scope == ENV_SCOPE_ENTRY;
		if ((needs_scope && !entry_open) ||
		    (!needs_scope && entry_open)) {
			return KERNEL_STATUS_INVALID_CALL;
		}
		const struct kernel_vocab_param_entry *meta =
			kernel_vocab_param_find(slot->param);
		if (meta == NULL || !env_slot_kind_matches(traits, meta)) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		if (traits->request) {
			if (slot->bytes.ptr == NULL && slot->bytes.len != 0) {
				return KERNEL_STATUS_INVALID_CALL;
			}
		} else if (slot->bytes.ptr != NULL) {
			return KERNEL_STATUS_INVALID_CALL;
		}
	}
	return entry_open ? KERNEL_STATUS_INVALID_CALL : KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_create(kernel_env *env,
				     const kernel_env_call *call,
				     kernel_env_plan **out_plan)
{
	if (!env_live(env) || call == NULL || out_plan == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_plan = NULL;
	const kernel_status status = env_call_validate(call);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const karena_mark before = env_mark_here(env);
	size_t bytes = 0;
	if (kckd_mul(&bytes, call->slot_count,
		     sizeof(struct kernel_env_param_slot))) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_env_plan *plan =
		env_bump(env, sizeof(*plan), _Alignof(max_align_t));
	if (plan == NULL) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	struct kernel_env_param_slot *slots = NULL;
	if (bytes != 0) {
		slots = env_bump(env, bytes, _Alignof(max_align_t));
		if (slots == NULL) {
			env_rewind(env, before);
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
	}
	for (size_t index = 0; index < call->slot_count; index++) {
		slots[index] = (struct kernel_env_param_slot){
			.spec = call->slots[index],
		};
	}
	const uint64_t capabilities = call->capabilities != 0 ?
					      call->capabilities :
					      KERNEL_CAP_DIRECT_BUFFER;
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
		.capabilities = capabilities,
		.delivery_mode = call->delivery,
		.planning_bound = call->planning_bound,
		.source_borrowed = call->source_kind ==
				   KERNEL_ENV_SOURCE_BORROW,
		.outcome = KERNEL_STATUS_INVALID_CALL,
	};
	env_commit(env);
	*out_plan = plan;
	return KERNEL_STATUS_OK;
}
