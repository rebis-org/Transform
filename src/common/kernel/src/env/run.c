#include <string.h>
#include "env.h"
#include "stdk.h"
#define ENV_INITIAL_WORKSPACE	 ((uint64_t)1 << 20)
#define ENV_MAX_OUTPUT		 ((uint64_t)1 << 30)
#define ENV_MAX_WORKSPACE_ROUNDS 8
#define ENV_MAX_SINK_ROUNDS	 3

static uint64_t env_grow(uint64_t required, uint64_t current)
{
	const uint64_t doubled = current > UINT64_MAX / 2 ? UINT64_MAX :
							    current * 2;
	return required > doubled ? required : doubled;
}

static kernel_status env_grow_toward(uint64_t required, uint64_t *capacity,
				     int *rounds, int max_rounds)
{
	if (*rounds >= max_rounds) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	*capacity = env_grow(required, *capacity);
	if (*capacity > ENV_MAX_OUTPUT) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	(*rounds)++;
	return KERNEL_STATUS_OK;
}

static kernel_status env_finish(kernel_env_plan *plan, kernel_env_done done,
				void *user, kernel_status outcome)
{
	plan->outcome = outcome;
	if (done != NULL) {
		done(outcome, user);
	}
	return KERNEL_STATUS_OK;
}

static stdk_node *env_out_node(kernel_env_plan *plan, bool word, uint16_t param,
			       size_t index)
{
	if (!env_plan_live(plan) || plan->outcome != KERNEL_STATUS_OK) {
		return NULL;
	}
	for (size_t at = 0; at < plan->slot_count; at++) {
		struct kernel_env_param_slot *slot = &plan->slots[at];
		const bool kind =
			(word ? (slot->spec.op == KERNEL_ENV_OUT_SCALAR) :
				(slot->spec.op == KERNEL_ENV_OUT_BYTES ||
				 slot->spec.op == KERNEL_ENV_OUT_VOLUME)) != 0;
		if (!kind || slot->bound == NULL ||
		    (param != 0 && slot->spec.param != param)) {
			continue;
		}
		if (index == 0) {
			return slot->bound;
		}
		index--;
	}
	return NULL;
}

static kernel_status env_copy_out(const stdk_node *node, kernel_out *out)
{
	if (node->byte_length > SIZE_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const size_t length = (size_t)node->byte_length;
	out->used = length;
	if (out->capacity < length || (out->ptr == NULL && length != 0)) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (length > 0) {
		memcpy(out->ptr, node->bytes, length);
	}
	return KERNEL_STATUS_OK;
}

static kernel_status env_run_inline(kernel_env_plan *plan, kernel_env_done done,
				    void *user, uint64_t operation_low,
				    uint64_t operation_high)
{
	if (plan->cancelled) {
		return env_finish(plan, done, user, KERNEL_STATUS_CANCELLED);
	}
	kernel_env *env = plan->env;
	const karena_mark attempt = env->arena.sealed;
	for (size_t index = 0; index < plan->slot_count; index++) {
		plan->slots[index].bound = NULL;
	}
	uint64_t sink_capacity = plan->sink_capacity;
	int sink_rounds = 0;
	for (;;) {
		env_rewind(env, attempt);
		if (plan->cancelled) {
			return env_finish(plan, done, user,
					  KERNEL_STATUS_CANCELLED);
		}
		struct env_response_chain chain;
		uint8_t *sink = NULL;
		if (plan->sink_capacity != 0) {
			sink = env_bump(env, (size_t)sink_capacity, 8);
			if (sink == NULL && sink_capacity > 0) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
		}
		stdk_node *head =
			env_build_request(env, plan, sink, sink_capacity);
		if (head == NULL || !env_build_response(env, &chain) ||
		    env_build_response_params(env, plan, chain.response) !=
			    KERNEL_STATUS_OK) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		const karena_mark workspace = env_mark_here(env);
		uint64_t workspace_capacity = ENV_INITIAL_WORKSPACE;
		int workspace_rounds = 0;
		for (;;) {
			env_rewind(env, workspace);
			if (plan->cancelled) {
				return env_finish(plan, done, user,
						  KERNEL_STATUS_CANCELLED);
			}
			uint8_t *workspace_bytes =
				env_bump(env, (size_t)workspace_capacity, 8);
			if (workspace_bytes == NULL) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
			stdk_call_envelope call;
			memset(&call, 0, sizeof(call));
			call.structure_size = sizeof(call);
			call.operation.low = operation_low;
			call.operation.high = operation_high;
			call.request = head;
			call.response = chain.response;
			call.diagnostic = chain.diagnostic_root;
			call.workspace = workspace_bytes;
			call.workspace_capacity = workspace_capacity;
			const uint32_t status = stdk_call(&call);
			const stdk_node *required_node = env_build_diagnostic(
				&chain, KERNEL_DIAG_REQUIRED_CAPACITY);
			const stdk_node *workspace_node = env_build_diagnostic(
				&chain,
				KERNEL_DIAG_WORKSPACE_REQUIRED_CAPACITY);
			const uint64_t required =
				required_node != NULL ?
					required_node->value_low :
					0;
			const uint64_t workspace_required =
				workspace_node != NULL ?
					workspace_node->value_low :
					0;
			if (status == STDK_STATUS_OK) {
				size_t length = 0;
				if (!ksize_from(chain.response->byte_length,
						&length)) {
					return env_finish(
						plan, done, user,
						KERNEL_STATUS_RESOURCE_LIMIT);
				}
				plan->response_length = length;
				plan->response = plan->sink_capacity != 0 ?
							 sink :
							 chain.response->bytes;
				return env_finish(plan, done, user,
						  KERNEL_STATUS_OK);
			}
			if (status == STDK_STATUS_INSUFFICIENT_CAPACITY) {
				if (workspace_required > 0) {
					const kernel_status growth =
						env_grow_toward(
							workspace_required,
							&workspace_capacity,
							&workspace_rounds,
							ENV_MAX_WORKSPACE_ROUNDS);
					if (growth != KERNEL_STATUS_OK) {
						return env_finish(plan, done,
								  user, growth);
					}
					continue;
				}
				const kernel_status growth = env_grow_toward(
					required, &sink_capacity, &sink_rounds,
					ENV_MAX_SINK_ROUNDS);
				if (growth != KERNEL_STATUS_OK) {
					return env_finish(plan, done, user,
							  growth);
				}
				break;
			}
			return env_finish(plan, done, user, env_status(status));
		}
	}
}

struct env_task {
	kernel_env_plan *plan;
	kernel_env_done done;
	void *user;
	uint64_t operation_low;
	uint64_t operation_high;
};

static kernel_status env_task_invoke(void *context)
{
	struct env_task *task = (struct env_task *)context;
	const kernel_status status =
		env_run_inline(task->plan, task->done, task->user,
			       task->operation_low, task->operation_high);
	if (status != KERNEL_STATUS_OK) {
		task->plan->outcome = status;
		task->done(status, task->user);
	}
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_run(kernel_env_plan *plan,
			     const kernel_executor *scheduler,
			     kernel_env_done done, void *user)
{
	if (!env_plan_live(plan) || (scheduler != NULL && done == NULL)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	kernel_env *env = plan->env;
	const struct kernel_vocab_id *operation = kernel_vocab_find(
		kernel_vocab_operations, kcount(kernel_vocab_operations),
		plan->operation);
	if (operation == NULL) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const uint64_t operation_low = operation->low;
	const uint64_t operation_high = operation->high;
	if (scheduler == NULL || scheduler->run == NULL) {
		return env_run_inline(plan, done, user, operation_low,
				      operation_high);
	}
	const karena_mark before_task = env_mark_here(env);
	struct env_task *task = env_bump(env, sizeof(*task), 8);
	if (task == NULL) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	task->plan = plan;
	task->done = done;
	task->user = user;
	task->operation_low = operation_low;
	task->operation_high = operation_high;
	env_commit(env);
	const kernel_status scheduled =
		scheduler->run(scheduler->ptr, task, env_task_invoke);
	if (scheduled != KERNEL_STATUS_OK) {
		env_reclaim(env, before_task);
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_cancel(kernel_env_plan *plan)
{
	if (!env_plan_live(plan)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	plan->cancelled = true;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_response(kernel_env_plan *plan,
				       kernel_slice *out_response)
{
	if (!env_plan_live(plan) || out_response == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_response = (kernel_slice){ plan->response, plan->response_length };
	return plan->outcome;
}

kernel_status kernel_env_plan_read_word(kernel_env_plan *plan, uint16_t param,
					size_t index, uint64_t *out_value)
{
	if (out_value == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = env_out_node(plan, true, param, index);
	if (node == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_value = node->value_low;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_read_bytes(kernel_env_plan *plan, uint16_t param,
					 size_t index, kernel_out *out)
{
	if (out == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = env_out_node(plan, false, param, index);
	if (node == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	return env_copy_out(node, out);
}

static const stdk_node *env_manifest_row(kernel_env_plan *plan, size_t entry,
					 uint16_t param)
{
	if (!env_plan_live(plan) || plan->outcome != KERNEL_STATUS_OK ||
	    !plan->manifest || plan->manifest_groups == NULL) {
		return NULL;
	}
	const struct kernel_vocab_param_entry *meta =
		kernel_vocab_param_find(param);
	if (meta == NULL) {
		return NULL;
	}
	const stdk_node *group = plan->manifest_groups;
	for (size_t at = 0; at < entry; at++) {
		if (group == NULL) {
			return NULL;
		}
		group = group->next;
	}
	if (group == NULL) {
		return NULL;
	}
	for (const stdk_node *node = group->child; node != NULL;
	     node = node->next) {
		const uint64_t selector = node->value_high;
		const uint16_t family = (uint16_t)((selector >> 48) & 0xFFFFU);
		const uint32_t ordinal =
			(uint32_t)((selector >> 16) & 0xFFFFFFFFU);
		if (family == meta->family && ordinal == meta->ordinal) {
			return node;
		}
	}
	return NULL;
}

kernel_status kernel_env_plan_manifest_begin(kernel_env_plan *plan,
					     size_t *out_entries)
{
	if (out_entries == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (!env_plan_live(plan) || plan->outcome != KERNEL_STATUS_OK ||
	    !plan->manifest) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	size_t count = 0;
	for (const stdk_node *group = plan->manifest_groups; group != NULL;
	     group = group->next) {
		count++;
	}
	*out_entries = count;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_read_manifest_word(kernel_env_plan *plan,
						 size_t entry, uint16_t param,
						 uint64_t *out)
{
	if (out == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = env_manifest_row(plan, entry, param);
	if (node == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out = node->value_low;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_read_manifest_bytes(kernel_env_plan *plan,
						  size_t entry, uint16_t param,
						  kernel_out *out)
{
	if (out == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = env_manifest_row(plan, entry, param);
	if (node == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	return env_copy_out(node, out);
}
