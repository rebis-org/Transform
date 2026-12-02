#include "bytes.h"

struct path {
	char bytes[KERNEL_PATH_LIMIT + 2];
	size_t len;
};

static bool separator(char byte)
{
	return (byte == '/' || byte == '\\') != 0;
}

static struct path path_root(void)
{
	struct path out = { .bytes = { '/' }, .len = 1 };
	return out;
}

static struct path path_of(const char *bytes, size_t length)
{
	struct path out = path_root();
	if (length > KERNEL_PATH_LIMIT) {
		length = KERNEL_PATH_LIMIT;
	}
	if (length != 0) {
		memcpy(out.bytes, bytes, length);
	}
	out.len = length;
	out.bytes[out.len] = '\0';
	return out;
}

static bool path_push(struct path *path, kslice segment)
{
	const size_t capacity = sizeof(path->bytes) - 1;
	const size_t gap = path->len > 1 ? 1 : 0;
	if (!kfit(path->len, gap + segment.len, capacity)) {
		return false;
	}
	if (gap != 0) {
		path->bytes[path->len] = '/';
	}
	memcpy(path->bytes + path->len + gap, segment.ptr, segment.len);
	path->len += gap + segment.len;
	path->bytes[path->len] = '\0';
	return true;
}

static void path_parent(struct path *path)
{
	while (path->len > 1 && path->bytes[path->len - 1] != '/') {
		path->len--;
	}
	if (path->len > 1) {
		path->len--;
	}
	path->bytes[path->len] = '\0';
}

static bool path_next(const char *text, size_t length, size_t *cursor,
		      size_t *begin, kslice *segment)
{
	size_t at = *cursor;
	while (at < length && separator(text[at])) {
		at++;
	}
	*begin = at;
	if (at == length) {
		*cursor = at;
		*segment = (kslice){ (const uint8_t *)(const void *)(text + at),
				     0 };
		return false;
	}
	const size_t start = at;
	while (at < length && !separator(text[at])) {
		at++;
	}
	*segment = (kslice){ (const uint8_t *)(const void *)(text + start),
			     at - start };
	*cursor = at;
	return true;
}

static bool path_dot(kslice segment)
{
	return (segment.len == 1 && segment.ptr[0] == '.') != 0;
}

static bool path_dotdot(kslice segment)
{
	return (segment.len == 2 && segment.ptr[0] == '.' &&
		segment.ptr[1] == '.') != 0;
}

static struct path path_lexical(const char *bytes, size_t length)
{
	struct path out = path_root();
	const size_t bound =
		length > KERNEL_PATH_LIMIT + 1 ? KERNEL_PATH_LIMIT + 1 : length;
	size_t cursor = 0;
	size_t begin = 0;
	kslice segment = { 0 };
	while (path_next(bytes, bound, &cursor, &begin, &segment)) {
		(void)begin;
		if (path_dot(segment)) {
			continue;
		}
		if (path_dotdot(segment)) {
			path_parent(&out);
			continue;
		}
		if (!path_push(&out, segment)) {
			break;
		}
	}
	return out;
}

static struct path path_join(const char *head, size_t head_length,
			     const char *tail, size_t tail_length)
{
	struct path out = { .len = 0 };
	const size_t capacity = sizeof(out.bytes) - 1;
	size_t used = 0;
	if (!kfit(used, head_length, capacity)) {
		head_length = capacity;
	}
	memcpy(out.bytes, head, head_length);
	used = head_length;
	if (tail_length != 0) {
		if (used < capacity) {
			out.bytes[used++] = '/';
		}
		if (!kfit(used, tail_length, capacity)) {
			tail_length = capacity - used;
		}
		if (tail_length != 0) {
			memcpy(out.bytes + used, tail, tail_length);
			used += tail_length;
		}
	}
	out.len = used;
	out.bytes[used] = '\0';
	return out;
}

static struct path path_canonical(const char *bytes, size_t length,
				  const struct kernel_path_ops *ops, void *user)
{
	const struct path lexical = path_lexical(bytes, length);
	struct path prefix = path_root();
	size_t cursor = 0;
	size_t begin = 0;
	kslice segment = { 0 };
	while (path_next(lexical.bytes, lexical.len, &cursor, &begin,
			 &segment)) {
		struct path candidate = prefix;
		if (!path_push(&candidate, segment) ||
		    !ops->exists(candidate.bytes, user)) {
			break;
		}
		prefix = candidate;
	}
	struct path out = path_root();
	if (ops->real_path(prefix.bytes, out.bytes, sizeof(out.bytes), user)) {
		out.len = strlen(out.bytes);
	}
	if (out.len == 0) {
		out = prefix;
	}
	const size_t tail = cursor < lexical.len ? cursor + 1 : cursor;
	if (tail < lexical.len && out.len + 1 < sizeof(out.bytes)) {
		const size_t remaining = lexical.len - tail;
		const struct path joined = path_join(
			out.bytes, out.len, lexical.bytes + tail, remaining);
		out = joined;
	}
	return out;
}

static bool path_contains(struct path path, struct path root)
{
	if (path.len < root.len ||
	    memcmp(path.bytes, root.bytes, root.len) != 0) {
		return false;
	}
	if (root.len == 1 && root.bytes[0] == '/') {
		return true;
	}
	return (path.len == root.len || path.bytes[root.len] == '/') != 0;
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
	if ((target_bytes == nullptr && target.len > 0) ||
	    parent_bytes == nullptr || root_bytes == nullptr ||
	    ops == nullptr || ops->exists == nullptr ||
	    ops->read_link == nullptr || ops->real_path == nullptr ||
	    out_allowed == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	*out_allowed = false;
	if (target.len == 0 || target.len > KERNEL_PATH_LIMIT ||
	    target_bytes[0] == '/' || target_bytes[0] == '~' ||
	    memchr(target_bytes, '\0', target.len) != nullptr) {
		return KERNEL_STATUS_OK;
	}
	struct path resolved = path_lexical(parent_bytes, parent.len);
	struct path pending = path_of(target_bytes, target.len);
	unsigned hops = 0;
	for (;;) {
		size_t cursor = 0;
		size_t begin = 0;
		kslice segment = { 0 };
		bool restart = false;
		while (path_next(pending.bytes, pending.len, &cursor, &begin,
				 &segment)) {
			(void)begin;
			if (path_dot(segment)) {
				continue;
			}
			if (path_dotdot(segment)) {
				path_parent(&resolved);
				continue;
			}
			if (!path_push(&resolved, segment)) {
				return KERNEL_STATUS_OK;
			}
			char link[KERNEL_PATH_LIMIT + 2];
			if (!ops->read_link(resolved.bytes, link, sizeof(link),
					    user)) {
				continue;
			}
			if (hops >= KERNEL_PATH_MAX_SYMLINK_HOPS) {
				return KERNEL_STATUS_OK;
			}
			hops++;
			const struct path rest = path_of(pending.bytes + cursor,
							 pending.len - cursor);
			pending = path_join(link, strlen(link), rest.bytes,
					    rest.len);
			if (link[0] == '/') {
				resolved = path_root();
			} else {
				path_parent(&resolved);
			}
			restart = true;
			break;
		}
		if (!restart) {
			break;
		}
	}
	const struct path root_path =
		path_canonical(root_bytes, root.len, ops, user);
	const struct path resolved_path =
		path_canonical(resolved.bytes, resolved.len, ops, user);
	*out_allowed = path_contains(resolved_path, root_path);
	return KERNEL_STATUS_OK;
}
