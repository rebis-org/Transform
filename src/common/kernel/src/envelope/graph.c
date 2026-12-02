#include <string.h>

#include "envelope.h"
#include "stdk.h"

struct envelope_chain {
	stdk_node *head;
	stdk_node *tail;
};

static stdk_node *envelope_node(kernel_envelope *env, uint64_t id_low,
				uint64_t id_high)
{
	stdk_node *node =
		karena_claim(&env->arena, sizeof(*node), _Alignof(max_align_t));
	if (node == nullptr) {
		return nullptr;
	}
	memset(node, 0, sizeof(*node));
	node->structure_size = sizeof(*node);
	node->id.low = id_low;
	node->id.high = id_high;
	return node;
}

static void envelope_append(struct envelope_chain *chain, stdk_node *node)
{
	if (chain->tail == nullptr) {
		chain->head = node;
	} else {
		chain->tail->next = node;
	}
	chain->tail = node;
}

static kernel_status envelope_link(kernel_envelope *env,
				   struct envelope_chain *chain,
				   uint64_t id_low, uint64_t id_high,
				   stdk_node **out)
{
	stdk_node *node = envelope_node(env, id_low, id_high);
	if (node == nullptr) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	envelope_append(chain, node);
	*out = node;
	return KERNEL_STATUS_OK;
}

static kernel_status envelope_named(kernel_envelope *env,
				    struct envelope_chain *chain, uint16_t kind,
				    stdk_node **out)
{
	const struct kernel_vocab_id *row = kernel_vocab_find(
		kernel_vocab_nodes, kcount(kernel_vocab_nodes), kind);
	if (row == nullptr) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	return envelope_link(env, chain, row->low, row->high, out);
}

static kernel_status envelope_vocab(kernel_envelope *env,
				    struct envelope_chain *chain, uint16_t kind,
				    const struct kernel_vocab_id *rows,
				    size_t count, uint16_t key, stdk_node **out)
{
	const struct kernel_vocab_id *row = kernel_vocab_find(rows, count, key);
	if (row == nullptr) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	kernel_status status = envelope_named(env, chain, kind, out);
	if (status == KERNEL_STATUS_OK) {
		(*out)->value_low = row->low;
		(*out)->value_high = row->high;
	}
	return status;
}

static kernel_status envelope_selector(kernel_envelope *env,
				       struct envelope_chain *chain,
				       uint16_t family, uint32_t ordinal,
				       uint8_t representation,
				       uint8_t cardinality, uint8_t direction,
				       uint8_t mask, stdk_node **out)
{
	kernel_status status =
		envelope_named(env, chain, KERNEL_NODE_PARAMETER, out);
	if (status == KERNEL_STATUS_OK) {
		(*out)->value_high =
			kernel_vocab_selector(family, ordinal, representation,
					      cardinality, direction, mask);
	}
	return status;
}

static kernel_status envelope_protocol_scalar(kernel_envelope *env,
					      struct envelope_chain *chain,
					      uint32_t ordinal, uint64_t value)
{
	stdk_node *node = nullptr;
	const kernel_status status = envelope_selector(
		env, chain, KERNEL_FAMILY_PROTOCOL, ordinal,
		KERNEL_REPR_SCALAR_WORDS, KERNEL_CARD_SINGLETON, KERNEL_DIR_IN,
		KERNEL_CMD_ALL, &node);
	if (status == KERNEL_STATUS_OK) {
		node->value_low = value;
	}
	return status;
}

static kernel_status envelope_entry_node(kernel_envelope *env,
					 struct envelope_chain *chain,
					 stdk_node *entry_head)
{
	const struct kernel_vocab_param_entry *meta =
		kernel_vocab_param_find(KERNEL_PARAM_ARCHIVE_ENTRY);
	if (meta == nullptr) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	stdk_node *node = nullptr;
	kernel_status status = envelope_selector(
		env, chain, meta->family, meta->ordinal, KERNEL_REPR_NODE_CHAIN,
		KERNEL_CARD_REPEATED, meta->direction, meta->mask, &node);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	node->child = entry_head;
	return KERNEL_STATUS_OK;
}

static kernel_status envelope_build_param_slots(kernel_envelope *env,
						kernel_env_plan *plan,
						struct envelope_chain *chain)
{
	struct envelope_chain entry = { 0 };
	for (size_t index = 0; index < plan->slot_count; index++) {
		const struct kernel_env_param_slot *slot = &plan->slots[index];
		const struct envelope_slot_traits *traits =
			envelope_traits(slot->spec.op);
		if (traits == nullptr) {
			return KERNEL_STATUS_INTERNAL_FAILURE;
		}
		if (traits->scope == ENVELOPE_SCOPE_BOUNDARY) {
			if (slot->spec.op == KERNEL_ENVELOPE_ENTRY_BEGIN) {
				entry = (struct envelope_chain){ 0 };
				continue;
			}
			const kernel_status status =
				envelope_entry_node(env, chain, entry.head);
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
		if (meta == nullptr) {
			return KERNEL_STATUS_INTERNAL_FAILURE;
		}
		stdk_node *node = nullptr;
		kernel_status status = envelope_selector(
			env,
			traits->scope == ENVELOPE_SCOPE_ENTRY ? &entry : chain,
			meta->family, meta->ordinal, traits->repr,
			traits->cardinality, meta->direction, meta->mask,
			&node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (traits->repr == KERNEL_REPR_SCALAR_WORDS) {
			node->value_low = slot->spec.word;
		} else if (traits->repr == KERNEL_REPR_BYTES) {
			uint8_t *copy = nullptr;
			if (slot->spec.bytes.len > 0) {
				copy = karena_claim(&env->arena,
						    slot->spec.bytes.len, 1);
				if (copy == nullptr) {
					return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
				}
				memcpy(copy, slot->spec.bytes.ptr,
				       slot->spec.bytes.len);
			}
			node->bytes = copy;
			node->byte_capacity = slot->spec.bytes.len;
			node->byte_length = slot->spec.bytes.len;
		}
	}
	return KERNEL_STATUS_OK;
}

kernel_status envelope_build_request(kernel_envelope *env,
				     kernel_env_plan *plan, uint8_t *sink,
				     uint64_t sink_capacity,
				     stdk_node **out_head)
{
	*out_head = nullptr;
	struct envelope_chain chain = { 0 };
	stdk_node *node = nullptr;
	kernel_status status = envelope_vocab(env, &chain, KERNEL_NODE_PROFILE,
					      kernel_vocab_profiles,
					      kcount(kernel_vocab_profiles),
					      plan->profile, &node);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (plan->operation == KERNEL_OP_QUERY && plan->target != 0) {
		status = envelope_vocab(env, &chain, KERNEL_NODE_TARGET_COMMAND,
					kernel_vocab_operations,
					kcount(kernel_vocab_operations),
					plan->target, &node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	status = envelope_named(env, &chain, KERNEL_NODE_SOURCE, &node);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (plan->source.len > 0) {
		if (plan->source_borrowed) {
			const union {
				const uint8_t *source;
				uint8_t *bytes;
			} borrowed = { .source = plan->source.ptr };

			node->bytes = borrowed.bytes;
		} else {
			uint8_t *copy =
				karena_claim(&env->arena, plan->source.len, 1);
			if (copy == nullptr) {
				return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
			}
			memcpy(copy, plan->source.ptr, plan->source.len);
			node->bytes = copy;
		}
		node->byte_capacity = plan->source.len;
		node->byte_length = plan->source.len;
	}
	if (plan->sink_capacity != 0) {
		status = envelope_named(env, &chain, KERNEL_NODE_SINK, &node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		node->bytes = sink;
		node->byte_capacity = sink_capacity;
	}
	status = envelope_protocol_scalar(
		env, &chain, KERNEL_ORD_PROTOCOL_RESOURCE_CAPABILITIES,
		plan->capabilities);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (plan->provider != 0) {
		status = envelope_protocol_scalar(env, &chain,
						  KERNEL_ORD_PROTOCOL_PROVIDER,
						  plan->provider);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	bool has_crypto = false;
	for (size_t index = 0; index < plan->slot_count; index++) {
		const struct kernel_vocab_param_entry *meta =
			kernel_vocab_param_find(plan->slots[index].spec.param);
		if (meta != nullptr && meta->family == KERNEL_FAMILY_CRYPTO) {
			has_crypto = true;
			break;
		}
	}
	if (has_crypto) {
		status = envelope_vocab(env, &chain,
					KERNEL_NODE_CRYPTO_PROFILE_PARAM,
					kernel_vocab_profiles,
					kcount(kernel_vocab_profiles),
					KERNEL_PROFILE_CRYPTO, &node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	if (plan->delivery_mode != 0) {
		status = envelope_protocol_scalar(
			env, &chain, KERNEL_ORD_PROTOCOL_DELIVERY_MODE,
			plan->delivery_mode);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	status = envelope_build_param_slots(env, plan, &chain);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (plan->budget != 0) {
		status = envelope_protocol_scalar(
			env, &chain, KERNEL_ORD_PROTOCOL_RESOURCE_LIMIT,
			plan->budget);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	const uint16_t effective = plan->operation == KERNEL_OP_QUERY ?
					   plan->target :
					   plan->operation;
	if (plan->planning_bound != 0 && effective == KERNEL_OP_WRITE) {
		status = envelope_named(env, &chain, KERNEL_NODE_PLANNING_BOUND,
					&node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		node->value_low = plan->planning_bound;
	}
	*out_head = chain.head;
	return KERNEL_STATUS_OK;
}

kernel_status envelope_build_response(kernel_envelope *env,
				      struct envelope_response_chain *chain)
{
	chain->response = envelope_node(env, 0, 0);
	chain->diagnostic_root = envelope_node(env, 0, 0);
	if (chain->response == nullptr || chain->diagnostic_root == nullptr) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	struct envelope_chain diagnostics = { 0 };
	for (size_t index = 0; index < kcount(kernel_vocab_diagnostics);
	     index++) {
		stdk_node *node =
			envelope_node(env, kernel_vocab_diagnostics[index].low,
				      kernel_vocab_diagnostics[index].high);
		if (node == nullptr) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		chain->diagnostics[index] = node;
		envelope_append(&diagnostics, node);
	}
	chain->diagnostic_root->child = diagnostics.head;
	return KERNEL_STATUS_OK;
}

static kernel_status envelope_output_node(kernel_envelope *env,
					  struct kernel_env_param_slot *slot,
					  stdk_node **out)
{
	*out = nullptr;
	const struct envelope_slot_traits *traits =
		envelope_traits(slot->spec.op);
	if (traits == nullptr || traits->request ||
	    traits->scope == ENVELOPE_SCOPE_BOUNDARY) {
		return KERNEL_STATUS_OK;
	}
	const struct kernel_vocab_param_entry *meta =
		kernel_vocab_param_find(slot->spec.param);
	if (meta == nullptr) {
		return KERNEL_STATUS_INTERNAL_FAILURE;
	}
	struct envelope_chain chain = { 0 };
	stdk_node *node = nullptr;
	kernel_status status = envelope_selector(
		env, &chain, meta->family, meta->ordinal, traits->repr,
		traits->cardinality, KERNEL_DIR_OUT, meta->mask, &node);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (traits->repr == KERNEL_REPR_BYTES) {
		uint8_t *bytes =
			karena_claim(&env->arena, slot->spec.bytes.len, 1);
		if (bytes == nullptr) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		node->bytes = bytes;
		node->byte_capacity = slot->spec.bytes.len;
	}
	*out = node;
	return KERNEL_STATUS_OK;
}

kernel_status envelope_build_response_groups(kernel_envelope *env,
					     kernel_env_plan *plan,
					     stdk_node *response)
{
	struct envelope_chain groups = { 0 };
	for (size_t entry = 0; entry < plan->manifest_entries; entry++) {
		stdk_node *group = envelope_node(env, 0, 0);
		if (group == nullptr) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
		struct envelope_chain rows = { 0 };
		for (size_t index = 0; index < plan->slot_count; index++) {
			stdk_node *node = nullptr;
			const kernel_status status = envelope_output_node(
				env, &plan->slots[index], &node);
			if (status != KERNEL_STATUS_OK) {
				return status;
			}
			if (node != nullptr) {
				envelope_append(&rows, node);
			}
		}
		group->child = rows.head;
		envelope_append(&groups, group);
	}
	response->child = groups.head;
	plan->manifest_groups = groups.head;
	plan->manifest_cursor = nullptr;
	plan->manifest_cursor_entry = 0;
	return KERNEL_STATUS_OK;
}

kernel_status envelope_build_response_params(kernel_envelope *env,
					     kernel_env_plan *plan,
					     stdk_node *response)
{
	if (plan->manifest) {
		return envelope_build_response_groups(env, plan, response);
	}
	struct envelope_chain chain = { 0 };
	for (size_t index = 0; index < plan->slot_count; index++) {
		struct kernel_env_param_slot *slot = &plan->slots[index];
		stdk_node *node = nullptr;
		const kernel_status status =
			envelope_output_node(env, slot, &node);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		if (node == nullptr) {
			continue;
		}
		slot->bound = node;
		envelope_append(&chain, node);
	}
	response->child = chain.head;
	return KERNEL_STATUS_OK;
}

stdk_node *
envelope_build_diagnostic(const struct envelope_response_chain *chain,
			  uint16_t id)
{
	const struct kernel_vocab_id *row = kernel_vocab_find(
		kernel_vocab_diagnostics, kcount(kernel_vocab_diagnostics), id);
	return row == nullptr ?
		       nullptr :
		       chain->diagnostics[row - kernel_vocab_diagnostics];
}
