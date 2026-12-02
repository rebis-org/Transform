#include <string.h>
#include "env.h"
#include "stdk.h"

static stdk_node *env_node(kernel_env *env, uint64_t id_low, uint64_t id_high)
{
	stdk_node *node = env_bump(env, sizeof(*node), 8);
	if (node == NULL) {
		return NULL;
	}
	memset(node, 0, sizeof(*node));
	node->structure_size = sizeof(*node);
	node->id.low = id_low;
	node->id.high = id_high;
	return node;
}

static stdk_node *env_named_node(kernel_env *env, uint16_t kind)
{
	const struct kernel_vocab_id *row = kernel_vocab_find(
		kernel_vocab_nodes, kcount(kernel_vocab_nodes), kind);
	return row == NULL ? NULL : env_node(env, row->low, row->high);
}

static void env_link(stdk_node **head, stdk_node **tail, stdk_node *node)
{
	if (*tail == NULL) {
		*head = node;
	} else {
		(*tail)->next = node;
	}
	*tail = node;
}

static stdk_node *env_selector_node(kernel_env *env, uint16_t family,
				    uint32_t ordinal, uint8_t representation,
				    uint8_t cardinality, uint8_t direction,
				    uint8_t mask)
{
	stdk_node *node = env_named_node(env, KERNEL_NODE_PARAMETER);
	if (node == NULL) {
		return NULL;
	}
	node->value_high = kernel_vocab_selector(
		family, ordinal, representation, cardinality, direction, mask);
	return node;
}

static stdk_node *env_protocol_scalar(kernel_env *env, stdk_node **head,
				      stdk_node **tail, uint32_t ordinal,
				      uint64_t value)
{
	stdk_node *node = env_selector_node(env, KERNEL_FAMILY_PROTOCOL,
					    ordinal, KERNEL_REPR_SCALAR_WORDS,
					    KERNEL_CARD_SINGLETON,
					    KERNEL_DIR_IN, KERNEL_CMD_ALL);
	if (node == NULL) {
		return NULL;
	}
	node->value_low = value;
	env_link(head, tail, node);
	return node;
}

static const struct kernel_vocab_param_entry *env_entry_meta(void)
{
	for (size_t index = 0; index < kcount(kernel_vocab_params); index++) {
		if (kernel_vocab_params[index].kind == KERNEL_KIND_ENTRY) {
			return &kernel_vocab_params[index];
		}
	}
	return NULL;
}

static stdk_node *env_param_node(kernel_env *env,
				 const struct kernel_vocab_param_entry *meta,
				 uint8_t representation, uint8_t cardinality)
{
	return env_selector_node(env, meta->family, meta->ordinal,
				 representation, cardinality, meta->direction,
				 meta->mask);
}

static kernel_status env_build_entry(kernel_env *env, stdk_node *entry_head,
				     stdk_node **head, stdk_node **tail)
{
	const struct kernel_vocab_param_entry *meta = env_entry_meta();
	if (meta == NULL) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	stdk_node *node = env_param_node(env, meta, KERNEL_REPR_NODE_CHAIN,
					 KERNEL_CARD_REPEATED);
	if (node == NULL) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	node->child = entry_head;
	env_link(head, tail, node);
	return KERNEL_STATUS_OK;
}

static kernel_status env_build_param_slots(kernel_env *env,
					   kernel_env_plan *plan,
					   stdk_node **head, stdk_node **tail)
{
	stdk_node *entry_head = NULL;
	stdk_node *entry_tail = NULL;
	for (size_t index = 0; index < plan->slot_count; index++) {
		const struct kernel_env_param_slot *slot = &plan->slots[index];
		const struct env_slot_traits *traits =
			env_traits(slot->spec.op);
		if (traits == NULL) {
			return KERNEL_STATUS_INTERNAL_FAILURE;
		}
		if (traits->scope == ENV_SCOPE_BOUNDARY) {
			if (slot->spec.op == KERNEL_ENV_ENTRY_BEGIN) {
				entry_head = NULL;
				entry_tail = NULL;
				continue;
			}
			const kernel_status status =
				env_build_entry(env, entry_head, head, tail);
			if (status != KERNEL_STATUS_OK) {
				return status;
			}
			continue;
		}
		if (!traits->request) {
			continue;
		}
		const struct kernel_vocab_param_entry *meta =
			kernel_vocab_param_find(slot->spec.param);
		if (meta == NULL) {
			return KERNEL_STATUS_INTERNAL_FAILURE;
		}
		stdk_node *node = env_param_node(env, meta, traits->repr,
						 traits->cardinality);
		if (node == NULL) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		if (traits->repr == KERNEL_REPR_SCALAR_WORDS) {
			node->value_low = slot->spec.word;
		} else if (traits->repr == KERNEL_REPR_BYTES) {
			uint8_t *copy = NULL;
			if (slot->spec.bytes.len > 0) {
				copy = env_bump(env, slot->spec.bytes.len, 1);
				if (copy == NULL) {
					return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
				}
				memcpy(copy, slot->spec.bytes.ptr,
				       slot->spec.bytes.len);
			}
			node->bytes = copy;
			node->byte_capacity = slot->spec.bytes.len;
			node->byte_length = slot->spec.bytes.len;
		}
		if (traits->scope == ENV_SCOPE_ENTRY) {
			env_link(&entry_head, &entry_tail, node);
		} else {
			env_link(head, tail, node);
		}
	}
	return KERNEL_STATUS_OK;
}

static stdk_node *env_link_named(kernel_env *env, stdk_node **head,
				 stdk_node **tail, uint16_t kind, uint64_t low,
				 uint64_t high)
{
	stdk_node *node = env_named_node(env, kind);
	if (node == NULL) {
		return NULL;
	}
	node->value_low = low;
	node->value_high = high;
	env_link(head, tail, node);
	return node;
}

static stdk_node *env_link_vocab(kernel_env *env, stdk_node **head,
				 stdk_node **tail, uint16_t kind,
				 const struct kernel_vocab_id *rows,
				 size_t count, uint16_t key)
{
	const struct kernel_vocab_id *row = kernel_vocab_find(rows, count, key);
	return row == NULL ? NULL :
			     env_link_named(env, head, tail, kind, row->low,
					    row->high);
}

stdk_node *env_build_request(kernel_env *env, kernel_env_plan *plan,
			     uint8_t *sink, uint64_t sink_capacity)
{
	stdk_node *head = NULL;
	stdk_node *tail = NULL;
	if (env_link_vocab(env, &head, &tail, KERNEL_NODE_PROFILE,
			   kernel_vocab_profiles, kcount(kernel_vocab_profiles),
			   plan->profile) == NULL) {
		return NULL;
	}
	if (plan->operation == KERNEL_OP_QUERY && plan->target != 0 &&
	    env_link_vocab(env, &head, &tail, KERNEL_NODE_TARGET_COMMAND,
			   kernel_vocab_operations,
			   kcount(kernel_vocab_operations),
			   plan->target) == NULL) {
		return NULL;
	}
	stdk_node *node = env_named_node(env, KERNEL_NODE_SOURCE);
	if (node == NULL) {
		return NULL;
	}
	if (plan->source.len > 0) {
		if (plan->source_borrowed) {
			const union {
				const uint8_t *source;
				uint8_t *bytes;
			} borrowed = { .source = plan->source.ptr };

			node->bytes = borrowed.bytes;
		} else {
			uint8_t *copy = env_bump(env, plan->source.len, 1);
			if (copy == NULL) {
				return NULL;
			}
			memcpy(copy, plan->source.ptr, plan->source.len);
			node->bytes = copy;
		}
		node->byte_capacity = plan->source.len;
		node->byte_length = plan->source.len;
	}
	env_link(&head, &tail, node);
	if (plan->sink_capacity != 0) {
		node = env_named_node(env, KERNEL_NODE_SINK);
		if (node == NULL) {
			return NULL;
		}
		node->bytes = sink;
		node->byte_capacity = sink_capacity;
		env_link(&head, &tail, node);
	}
	if (env_protocol_scalar(env, &head, &tail,
				KERNEL_ORD_PROTOCOL_RESOURCE_CAPABILITIES,
				plan->capabilities) == NULL) {
		return NULL;
	}
	bool has_crypto = false;
	for (size_t index = 0; index < plan->slot_count; index++) {
		const struct kernel_vocab_param_entry *meta =
			kernel_vocab_param_find(plan->slots[index].spec.param);
		if (meta != NULL && meta->family == KERNEL_FAMILY_CRYPTO) {
			has_crypto = true;
			break;
		}
	}
	if (has_crypto &&
	    env_link_vocab(env, &head, &tail, KERNEL_NODE_CRYPTO_PROFILE_PARAM,
			   kernel_vocab_profiles, kcount(kernel_vocab_profiles),
			   KERNEL_PROFILE_CRYPTO) == NULL) {
		return NULL;
	}
	if (plan->delivery_mode != 0 &&
	    env_protocol_scalar(env, &head, &tail,
				KERNEL_ORD_PROTOCOL_DELIVERY_MODE,
				plan->delivery_mode) == NULL) {
		return NULL;
	}
	if (env_build_param_slots(env, plan, &head, &tail) !=
	    KERNEL_STATUS_OK) {
		return NULL;
	}
	if (plan->budget != 0 &&
	    env_protocol_scalar(env, &head, &tail,
				KERNEL_ORD_PROTOCOL_RESOURCE_LIMIT,
				plan->budget) == NULL) {
		return NULL;
	}
	const uint16_t effective = plan->operation == KERNEL_OP_QUERY ?
					   plan->target :
					   plan->operation;
	if (plan->planning_bound != 0 && effective == KERNEL_OP_WRITE &&
	    env_link_named(env, &head, &tail, KERNEL_NODE_PLANNING_BOUND,
			   plan->planning_bound, 0) == NULL) {
		return NULL;
	}
	return head;
}

bool env_build_response(kernel_env *env, struct env_response_chain *chain)
{
	chain->response = env_node(env, 0, 0);
	chain->diagnostic_root = env_node(env, 0, 0);
	if (chain->response == NULL || chain->diagnostic_root == NULL) {
		return false;
	}
	stdk_node *tail = NULL;
	for (size_t index = 0; index < kcount(kernel_vocab_diagnostics);
	     index++) {
		stdk_node *node =
			env_node(env, kernel_vocab_diagnostics[index].low,
				 kernel_vocab_diagnostics[index].high);
		if (node == NULL) {
			return false;
		}
		chain->diagnostics[index] = node;
		env_link(&chain->diagnostic_root->child, &tail, node);
	}
	return true;
}

static kernel_status env_output_node(kernel_env *env,
				     struct kernel_env_param_slot *slot,
				     stdk_node **out)
{
	*out = NULL;
	const struct env_slot_traits *traits = env_traits(slot->spec.op);
	if (traits == NULL || traits->request ||
	    traits->scope == ENV_SCOPE_BOUNDARY) {
		return KERNEL_STATUS_OK;
	}
	const struct kernel_vocab_param_entry *meta =
		kernel_vocab_param_find(slot->spec.param);
	if (meta == NULL) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	stdk_node *node = env_selector_node(env, meta->family, meta->ordinal,
					    traits->repr, traits->cardinality,
					    KERNEL_DIR_OUT, meta->mask);
	if (node == NULL) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	if (traits->repr == KERNEL_REPR_BYTES) {
		uint8_t *bytes = env_bump(env, slot->spec.bytes.len, 1);
		if (bytes == NULL) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		node->bytes = bytes;
		node->byte_capacity = slot->spec.bytes.len;
	}
	*out = node;
	return KERNEL_STATUS_OK;
}

kernel_status env_build_response_groups(kernel_env *env, kernel_env_plan *plan,
					stdk_node *response)
{
	stdk_node *head = NULL;
	stdk_node *tail = NULL;
	for (size_t entry = 0; entry < plan->manifest_entries; entry++) {
		stdk_node *group = env_node(env, 0, 0);
		if (group == NULL) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		stdk_node *row_head = NULL;
		stdk_node *row_tail = NULL;
		for (size_t index = 0; index < plan->slot_count; index++) {
			stdk_node *node = NULL;
			const kernel_status status = env_output_node(
				env, &plan->slots[index], &node);
			if (status != KERNEL_STATUS_OK) {
				return status;
			}
			if (node != NULL) {
				env_link(&row_head, &row_tail, node);
			}
		}
		group->child = row_head;
		env_link(&head, &tail, group);
	}
	response->child = head;
	plan->manifest_groups = head;
	return KERNEL_STATUS_OK;
}

kernel_status env_build_response_params(kernel_env *env, kernel_env_plan *plan,
					stdk_node *response)
{
	if (plan->manifest) {
		return env_build_response_groups(env, plan, response);
	}
	stdk_node *tail = NULL;
	for (size_t index = 0; index < plan->slot_count; index++) {
		struct kernel_env_param_slot *slot = &plan->slots[index];
		stdk_node *node = NULL;
		const kernel_status status = env_output_node(env, slot, &node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (node == NULL) {
			continue;
		}
		slot->bound = node;
		env_link(&response->child, &tail, node);
	}
	return KERNEL_STATUS_OK;
}
