#include "primitives.h"

struct pathbuf {
	char bytes[KERNEL_PATH_LIMIT + 2];
};

static bool is_separator(char byte)
{
	return (byte == '/' || byte == '\\') != 0;
}

static size_t parent_of(const char *path, size_t length)
{
	while (length > 1 && path[length - 1] != '/') {
		length--;
	}
	if (length > 1) {
		length--;
	}
	return length;
}

static bool path_append(struct pathbuf *out, size_t *used, const char *bytes,
			size_t length)
{
	const size_t capacity = sizeof(out->bytes) - 1;
	const size_t start = *used;
	if (start > capacity) {
		return false;
	}
	const size_t separator = start > 1 ? 1 : 0;
	const size_t end = start + separator + length;
	if (end > capacity || end < start) {
		return false;
	}
	kernel_out sink = { out->bytes, capacity, start };
	if (separator != 0) {
		kernel_out_put(&sink, "/", 1);
	}
	kernel_out_put(&sink, bytes, length);
	out->bytes[end] = '\0';
	*used = end;
	return true;
}

static size_t normalize_append(struct pathbuf *out, size_t used,
			       const char *path, size_t length)
{
	if (length > KERNEL_PATH_LIMIT + 1) {
		length = KERNEL_PATH_LIMIT + 1;
	}
	size_t begin = 0;
	for (size_t index = 0; index <= length; index++) {
		if (index < length && !is_separator(path[index])) {
			continue;
		}
		const char *segment = path + begin;
		const size_t segment_length = index - begin;
		begin = index + 1;
		if (segment_length == 0 ||
		    (segment_length == 1 && segment[0] == '.')) {
			continue;
		}
		if (segment_length == 2 && segment[0] == '.' &&
		    segment[1] == '.') {
			used = parent_of(out->bytes, used);
			continue;
		}
		if (!path_append(out, &used, segment, segment_length)) {
			break;
		}
	}
	out->bytes[used] = '\0';
	return used;
}

static size_t lexical_normalize(const char *path, size_t length,
				struct pathbuf *out)
{
	out->bytes[0] = '/';
	return normalize_append(out, 1, path, length);
}

static size_t pathbuf_set(struct pathbuf *out, const char *bytes, size_t length)
{
	if (length > sizeof(out->bytes) - 1) {
		length = sizeof(out->bytes) - 1;
	}
	memcpy(out->bytes, bytes, length);
	out->bytes[length] = '\0';
	return length;
}

static size_t path_next_component(const char *path, size_t length,
				  size_t cursor, size_t *out_begin,
				  size_t *out_end)
{
	*out_begin = cursor;
	*out_end = cursor;
	while (cursor < length && is_separator(path[cursor])) {
		cursor++;
	}
	if (cursor == length) {
		return cursor;
	}
	*out_begin = cursor;
	while (cursor < length && !is_separator(path[cursor])) {
		cursor++;
	}
	*out_end = cursor;
	return cursor;
}

static size_t canonicalize(const char *path, size_t length,
			   const struct kernel_path_ops *ops, void *user,
			   struct pathbuf *out)
{
	struct pathbuf lexical = { 0 };
	const size_t lexical_length = lexical_normalize(path, length, &lexical);
	struct pathbuf prefix = { 0 };
	prefix.bytes[0] = '/';
	size_t prefix_size = 1;
	size_t consumed = 1;
	while (consumed < lexical_length) {
		size_t end = consumed;
		while (end < lexical_length && lexical.bytes[end] != '/') {
			end++;
		}
		const size_t before = prefix_size;
		if (!path_append(&prefix, &prefix_size,
				 lexical.bytes + consumed, end - consumed) ||
		    !ops->exists(prefix.bytes, user)) {
			prefix_size = before;
			prefix.bytes[prefix_size] = '\0';
			break;
		}
		consumed = end < lexical_length ? end + 1 : end;
	}
	size_t used = 0;
	if (ops->real_path(prefix.bytes, out->bytes, sizeof(out->bytes),
			   user)) {
		used = strlen(out->bytes);
	}
	if (used == 0) {
		memcpy(out->bytes, prefix.bytes, prefix_size + 1);
		used = prefix_size;
	}

	if (used >= sizeof(out->bytes)) {
		used = sizeof(out->bytes) - 1;
	}
	if (consumed < lexical_length) {
		kernel_out sink = { out->bytes, sizeof(out->bytes) - 1, used };
		const size_t separator = out->bytes[used - 1] != '/' ? 1 : 0;
		if (separator <= sink.capacity - sink.used) {
			if (separator != 0) {
				kernel_out_put(&sink, "/", 1);
			}
			size_t tail = lexical_length - consumed;
			if (tail > sink.capacity - sink.used) {
				tail = sink.capacity - sink.used;
			}
			kernel_out_put(&sink, lexical.bytes + consumed, tail);
			used = sink.used;
		}
	}
	if (used >= sizeof(out->bytes)) {
		used = sizeof(out->bytes) - 1;
	}
	out->bytes[used] = '\0';
	return used;
}

static bool is_contained(const char *path, size_t path_length, const char *root,
			 size_t root_length)
{
	if (path_length < root_length || memcmp(path, root, root_length) != 0) {
		return false;
	}
	if (root_length == 1 && root[0] == '/') {
		return true;
	}
	if (path_length == root_length) {
		return true;
	}
	return path[root_length] == '/';
}

kernel_status kernel_path_validate_symlink(kernel_slice target,
					   kernel_slice parent,
					   kernel_slice root,
					   const struct kernel_path_ops *ops,
					   void *user, bool *out_allowed)
{
	const char *target_bytes = (const char *)(const void *)target.ptr;
	const char *parent_bytes = (const char *)(const void *)parent.ptr;
	const char *root_bytes = (const char *)(const void *)root.ptr;
	const size_t target_length = target.len;
	const size_t parent_length = parent.len;
	const size_t root_length = root.len;
	if ((target_bytes == NULL && target_length > 0) ||
	    parent_bytes == NULL || root_bytes == NULL || ops == NULL ||
	    ops->exists == NULL || ops->read_link == NULL ||
	    ops->real_path == NULL || out_allowed == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_allowed = false;
	if (target_length == 0 || target_length > KERNEL_PATH_LIMIT ||
	    target_bytes[0] == '/' || target_bytes[0] == '~') {
		return KERNEL_STATUS_OK;
	}
	if (memchr(target_bytes, '\0', target_length) != NULL) {
		return KERNEL_STATUS_OK;
	}
	struct pathbuf resolved = { 0 };
	struct pathbuf pending = { 0 };
	struct pathbuf next = { 0 };
	struct pathbuf link = { 0 };
	struct pathbuf scratch = { 0 };
	size_t resolved_length =
		lexical_normalize(parent_bytes, parent_length, &resolved);
	size_t pending_length =
		pathbuf_set(&pending, target_bytes, target_length);
	size_t cursor = 0;
	unsigned int hops = 0;
	for (;;) {
		size_t begin = 0;
		size_t end = 0;
		cursor = path_next_component(pending.bytes, pending_length,
					     cursor, &begin, &end);
		if (begin == end) {
			break;
		}
		const size_t component_length = end - begin;
		const char *component = pending.bytes + begin;
		if (component_length == 1 && component[0] == '.') {
			continue;
		}
		if (component_length == 2 && component[0] == '.' &&
		    component[1] == '.') {
			resolved_length =
				parent_of(resolved.bytes, resolved_length);
			resolved.bytes[resolved_length] = '\0';
			continue;
		}
		if (!path_append(&resolved, &resolved_length, component,
				 component_length)) {
			return KERNEL_STATUS_OK;
		}
		if (!ops->read_link(resolved.bytes, link.bytes,
				    sizeof(link.bytes), user)) {
			continue;
		}
		if (hops >= KERNEL_PATH_MAX_SYMLINK_HOPS) {
			return KERNEL_STATUS_OK;
		}
		hops++;
		const size_t link_length = strlen(link.bytes);
		const size_t tail_length = pending_length - cursor;
		if (link_length + (tail_length != 0 ? 1 : 0) + tail_length >
		    KERNEL_PATH_LIMIT) {
			return KERNEL_STATUS_OK;
		}
		kernel_out sink = { next.bytes, sizeof(next.bytes) - 1, 0 };
		kernel_out_put(&sink, link.bytes, link_length);
		if (tail_length != 0) {
			kernel_out_put(&sink, "/", 1);
			kernel_out_put(&sink, pending.bytes + cursor,
				       tail_length);
		}
		next.bytes[sink.used] = '\0';
		const struct pathbuf swap = pending;
		pending = next;
		next = swap;
		pending_length = sink.used;
		cursor = 0;

		if (link.bytes[0] == '/') {
			resolved.bytes[0] = '/';
			resolved.bytes[1] = '\0';
			resolved_length = 1;
		} else {
			resolved_length =
				parent_of(resolved.bytes, resolved_length);
			resolved.bytes[resolved_length] = '\0';
		}
	}
	const size_t root_path_length =
		canonicalize(root_bytes, root_length, ops, user, &scratch);
	const size_t resolved_path_length = canonicalize(
		resolved.bytes, resolved_length, ops, user, &resolved);
	*out_allowed = is_contained(resolved.bytes, resolved_path_length,
				    scratch.bytes, root_path_length);
	return KERNEL_STATUS_OK;
}
