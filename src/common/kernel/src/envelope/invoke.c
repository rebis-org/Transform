#include <string.h>

#include "envelope.h"
#include "stdk.h"

#define ENVELOPE_OUTPUT_CEILING	  ((uint64_t)1 << 30)
#define ENVELOPE_WORKSPACE_ROUNDS 8
#define ENVELOPE_SINK_ROUNDS	  3

static uint64_t envelope_double(uint64_t current)
{
	return current > UINT64_MAX / 2 ? UINT64_MAX : current * 2;
}

static kernel_status envelope_grow_toward(uint64_t required, uint64_t *capacity,
					  unsigned *rounds, unsigned max_rounds)
{
	if (*rounds >= max_rounds) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	(*rounds)++;
	const uint64_t doubled = envelope_double(*capacity);
	*capacity = required > doubled ? required : doubled;
	if (*capacity > ENVELOPE_OUTPUT_CEILING) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	return KERNEL_STATUS_OK;
}

static kernel_status envelope_finish(kernel_env_plan *plan,
				     kernel_env_done done, void *user,
				     kernel_status outcome)
{
	plan->outcome = outcome;
	if (done != nullptr) {
		done(outcome, user);
	}
	return KERNEL_STATUS_OK;
}

static stdk_node *envelope_out_node(kernel_env_plan *plan, bool word,
				    uint16_t param, size_t index)
{
	if (!envelope_plan_live(plan) || plan->outcome != KERNEL_STATUS_OK) {
		return nullptr;
	}
	for (size_t at = 0; at < plan->slot_count; at++) {
		struct kernel_env_param_slot *slot = &plan->slots[at];
		const bool kind =
			(word ? (slot->spec.op == KERNEL_ENVELOPE_OUT_SCALAR) :
				(slot->spec.op == KERNEL_ENVELOPE_OUT_BYTES ||
				 slot->spec.op ==
					 KERNEL_ENVELOPE_OUT_VOLUME)) != 0;
		if (!kind || slot->bound == nullptr ||
		    (param != 0 && slot->spec.param != param)) {
			continue;
		}
		if (index == 0) {
			return slot->bound;
		}
		index--;
	}
	return nullptr;
}

static uint64_t envelope_diagnostic(const struct envelope_response_chain *chain,
				    uint16_t id)
{
	const stdk_node *node = envelope_build_diagnostic(chain, id);
	return node != nullptr ? node->value_low : 0;
}

static kernel_status envelope_copy_out(const stdk_node *node, kernel_out *out)
{
	if (node->byte_length > SIZE_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const size_t length = (size_t)node->byte_length;
	out->used = length;
	if (out->capacity < length) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (out->ptr != nullptr && length > 0) {
		memcpy(out->ptr, node->bytes, length);
	}
	return KERNEL_STATUS_OK;
}

struct envelope_probe {
	uint32_t engine;
	uint64_t required;
	uint64_t workspace;
};

static void envelope_invoke(stdk_node *request,
			    struct envelope_response_chain *chain,
			    uint8_t *workspace, uint64_t workspace_capacity,
			    uint64_t operation_low, uint64_t operation_high,
			    struct envelope_probe *out)
{
	stdk_call_envelope call;
	memset(&call, 0, sizeof(call));
	call.structure_size = sizeof(call);
	call.operation.low = operation_low;
	call.operation.high = operation_high;
	call.request = request;
	call.response = chain->response;
	call.diagnostic = chain->diagnostic_root;
	call.workspace = workspace;
	call.workspace_capacity = workspace_capacity;
	out->engine = stdk_call(&call);
	out->required =
		envelope_diagnostic(chain, KERNEL_DIAG_REQUIRED_CAPACITY);
	out->workspace = envelope_diagnostic(
		chain, KERNEL_DIAG_WORKSPACE_REQUIRED_CAPACITY);
}

static kernel_status envelope_run_inline(kernel_env_plan *plan,
					 kernel_env_done done, void *user,
					 uint64_t operation_low,
					 uint64_t operation_high)
{
	if (plan->cancelled) {
		return envelope_finish(plan, done, user,
				       KERNEL_STATUS_CANCELLED);
	}
	kernel_envelope *env = plan->env;
	const karena_mark attempt = env->arena.sealed;
	for (size_t index = 0; index < plan->slot_count; index++) {
		plan->slots[index].bound = nullptr;
	}
	uint64_t sink_capacity = plan->sink_capacity;
	unsigned sink_rounds = 0;
	for (;;) {
		karena_rewind(&env->arena, attempt);
		if (plan->cancelled) {
			return envelope_finish(plan, done, user,
					       KERNEL_STATUS_CANCELLED);
		}
		uint8_t *sink = nullptr;
		if (plan->sink_capacity != 0) {
			sink = karena_claim(&env->arena, (size_t)sink_capacity,
					    _Alignof(max_align_t));
			if (sink == nullptr) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
		}
		struct envelope_response_chain chain;
		stdk_node *head = nullptr;
		kernel_status status = envelope_build_request(
			env, plan, sink, sink_capacity, &head);
		if (status == KERNEL_STATUS_OK) {
			status = envelope_build_response(env, &chain);
		}
		if (status == KERNEL_STATUS_OK) {
			status = envelope_build_response_params(env, plan,
								chain.response);
		}
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		const karena_mark workspace = karena_mark_here(&env->arena);
		uint64_t workspace_capacity = ENVELOPE_WORKSPACE_FLOOR;
		unsigned workspace_rounds = 0;
		for (;;) {
			karena_rewind(&env->arena, workspace);
			if (plan->cancelled) {
				return envelope_finish(plan, done, user,
						       KERNEL_STATUS_CANCELLED);
			}
			uint8_t *workspace_bytes = karena_claim(
				&env->arena, (size_t)workspace_capacity,
				_Alignof(max_align_t));
			if (workspace_bytes == nullptr) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
			struct envelope_probe probe = { 0 };
			envelope_invoke(head, &chain, workspace_bytes,
					workspace_capacity, operation_low,
					operation_high, &probe);
			if (probe.engine == STDK_STATUS_OK) {
				size_t length = 0;
				if (!ksize_from(chain.response->byte_length,
						&length)) {
					return envelope_finish(
						plan, done, user,
						KERNEL_STATUS_RESOURCE_LIMIT);
				}
				plan->response_length = length;
				plan->response = plan->sink_capacity != 0 ?
							 sink :
							 chain.response->bytes;
				return envelope_finish(plan, done, user,
						       KERNEL_STATUS_OK);
			}
			if (probe.engine != STDK_STATUS_INSUFFICIENT_CAPACITY) {
				return envelope_finish(
					plan, done, user,
					envelope_status(probe.engine));
			}
			if (probe.workspace != 0) {
				status = envelope_grow_toward(
					probe.workspace, &workspace_capacity,
					&workspace_rounds,
					ENVELOPE_WORKSPACE_ROUNDS);
				if (status != KERNEL_STATUS_OK) {
					return envelope_finish(plan, done, user,
							       status);
				}
				continue;
			}
			status = envelope_grow_toward(probe.required,
						      &sink_capacity,
						      &sink_rounds,
						      ENVELOPE_SINK_ROUNDS);
			if (status != KERNEL_STATUS_OK) {
				return envelope_finish(plan, done, user,
						       status);
			}
			break;
		}
	}
}

struct envelope_task {
	kernel_env_plan *plan;
	kernel_env_done done;
	void *user;
	uint64_t operation_low;
	uint64_t operation_high;
};

static kernel_status envelope_task_invoke(void *context)
{
	struct envelope_task *task = (struct envelope_task *)context;
	const kernel_status status =
		envelope_run_inline(task->plan, task->done, task->user,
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
	if (!envelope_plan_live(plan) ||
	    (scheduler != nullptr && done == nullptr)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	kernel_envelope *env = plan->env;
	const struct kernel_vocab_id *operation = kernel_vocab_find(
		kernel_vocab_operations, kcount(kernel_vocab_operations),
		plan->operation);
	if (operation == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	if (scheduler == nullptr || scheduler->run == nullptr) {
		return envelope_run_inline(plan, done, user, operation->low,
					   operation->high);
	}
	const karena_mark before_task = karena_mark_here(&env->arena);
	struct envelope_task *task =
		karena_claim(&env->arena, sizeof(*task), _Alignof(max_align_t));
	if (task == nullptr) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	task->plan = plan;
	task->done = done;
	task->user = user;
	task->operation_low = operation->low;
	task->operation_high = operation->high;
	karena_commit(&env->arena);
	const kernel_status scheduled =
		scheduler->run(scheduler->ptr, task, envelope_task_invoke);
	if (scheduled != KERNEL_STATUS_OK) {
		karena_reclaim(&env->arena, before_task);
	}
	return scheduled;
}

kernel_status kernel_env_plan_cancel(kernel_env_plan *plan)
{
	if (!envelope_plan_live(plan)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	plan->cancelled = true;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_response(kernel_env_plan *plan,
				       kernel_slice *out_response)
{
	if (!envelope_plan_live(plan) || out_response == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_response = (kernel_slice){ plan->response, plan->response_length };
	return plan->outcome;
}

kernel_status kernel_env_plan_read_word(kernel_env_plan *plan, uint16_t param,
					size_t index, uint64_t *out_value)
{
	if (out_value == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = envelope_out_node(plan, true, param, index);
	if (node == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_value = node->value_low;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_read_bytes(kernel_env_plan *plan, uint16_t param,
					 size_t index, kernel_out *out)
{
	if (out == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = envelope_out_node(plan, false, param, index);
	if (node == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	return envelope_copy_out(node, out);
}

kernel_status kernel_env_plan_borrow_bytes(kernel_env_plan *plan,
					   uint16_t param, size_t index,
					   kernel_slice *out)
{
	if (out == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *node = envelope_out_node(plan, false, param, index);
	if (node == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (node->byte_length > SIZE_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	*out = (kernel_slice){ node->bytes, (size_t)node->byte_length };
	return KERNEL_STATUS_OK;
}

static const stdk_node *envelope_manifest_group(kernel_env_plan *plan,
						size_t entry)
{
	if (!envelope_plan_live(plan) || plan->outcome != KERNEL_STATUS_OK ||
	    !plan->manifest || plan->manifest_groups == nullptr) {
		return nullptr;
	}
	const stdk_node *group = plan->manifest_groups;
	size_t at = 0;
	if (plan->manifest_cursor != nullptr &&
	    entry >= plan->manifest_cursor_entry) {
		group = plan->manifest_cursor;
		at = plan->manifest_cursor_entry;
	}
	for (; at < entry; at++) {
		if (group == nullptr) {
			return nullptr;
		}
		group = group->next;
	}
	if (group == nullptr) {
		return nullptr;
	}
	plan->manifest_cursor = group;
	plan->manifest_cursor_entry = entry;
	return group;
}

static bool envelope_node_matches(const struct kernel_vocab_param_entry *meta,
				  uint16_t family, uint32_t ordinal)
{
	return (meta != nullptr && family == meta->family &&
		ordinal == meta->ordinal) != 0;
}

static void envelope_node_selector(const stdk_node *node, uint16_t *out_family,
				   uint32_t *out_ordinal)
{
	const uint64_t selector = node->value_high;
	*out_family = (uint16_t)((selector >> 48) & 0xFFFFU);
	*out_ordinal = (uint32_t)((selector >> 16) & 0xFFFFFFFFU);
}

kernel_status envelope_manifest_entry_read(kernel_env_plan *plan, size_t entry,
					   kernel_slice *name,
					   kernel_slice *link,
					   const uint16_t *word_params,
					   uint64_t *word_values,
					   size_t word_count)
{
	if (word_count > ENVELOPE_MANIFEST_WORD_MAX) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const stdk_node *group = envelope_manifest_group(plan, entry);
	if (group == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	const struct kernel_vocab_param_entry *name_meta =
		kernel_vocab_param_find(KERNEL_PARAM_ENTRY_NAME);
	const struct kernel_vocab_param_entry *link_meta =
		kernel_vocab_param_find(KERNEL_PARAM_ENTRY_LINK_NAME);
	const struct kernel_vocab_param_entry
		*word_metas[ENVELOPE_MANIFEST_WORD_MAX];
	for (size_t index = 0; index < word_count; index++) {
		word_metas[index] = kernel_vocab_param_find(word_params[index]);
	}
	const stdk_node *name_node = nullptr;
	const stdk_node *link_node = nullptr;
	const stdk_node *word_nodes[ENVELOPE_MANIFEST_WORD_MAX] = { 0 };
	for (const stdk_node *node = group->child; node != nullptr;
	     node = node->next) {
		uint16_t family = 0;
		uint32_t ordinal = 0;
		envelope_node_selector(node, &family, &ordinal);
		if (envelope_node_matches(name_meta, family, ordinal)) {
			if (name_node == nullptr) {
				name_node = node;
			}
		} else if (envelope_node_matches(link_meta, family, ordinal)) {
			if (link_node == nullptr) {
				link_node = node;
			}
		} else {
			for (size_t index = 0; index < word_count; index++) {
				if (word_nodes[index] == nullptr &&
				    envelope_node_matches(word_metas[index],
							  family, ordinal)) {
					word_nodes[index] = node;
					break;
				}
			}
		}
	}
	if (name_node == nullptr || link_node == nullptr ||
	    name_node->byte_length > SIZE_MAX ||
	    link_node->byte_length > SIZE_MAX) {
		return name_node == nullptr || link_node == nullptr ?
			       KERNEL_STATUS_INVALID_CALL :
			       KERNEL_STATUS_RESOURCE_LIMIT;
	}
	*name = (kernel_slice){ name_node->bytes,
				(size_t)name_node->byte_length };
	*link = (kernel_slice){ link_node->bytes,
				(size_t)link_node->byte_length };
	for (size_t index = 0; index < word_count; index++) {
		if (word_nodes[index] == nullptr) {
			return KERNEL_STATUS_INVALID_CALL;
		}
		word_values[index] = word_nodes[index]->value_low;
	}
	return KERNEL_STATUS_OK;
}

kernel_status kernel_env_plan_manifest_begin(kernel_env_plan *plan,
					     size_t *out_entries)
{
	if (out_entries == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (!envelope_plan_live(plan) || plan->outcome != KERNEL_STATUS_OK ||
	    !plan->manifest) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	size_t count = 0;
	for (const stdk_node *group = plan->manifest_groups; group != nullptr;
	     group = group->next) {
		count++;
	}
	*out_entries = count;
	return KERNEL_STATUS_OK;
}
