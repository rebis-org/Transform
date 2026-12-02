#include "exclusion.h"
#include "primitives.h"

static void glob_ch(kernel_out *sink, char ch)
{
	kernel_out_put(sink, &ch, 1);
}

static void glob_put_literal(kernel_out *sink, char ch)
{
	switch (ch) {
	case '.':
	case '+':
	case '*':
	case '?':
	case '(':
	case ')':
	case '|':
	case '{':
	case '}':
	case '^':
	case '$':
	case '[':
	case ']':
	case '\\':
		glob_ch(sink, '\\');
		break;
	default:
		break;
	}
	glob_ch(sink, ch);
}

static bool glob_emit_class(kernel_out *sink, const char *pattern,
			    size_t length, size_t *cursor)
{
	size_t index = *cursor + 1;
	bool negated = false;
	if (index < length &&
	    (pattern[index] == '!' || pattern[index] == '^')) {
		negated = true;
		index++;
	}
	glob_ch(sink, '[');
	if (negated) {
		glob_ch(sink, '^');
		glob_ch(sink, '/');
	}
	bool first = true;
	while (index < length) {
		const char ch = pattern[index];
		if (ch == ']' && !first) {
			glob_ch(sink, ']');
			*cursor = index + 1;
			return true;
		}
		const bool leading = first;
		first = false;
		if (ch == '\\' && index + 1 < length) {
			glob_ch(sink, '\\');
			glob_ch(sink, pattern[index + 1]);
			index += 2;
			continue;
		}
		if (ch == '[' && index + 1 < length &&
		    pattern[index + 1] == ':') {
			size_t scan = index + 2;
			while (scan + 1 < length &&
			       !(pattern[scan] == ':' &&
				 pattern[scan + 1] == ']')) {
				scan++;
			}
			if (scan + 1 < length) {
				for (size_t copy = index; copy <= scan + 1;
				     copy++) {
					glob_ch(sink, pattern[copy]);
				}
				index = scan + 2;
				continue;
			}
		}

		if (leading && (ch == ']' || ch == '-')) {
			glob_ch(sink, '\\');
		}
		glob_ch(sink, ch);
		index++;
	}
	return false;
}

static bool glob_emit_body(kernel_out *sink, const char *pattern, size_t length,
			   size_t index)
{
	while (index < length) {
		const char ch = pattern[index];
		switch (ch) {
		case '\\':
			if (index + 1 >= length) {
				return false;
			}
			glob_put_literal(sink, pattern[index + 1]);
			index += 2;
			break;
		case '*': {
			size_t stars = 0;
			while (index + stars < length &&
			       pattern[index + stars] == '*') {
				stars++;
			}
			const bool component_start =
				(index == 0 || pattern[index - 1] == '/') != 0;
			const size_t after = index + stars;
			const bool component_end =
				(after >= length || pattern[after] == '/') != 0;
			if (stars >= 2 && component_start && component_end) {
				if (after < length) {
					kernel_out_text(sink, "(.*/)?");
					index = after + 1;
				} else {
					kernel_out_text(sink, ".*");
					index = after;
				}
			} else {
				kernel_out_text(sink, "[^/]*");
				index = after;
			}
			break;
		}
		case '?':
			kernel_out_text(sink, "[^/]");
			index++;
			break;
		case '[':
			if (!glob_emit_class(sink, pattern, length, &index)) {
				return false;
			}
			break;
		default:
			glob_put_literal(sink, ch);
			index++;
			break;
		}
	}
	return true;
}

static bool glob_shape(const char *pattern, size_t pattern_length,
		       size_t *out_body_length, size_t *out_start,
		       bool *out_anchored)
{
	size_t body_length = pattern_length;
	if (pattern_length == 0) {
		return false;
	}
	if (pattern[body_length - 1] == '/') {
		body_length--;
	}
	size_t start = 0;
	bool anchored = false;
	if (start < body_length && pattern[start] == '/') {
		anchored = true;
		start++;
	}
	for (size_t scan = start; scan < body_length; scan++) {
		if (pattern[scan] == '\\') {
			scan++;
			continue;
		}
		if (pattern[scan] == '/') {
			anchored = true;
			break;
		}
	}
	if (start >= body_length) {
		return false;
	}
	*out_body_length = body_length;
	*out_start = start;
	*out_anchored = anchored;
	return true;
}

static kernel_status glob_source(const char *pattern, size_t pattern_length,
				 kernel_out *sink)
{
	if ((pattern == NULL && pattern_length > 0) || sink == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (pattern_length > KERNEL_EXCLUSION_MAX_PATTERN) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	size_t body_length = 0;
	size_t start = 0;
	bool anchored = false;
	if (!glob_shape(pattern, pattern_length, &body_length, &start,
			&anchored)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	kernel_out_text(sink, anchored ? "^" : "(^|/)");
	if (!glob_emit_body(sink, pattern, body_length, start)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	kernel_out_text(sink, "(/.*)?$");
	return kernel_out_status(sink);
}

#define KGLOB_SOURCE_BYTES ((KERNEL_EXCLUSION_MAX_PATTERN * 8) + 16)

kernel_status kernel_exclusion_compile_glob(kernel_slice pattern,
					    bool case_insensitive,
					    kernel_exclusion_program *program)
{
	if (program == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint8_t source[KGLOB_SOURCE_BYTES];
	kernel_out sink = { source, sizeof(source), 0 };
	const kernel_status status = glob_source(
		(const char *)(const void *)pattern.ptr, pattern.len, &sink);
	if (status == KERNEL_STATUS_INSUFFICIENT_CAPACITY) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	return kexclusion_compile((kernel_slice){ source, sink.used },
				  case_insensitive, program);
}
