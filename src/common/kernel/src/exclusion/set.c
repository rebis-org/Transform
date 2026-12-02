#include <string.h>

#include "exclusion.h"

static bool set_chain_required(const struct kernel_exclusion_program *program,
			       const uint16_t *chain, size_t length)
{
	bool on_chain[KERNEL_EXCLUSION_MAX_NODES] = { false };
	for (size_t index = 0; index < length; index++) {
		on_chain[chain[index]] = true;
	}
	uint16_t pending[KERNEL_EXCLUSION_MAX_NODES];
	size_t pending_count = 0;
	bool seen[KERNEL_EXCLUSION_MAX_NODES] = { false };
	pending[pending_count++] = program->start;
	seen[program->start] = true;
	while (pending_count > 0) {
		const uint16_t state = pending[--pending_count];
		const struct kernel_exclusion_node *node =
			&program->nodes[state];
		if (node->op == KN_MATCH) {
			return false;
		}
		if (on_chain[state]) {
			continue;
		}
		const uint16_t outs[2] = { node->out, node->out1 };
		for (size_t side = 0; side < 2; side++) {
			if (outs[side] != UINT16_MAX &&
			    outs[side] < KERNEL_EXCLUSION_MAX_NODES &&
			    !seen[outs[side]]) {
				seen[outs[side]] = true;
				pending[pending_count++] = outs[side];
			}
		}
	}
	return true;
}

static size_t
set_required_substring(const struct kernel_exclusion_program *program,
		       uint8_t *out_bytes, size_t out_capacity)
{
	uint16_t indegree[KERNEL_EXCLUSION_MAX_NODES] = { 0 };
	bool char_predecessor[KERNEL_EXCLUSION_MAX_NODES] = { false };
	for (size_t index = 0; index < program->count; index++) {
		const struct kernel_exclusion_node *node =
			&program->nodes[index];
		const uint16_t outs[2] = { node->out, node->out1 };
		for (size_t side = 0; side < 2; side++) {
			if (outs[side] != UINT16_MAX &&
			    outs[side] < program->count) {
				indegree[outs[side]]++;
				char_predecessor[outs[side]] = node->op ==
							       KN_CHAR;
			}
		}
	}
	size_t best_length = 0;
	for (size_t index = 0; index < program->count; index++) {
		const struct kernel_exclusion_node *node =
			&program->nodes[index];
		if (node->op != KN_CHAR ||
		    (indegree[index] == 1 && char_predecessor[index])) {
			continue;
		}
		uint16_t chain[KERNEL_EXCLUSION_MAX_NODES];
		size_t length = 0;
		uint16_t cursor = (uint16_t)index;
		while (cursor < program->count &&
		       program->nodes[cursor].op == KN_CHAR) {
			if (length == out_capacity) {
				length = 0;
				break;
			}
			chain[length++] = cursor;
			const uint16_t next = program->nodes[cursor].out;
			if (next >= program->count ||
			    program->nodes[next].op != KN_CHAR ||
			    indegree[next] != 1) {
				break;
			}
			cursor = next;
		}
		if (length > best_length &&
		    set_chain_required(program, chain, length)) {
			best_length = length;
			for (size_t step = 0; step < length; step++) {
				out_bytes[step] =
					program->nodes[chain[step]].ch;
			}
		}
	}
	return best_length;
}

#define SET_EDGE_NONE UINT16_MAX

static uint16_t set_edge_find(const struct kernel_exclusion_set *set,
			      uint16_t node, uint8_t byte)
{
	if (set->built != 0) {
		uint16_t low = set->nodes[node].edge_head;
		uint16_t high = (uint16_t)(low + set->nodes[node].edge_count);
		while (low < high) {
			const uint16_t mid =
				(uint16_t)(low + ((high - low) / 2));
			if (set->edges[mid].byte < byte) {
				low = (uint16_t)(mid + 1);
			} else {
				high = mid;
			}
		}
		return low < (uint16_t)(set->nodes[node].edge_head +
					set->nodes[node].edge_count) &&
				       set->edges[low].byte == byte ?
			       set->edges[low].node :
			       SET_EDGE_NONE;
	}
	for (uint16_t index = set->nodes[node].edge_head;
	     index != SET_EDGE_NONE; index = set->edges[index].next) {
		if (set->edges[index].byte == byte) {
			return set->edges[index].node;
		}
	}
	return SET_EDGE_NONE;
}

static uint16_t set_goto_create(struct kernel_exclusion_set *set, uint16_t node,
				uint8_t byte)
{
	uint16_t hit = set_edge_find(set, node, byte);
	if (hit != SET_EDGE_NONE) {
		return hit;
	}
	if (set->node_count >= KERNEL_EXCLUSION_SET_MAX_NODES ||
	    set->edge_count >= KERNEL_EXCLUSION_SET_MAX_EDGES) {
		return SET_EDGE_NONE;
	}
	struct kernel_exclusion_set_edge *edge = &set->edges[set->edge_count];
	edge->byte = byte;
	edge->reserved = 0;
	edge->node = set->node_count;
	edge->next = set->nodes[node].edge_head;
	set->nodes[node].edge_head = set->edge_count;
	struct kernel_exclusion_set_node *child = &set->nodes[set->node_count];
	child->edge_head = SET_EDGE_NONE;
	child->edge_count = 0;
	child->failure = 0;
	child->output = 0;
	set->node_count++;
	set->edge_count++;
	return (uint16_t)(set->node_count - 1);
}

kernel_status kernel_exclusion_set_reset(struct kernel_exclusion_set *set)
{
	if (set == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	memset(set, 0, sizeof(*set));
	set->nodes[0].edge_head = SET_EDGE_NONE;
	set->node_count = 1;
	return KERNEL_STATUS_OK;
}

kernel_status
kernel_exclusion_set_add(struct kernel_exclusion_set *set,
			 const struct kernel_exclusion_program *program)
{
	if (set == NULL || program == NULL || set->built != 0) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (set->rule_count >= KERNEL_EXCLUSION_SET_MAX_RULES) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}

	if (set->rule_count > 0 &&
	    (set->case_insensitive != 0) != (program->case_insensitive != 0)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	set->case_insensitive = program->case_insensitive;
	const uint64_t rule_bit = UINT64_C(1) << set->rule_count;
	uint8_t bytes[KERNEL_EXCLUSION_MAX_PATTERN];
	const size_t length =
		set_required_substring(program, bytes, sizeof(bytes));
	if (length == 0) {
		set->always |= rule_bit;
		set->rule_count++;
		return KERNEL_STATUS_OK;
	}
	uint16_t current = 0;
	for (size_t index = 0; index < length; index++) {
		current = set_goto_create(set, current, bytes[index]);
		if (current == SET_EDGE_NONE) {
			return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
		}
	}
	set->nodes[current].output |= rule_bit;
	set->rule_count++;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_exclusion_set_build(struct kernel_exclusion_set *set)
{
	if (set == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (set->built != 0) {
		return KERNEL_STATUS_OK;
	}
	uint16_t queue[KERNEL_EXCLUSION_SET_MAX_NODES];
	size_t head = 0;
	size_t tail = 0;
	for (uint16_t index = set->nodes[0].edge_head; index != SET_EDGE_NONE;
	     index = set->edges[index].next) {
		const uint16_t child = set->edges[index].node;
		set->nodes[child].failure = 0;
		queue[tail++] = child;
	}
	while (head < tail) {
		const uint16_t state = queue[head++];
		const struct kernel_exclusion_set_node *node =
			&set->nodes[state];
		set->nodes[state].output |= set->nodes[node->failure].output;
		for (uint16_t index = node->edge_head; index != SET_EDGE_NONE;
		     index = set->edges[index].next) {
			const uint16_t child = set->edges[index].node;
			uint16_t candidate = node->failure;
			uint16_t target = SET_EDGE_NONE;
			for (;;) {
				target = set_edge_find(set, candidate,
						       set->edges[index].byte);
				if (target != SET_EDGE_NONE || candidate == 0) {
					break;
				}
				candidate = set->nodes[candidate].failure;
			}
			set->nodes[child].failure =
				(uint16_t)(target != SET_EDGE_NONE &&
							   target != child ?
						   target :
						   0);
			queue[tail++] = child;
		}
	}
	{
		uint16_t offsets[KERNEL_EXCLUSION_SET_MAX_NODES] = { 0 };
		uint16_t total = 0;
		for (uint16_t node = 0; node < set->node_count; node++) {
			offsets[node] = total;
			for (uint16_t index = set->nodes[node].edge_head;
			     index != SET_EDGE_NONE;
			     index = set->edges[index].next) {
				total++;
			}
		}
		struct kernel_exclusion_set_edge
			sorted[KERNEL_EXCLUSION_SET_MAX_EDGES];
		for (uint16_t node = 0; node < set->node_count; node++) {
			struct kernel_exclusion_set_edge run[256];
			uint16_t count = 0;
			for (uint16_t index = set->nodes[node].edge_head;
			     index != SET_EDGE_NONE;
			     index = set->edges[index].next) {
				run[count++] = set->edges[index];
			}
			for (uint16_t i = 1; i < count; i++) {
				const struct kernel_exclusion_set_edge key =
					run[i];
				uint16_t j = i;
				while (j > 0 && run[j - 1].byte > key.byte) {
					run[j] = run[j - 1];
					j--;
				}
				run[j] = key;
			}
			memcpy(&sorted[offsets[node]], run,
			       count * sizeof(*run));
			set->nodes[node].edge_head = offsets[node];
			set->nodes[node].edge_count = count;
		}
		memcpy(set->edges, sorted,
		       set->edge_count * sizeof(*set->edges));
	}
	memset(set->root_goto, SET_EDGE_NONE, sizeof(set->root_goto));
	const uint16_t first = set->nodes[0].edge_head;
	for (uint16_t index = 0; index < set->nodes[0].edge_count &&
				 first + index < KERNEL_EXCLUSION_SET_MAX_EDGES;
	     index++) {
		const uint16_t edge = (uint16_t)(first + index);
		set->root_goto[set->edges[edge].byte] = set->edges[edge].node;
	}
	set->built = 1;
	return KERNEL_STATUS_OK;
}

kernel_status
kernel_exclusion_set_candidates(const struct kernel_exclusion_set *set,
				kernel_slice text, uint64_t *out_mask)
{
	const char *bytes = (const char *)(const void *)text.ptr;
	const size_t text_length = text.len;
	if (set == NULL || (bytes == NULL && text_length > 0) ||
	    out_mask == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (set->built == 0) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint64_t mask = set->always;
	uint16_t current = 0;
	const bool fold = set->case_insensitive != 0;
	for (size_t index = 0; index < text_length; index++) {
		const uint8_t byte = re_fold((uint8_t)bytes[index], fold);
		for (;;) {
			const uint16_t hit =
				current == 0 ?
					set->root_goto[byte] :
					set_edge_find(set, current, byte);
			if (hit != SET_EDGE_NONE) {
				current = hit;
				break;
			}
			if (current == 0) {
				break;
			}
			current = set->nodes[current].failure;
		}
		mask |= set->nodes[current].output;
	}
	*out_mask = mask;
	return KERNEL_STATUS_OK;
}
