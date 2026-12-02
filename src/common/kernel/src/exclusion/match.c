#include <string.h>

#include "exclusion.h"

static inline void re_push(uint16_t *pending, size_t *pending_count,
			   uint32_t *stamps, uint16_t index, uint32_t stamp)
{
	if (stamps[index] != stamp) {
		stamps[index] = stamp;
		pending[(*pending_count)++] = index;
	}
}

static inline void re_merge_states(uint16_t *list, size_t *count,
				   const uint16_t *cached, size_t cached_count,
				   uint32_t *stamps, uint32_t stamp)
{
	for (size_t index = 0; index < cached_count; index++) {
		const uint16_t state = cached[index];
		if (stamps[state] != stamp) {
			stamps[state] = stamp;
			list[(*count)++] = state;
		}
	}
}

static inline void re_add_state(const struct kernel_exclusion_program *prog,
				uint16_t *list, size_t *count, uint16_t index,
				size_t position, bool at_end, uint32_t *stamps,
				uint32_t stamp)
{
	uint16_t pending[KERNEL_EXCLUSION_MAX_NODES];
	size_t pending_count = 0;
	re_push(pending, &pending_count, stamps, index, stamp);
	for (size_t scanned = 0; scanned < pending_count; scanned++) {
		const uint16_t state = pending[scanned];
		const struct kernel_exclusion_node *node = &prog->nodes[state];
		if (node->op == KN_SPLIT) {
			re_push(pending, &pending_count, stamps, node->out,
				stamp);
			re_push(pending, &pending_count, stamps, node->out1,
				stamp);
		} else if (node->op == KN_ASSERT_BEGIN) {
			if (position == 0) {
				re_push(pending, &pending_count, stamps,
					node->out, stamp);
			}
		} else if (node->op == KN_ASSERT_END) {
			if (at_end) {
				re_push(pending, &pending_count, stamps,
					node->out, stamp);
			}
		} else if (node->op == KN_NOP) {
			re_push(pending, &pending_count, stamps, node->out,
				stamp);
		} else {
			list[(*count)++] = state;
		}
	}
}

static const char *re_next_start(const char *text, size_t offset, size_t length,
				 bool fold, const kbits start_bytes,
				 bool start_any)
{
	if (start_any) {
		return offset < length ? text + offset : NULL;
	}
	for (size_t index = offset; index < length; index++) {
		const uint8_t ch = re_fold((uint8_t)text[index], fold);
		if (kbits_has(start_bytes, ch)) {
			return text + index;
		}
	}
	return NULL;
}

static bool re_literal_scan(const struct kernel_exclusion_program *program,
			    const char *text, size_t text_length)
{
	const bool fold = program->case_insensitive != 0;
	const size_t length = program->literal_length;
	if (length == 0 || text_length < length) {
		return false;
	}
	const uint8_t first = program->literal_bytes[0];
	for (size_t offset = 0; offset + length <= text_length; offset++) {
		if (re_fold((uint8_t)text[offset], fold) != first) {
			continue;
		}
		size_t step = 1;
		while (step < length &&
		       re_fold((uint8_t)text[offset + step], fold) ==
			       program->literal_bytes[step]) {
			step++;
		}
		if (step == length) {
			return true;
		}
	}
	return false;
}

kernel_status
kernel_exclusion_matches(const struct kernel_exclusion_program *program,
			 kernel_slice text, bool *out_matches)
{
	const char *bytes = (const char *)(const void *)text.ptr;
	const size_t text_length = text.len;
	if (program == NULL || (bytes == NULL && text_length > 0) ||
	    out_matches == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (program->literal != 0) {
		*out_matches = re_literal_scan(program, bytes, text_length);
		return KERNEL_STATUS_OK;
	}

	uint32_t stamps[KERNEL_EXCLUSION_MAX_NODES];
	memset(stamps, 0, program->count * sizeof(stamps[0]));
	uint32_t stamp = 0;
	uint16_t current[KERNEL_EXCLUSION_MAX_NODES];
	size_t current_count = 0;
	kbits start_bytes = { 0 };
	bool start_any = false;
	bool start_matches_empty = false;
	{
		uint16_t seed[KERNEL_EXCLUSION_MAX_NODES];
		size_t seed_count = 0;
		re_add_state(program, seed, &seed_count, program->start, 0,
			     true, stamps, ++stamp);
		for (size_t index = 0; index < seed_count; index++) {
			const struct kernel_exclusion_node *node =
				&program->nodes[seed[index]];
			switch (node->op) {
			case KN_CHAR:
				kbits_add(start_bytes, node->ch);
				break;
			case KN_CLASS:
				kbits_or(start_bytes, node->class_bitmap);
				break;
			case KN_ANY:
				start_any = true;
				break;
			case KN_MATCH:
				start_matches_empty = true;
				break;
			default:
				break;
			}
		}
	}
	re_add_state(program, current, &current_count, program->start, 0,
		     text_length == 0, stamps, ++stamp);
	uint16_t start_states[KERNEL_EXCLUSION_MAX_NODES];
	size_t start_count = 0;
	re_add_state(program, start_states, &start_count, program->start, 1,
		     false, stamps, ++stamp);
	const bool fold = program->case_insensitive != 0;
	for (size_t position = 0; position < text_length; position++) {
		const uint8_t ch = re_fold((uint8_t)bytes[position], fold);
		const bool last = position + 1 == text_length;
		const uint32_t position_stamp = ++stamp;
		uint16_t next[KERNEL_EXCLUSION_MAX_NODES];
		size_t next_count = 0;
		bool matched = false;
		for (size_t scan = 0; scan < current_count; scan++) {
			const uint16_t state = current[scan];
			const struct kernel_exclusion_node *node =
				&program->nodes[state];
			bool satisfied = false;
			switch (node->op) {
			case KN_CHAR:
				satisfied = ch == node->ch;
				break;
			case KN_ANY:
				satisfied = ch != '\0';
				break;
			case KN_CLASS:
				satisfied = kbits_has(node->class_bitmap, ch);
				break;
			case KN_MATCH:
				matched = true;
				break;
			default:
				break;
			}
			if (satisfied) {
				re_add_state(program, next, &next_count,
					     node->out, position + 1, last,
					     stamps, position_stamp);
			}
		}
		if (matched) {
			*out_matches = true;
			return KERNEL_STATUS_OK;
		}

		const uint8_t upcoming =
			position + 1 < text_length ?
				re_fold((uint8_t)bytes[position + 1], fold) :
				0;
		if (start_matches_empty || start_any ||
		    (position + 1 < text_length &&
		     kbits_has(start_bytes, upcoming))) {
			if (last) {
				re_add_state(program, next, &next_count,
					     program->start, position + 1, true,
					     stamps, position_stamp);
			} else {
				re_merge_states(next, &next_count, start_states,
						start_count, stamps,
						position_stamp);
			}
		}
		memcpy(current, next, next_count * sizeof(uint16_t));
		current_count = next_count;
		if (current_count == 0) {
			const char *hit = re_next_start(bytes, position + 1,
							text_length, fold,
							start_bytes, start_any);
			if (hit == NULL) {
				break;
			}
			position = (size_t)(hit - bytes) - 1;
			if (position + 1 == text_length) {
				re_add_state(program, current, &current_count,
					     program->start, position + 1, true,
					     stamps, ++stamp);
			} else {
				++stamp;
				re_merge_states(current, &current_count,
						start_states, start_count,
						stamps, stamp);
			}
			continue;
		}
	}
	for (size_t scan = 0; scan < current_count; scan++) {
		if (program->nodes[current[scan]].op == KN_MATCH) {
			*out_matches = true;
			return KERNEL_STATUS_OK;
		}
	}
	*out_matches = false;
	return KERNEL_STATUS_OK;
}
