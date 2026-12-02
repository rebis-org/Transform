#include <stdlib.h>
#include <string.h>
#include "env/env.h"
#include "format.h"
#include "primitives.h"
#define INSPECT_WORKSPACE_SLACK ((uint64_t)24 << 20)
#define INSPECT_NAME_INITIAL	((size_t)4096)
#define INSPECT_NAME_MAX	((size_t)1 << 20)
#define INSPECT_NAME_ROUNDS	8

typedef struct inspect_env {
	kernel_env *env;
	karena_mark mark;
	size_t block;
} inspect_env;

static kernel_status inspect_env_begin(struct kernel_context *context,
				       inspect_env *it, size_t env_capacity)
{
	it->mark = karena_mark_here(&context->arena);
	it->env = NULL;
	it->block = 0;
	kernel_status status = KERNEL_STATUS_OK;
	uint8_t *block = kernel_bump(context, env_capacity, &status);
	if (block == NULL) {
		return status;
	}
	it->block = context->arena.used - it->mark;
	status = kernel_env_create((kernel_arena){ block, env_capacity },
				   &it->env);
	if (status != KERNEL_STATUS_OK) {
		karena_rewind(&context->arena, it->mark);
	}
	return status;
}

static void inspect_env_end(struct kernel_context *context, inspect_env *it)
{
	kernel_env_destroy(it->env);
	karena_rewind(&context->arena, it->mark);
}

static kernel_status inspect_env_release(struct kernel_context *context,
					 inspect_env *it, size_t staged_count)
{
	const size_t block_end = it->mark + it->block;
	const size_t end = context->arena.used;
	const uintptr_t mark_at = (uintptr_t)(context->arena.base + it->mark);
	const uintptr_t low = (uintptr_t)(context->arena.base + block_end);
	const uintptr_t high = (uintptr_t)(context->arena.base + end);
	for (size_t index = 0; index < staged_count; index++) {
		const kernel_entry *entry =
			&context->entries[index].public_entry;
		const uintptr_t name = (uintptr_t)entry->name.ptr;
		const uintptr_t link = (uintptr_t)entry->link.ptr;
		if ((name >= mark_at && name < low) ||
		    (link >= mark_at && link < low)) {
			inspect_env_end(context, it);
			return KERNEL_STATUS_INTERNAL_FAILURE;
		}
	}
	kernel_env_destroy(it->env);
	if (end <= block_end) {
		karena_rewind(&context->arena, it->mark);
		return KERNEL_STATUS_OK;
	}
	const size_t live = end - block_end;
	memmove(context->arena.base + it->mark, context->arena.base + block_end,
		live);
	for (size_t index = 0; index < staged_count; index++) {
		kernel_entry *entry = &context->entries[index].public_entry;
		const uintptr_t name = (uintptr_t)entry->name.ptr;
		if (name >= low && name < high) {
			entry->name.ptr -= it->block;
		}
		const uintptr_t link = (uintptr_t)entry->link.ptr;
		if (link >= low && link < high) {
			entry->link.ptr -= it->block;
		}
	}
	karena_rewind(&context->arena, it->mark + live);
	return KERNEL_STATUS_OK;
}

static uint64_t inspect_requirement(const struct kernel_context *context)
{
	const uint64_t source = (uint64_t)context->size;
	if (source > UINT64_MAX / 2) {
		return UINT64_MAX;
	}
	const uint64_t sum = source * 2;
	return sum > UINT64_MAX - INSPECT_WORKSPACE_SLACK ?
		       UINT64_MAX :
		       sum + INSPECT_WORKSPACE_SLACK;
}

static kernel_status
inspect_prepare(struct kernel_context *context, uint16_t operation,
		uint16_t profile, uint16_t target, const kernel_env_slot *extra,
		size_t extra_count, inspect_env *it, kernel_env_plan **out_plan)
{
	const uint64_t requirement = inspect_requirement(context);
	if (requirement == UINT64_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_status status =
		inspect_env_begin(context, it, (size_t)requirement);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const size_t volume_count = context->volume_count;
	if (volume_count > SIZE_MAX - extra_count ||
	    volume_count + extra_count > SIZE_MAX / sizeof(kernel_env_slot)) {
		inspect_env_end(context, it);
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const size_t slot_count = volume_count + extra_count;
	kernel_env_slot *slots = NULL;
	if (slot_count != 0) {
		slots = kernel_bump(context, slot_count * sizeof(*slots),
				    &status);
		if (slots == NULL) {
			inspect_env_end(context, it);
			return status;
		}
		for (size_t index = 0; index < volume_count; index++) {
			slots[index] = (kernel_env_slot){
				.bytes = context->volume_tail[index],
				.op = KERNEL_ENV_VOLUME,
				.param = KERNEL_PARAM_ARCHIVE_VOLUMES,
			};
		}
		for (size_t index = 0; index < extra_count; index++) {
			slots[volume_count + index] = extra[index];
		}
	}
	const kernel_env_call call = {
		.source = { context->data, context->size },
		.slots = slots,
		.slot_count = slot_count,
		.operation = operation,
		.profile = profile,
		.target = target,
		.source_kind = KERNEL_ENV_SOURCE_BORROW,
	};
	status = kernel_env_plan_create(it->env, &call, out_plan);
	if (status != KERNEL_STATUS_OK) {
		inspect_env_end(context, it);
	}
	return status;
}

static size_t inspect_password_slot(kernel_env_slot *slot,
				    const uint8_t *password,
				    size_t password_length)
{
	if (password == NULL) {
		return 0;
	}
	slot[0] = (kernel_env_slot){
		.bytes = { password, password_length },
		.op = KERNEL_ENV_BYTES,
		.param = KERNEL_PARAM_CRYPTO_PASSWORD,
	};
	return 1;
}

static kernel_status inspect_count(struct kernel_context *context,
				   uint16_t profile, const uint8_t *password,
				   size_t password_length, uint64_t *out_count)
{
	kernel_env_slot extra[1] = { 0 };
	const size_t extra_count =
		inspect_password_slot(extra, password, password_length);
	inspect_env it;
	kernel_env_plan *plan = NULL;
	kernel_status status = inspect_prepare(context, KERNEL_OP_QUERY,
					       profile, KERNEL_OP_READ, extra,
					       extra_count, &it, &plan);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = kernel_env_run_status(plan);
	if (status != KERNEL_STATUS_OK) {
		goto fail;
	}

	kernel_slice response = { NULL, 0 };
	ktry(kernel_env_plan_response(plan, &response));
	*out_count = (uint64_t)response.len;
fail:
	inspect_env_end(context, &it);
	return status;
}

typedef struct inspect_meta {
	uint64_t size;
	uint64_t modification_time;
	uint64_t uid;
	uint64_t typeflag;
	uint64_t encrypted;
	size_t name_length;
	size_t link_length;
} inspect_meta;

struct inspect_request {
	uint16_t profile;
	const uint8_t *password;
	size_t password_length;
	size_t name_capacity;
	size_t ordinal;
	size_t count;
	bool manifest;
};

#define INSPECT_SLOTS 10

static size_t inspect_slots(const struct inspect_request *request,
			    kernel_env_slot slots[INSPECT_SLOTS])
{
	size_t count = inspect_password_slot(slots, request->password,
					     request->password_length);
	if (!request->manifest) {
		slots[count++] = (kernel_env_slot){
			.word = (uint64_t)request->ordinal,
			.op = KERNEL_ENV_SCALAR,
			.param = KERNEL_PARAM_ARCHIVE_ORDINAL,
		};
	}
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENV_MARKER,
		.param = KERNEL_PARAM_ARCHIVE_ENTRY,
	};
	slots[count++] = (kernel_env_slot){
		.bytes = { NULL, request->name_capacity },
		.op = KERNEL_ENV_OUT_BYTES,
		.param = KERNEL_PARAM_ENTRY_NAME,
	};
	slots[count++] = (kernel_env_slot){
		.bytes = { NULL, request->name_capacity },
		.op = KERNEL_ENV_OUT_BYTES,
		.param = KERNEL_PARAM_ENTRY_LINK_NAME,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENV_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_SIZE,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENV_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_UID,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENV_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_MTIME,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENV_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_TYPEFLAG,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENV_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_ENCRYPTED,
	};
	return count;
}

static kernel_status inspect_begin(struct kernel_context *context,
				   const struct inspect_request *request,
				   inspect_env *it, kernel_env_plan **out_plan)
{
	kernel_env_slot slots[INSPECT_SLOTS] = { 0 };
	const size_t count = inspect_slots(request, slots);
	kernel_status status = inspect_prepare(context, KERNEL_OP_QUERY,
					       request->profile, KERNEL_OP_READ,
					       slots, count, it, out_plan);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (request->manifest) {
		(*out_plan)->manifest = true;
		(*out_plan)->manifest_entries = request->count;
	}
	return KERNEL_STATUS_OK;
}

static kernel_status inspect_read_word(kernel_env_plan *plan, bool manifest,
				       size_t entry, uint16_t param,
				       uint64_t *out)
{
	return manifest ? kernel_env_plan_read_manifest_word(plan, entry, param,
							     out) :
			  kernel_env_plan_read_word(plan, param, 0, out);
}

static kernel_status inspect_read_bytes(kernel_env_plan *plan, bool manifest,
					size_t entry, uint16_t param,
					kernel_out *out)
{
	return manifest ? kernel_env_plan_read_manifest_bytes(plan, entry,
							      param, out) :
			  kernel_env_plan_read_bytes(plan, param, 0, out);
}

static kernel_status inspect_read(kernel_env_plan *plan, bool manifest,
				  size_t entry, kernel_out *name,
				  kernel_out *link, inspect_meta *meta)
{
	kernel_status status = inspect_read_bytes(
		plan, manifest, entry, KERNEL_PARAM_ENTRY_NAME, name);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	meta->name_length = name->used;
	status = inspect_read_bytes(plan, manifest, entry,
				    KERNEL_PARAM_ENTRY_LINK_NAME, link);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	meta->link_length = link->used;

	const struct {
		uint16_t param;
		uint64_t *out;
	} words[] = {
		{ KERNEL_PARAM_ENTRY_SIZE, &meta->size },
		{ KERNEL_PARAM_ENTRY_UID, &meta->uid },
		{ KERNEL_PARAM_ENTRY_MTIME, &meta->modification_time },
		{ KERNEL_PARAM_ENTRY_TYPEFLAG, &meta->typeflag },
		{ KERNEL_PARAM_ENTRY_ENCRYPTED, &meta->encrypted },
	};

	for (size_t index = 0; index < kcount(words); index++) {
		status = inspect_read_word(plan, manifest, entry,
					   words[index].param,
					   words[index].out);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	return KERNEL_STATUS_OK;
}

static kernel_status inspect_emit(klisting *list, const inspect_meta *meta,
				  const uint8_t *name, const uint8_t *link,
				  size_t payload)
{
	const bool directory = (meta->name_length > 0 &&
				name[meta->name_length - 1] == '/') != 0;
	return klist_emit(list,
			  &(struct kentry){
				  .name = { name, meta->name_length },
				  .link = { link, meta->link_length },
				  .size = meta->size,
				  .modification_time = meta->modification_time,
				  .kind = directory ? KERNEL_ENTRY_DIRECTORY :
						      KERNEL_ENTRY_FILE,
				  .encrypted = meta->encrypted != 0,
				  .size_known = true,
				  .payload = payload,
				  .staged = true,
			  },
			  NULL);
}

static kernel_status inspect_metadata(struct kernel_context *context,
				      uint16_t profile, size_t ordinal,
				      const uint8_t *password,
				      size_t password_length,
				      inspect_meta *meta, kernel_out *name,
				      kernel_out *link)
{
	const struct inspect_request request = {
		.profile = profile,
		.password = password,
		.password_length = password_length,
		.name_capacity = name->capacity,
		.ordinal = ordinal,
	};
	inspect_env it;
	kernel_env_plan *plan = NULL;
	kernel_status status = inspect_begin(context, &request, &it, &plan);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = kernel_env_run_status(plan);
	if (status == KERNEL_STATUS_OK) {
		status = inspect_read(plan, false, 0, name, link, meta);
	}
	inspect_env_end(context, &it);
	return status;
}

static kernel_status inspect_mark_directories(struct kernel_context *context)
{
	const size_t count = context->entry_total;
	if (count < 2) {
		return KERNEL_STATUS_OK;
	}
	kernel_status status = KERNEL_STATUS_OK;
	const karena_mark mark = karena_mark_here(&context->arena);
	knamed *sorted = kernel_bump(context, count * sizeof(*sorted), &status);
	if (sorted == NULL) {
		return status;
	}
	for (size_t index = 0; index < count; index++) {
		const kernel_entry *entry =
			&context->entries[index].public_entry;
		sorted[index] =
			(knamed){ entry->name.ptr, entry->name.len, index };
	}
	qsort(sorted, count, sizeof(*sorted), knamed_order);

	for (size_t index = 0; index < count; index++) {
		const knamed *parent = &sorted[index];
		kernel_entry *entry =
			&context->entries[parent->index].public_entry;
		if (entry->kind != KERNEL_ENTRY_FILE) {
			continue;
		}
		for (size_t next = index + 1; next < count; next++) {
			const knamed *child = &sorted[next];
			if (child->length <= parent->length ||
			    memcmp(parent->name, child->name, parent->length) !=
				    0) {
				break;
			}
			if (child->length > parent->length + 1 &&
			    child->name[parent->length] == '/') {
				entry->kind = KERNEL_ENTRY_DIRECTORY;
				break;
			}
		}
	}
	karena_rewind(&context->arena, mark);
	return KERNEL_STATUS_OK;
}

static kernel_status inspect_open_entries(struct kernel_context *context,
					  uint16_t profile, uint64_t count,
					  const uint8_t *password,
					  size_t password_length)
{
	size_t name_capacity = INSPECT_NAME_INITIAL;
	unsigned rounds = 0;
	uint8_t *name = NULL;
	uint8_t *link = NULL;
	kernel_status carve = KERNEL_STATUS_OK;
	name = kernel_bump(context, name_capacity * 2, &carve);
	if (name == NULL) {
		return carve;
	}
	link = name + name_capacity;
	kernel_out name_out = { name, name_capacity, 0 };
	kernel_out link_out = { link, name_capacity, 0 };
	klisting list = { .context = context, .fill = true };
	for (size_t index = 0; index < (size_t)count; index++) {
		inspect_meta meta = { 0 };
		kernel_status status = inspect_metadata(context, profile, index,
							password,
							password_length, &meta,
							&name_out, &link_out);
		if (status == KERNEL_STATUS_INSUFFICIENT_CAPACITY &&
		    name_capacity < INSPECT_NAME_MAX &&
		    rounds < INSPECT_NAME_ROUNDS) {
			rounds++;
			name_capacity *= 2;
			kernel_status grow = KERNEL_STATUS_OK;
			name = kernel_bump(context, name_capacity * 2, &grow);
			if (name == NULL) {
				return grow;
			}
			link = name + name_capacity;
			name_out = (kernel_out){ name, name_capacity, 0 };
			link_out = (kernel_out){ link, name_capacity, 0 };
			index--;
			continue;
		}
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		status = inspect_emit(&list, &meta, name, link, index);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	return KERNEL_STATUS_OK;
}

static kernel_status inspect_open_manifest(struct kernel_context *context,
					   uint16_t profile, uint64_t count,
					   const uint8_t *password,
					   size_t password_length)
{
	size_t name_capacity = INSPECT_NAME_INITIAL;
	unsigned rounds = 0;
	for (;;) {
		const struct inspect_request request = {
			.profile = profile,
			.password = password,
			.password_length = password_length,
			.name_capacity = name_capacity,
			.count = (size_t)count,
			.manifest = true,
		};
		inspect_env it;
		kernel_env_plan *plan = NULL;
		kernel_status status =
			inspect_begin(context, &request, &it, &plan);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		status = kernel_env_run_status(plan);
		if (status == KERNEL_STATUS_UNSUPPORTED) {
			inspect_env_end(context, &it);
			return KERNEL_STATUS_UNSUPPORTED;
		}
		if (status == KERNEL_STATUS_INSUFFICIENT_CAPACITY &&
		    name_capacity < INSPECT_NAME_MAX &&
		    rounds < INSPECT_NAME_ROUNDS) {
			rounds++;
			name_capacity *= 2;
			inspect_env_end(context, &it);
			continue;
		}
		if (status != KERNEL_STATUS_OK) {
			inspect_env_end(context, &it);
			return status;
		}

		uint8_t *name =
			kernel_bump(context, name_capacity * 2, &status);
		if (name == NULL) {
			inspect_env_end(context, &it);
			return status;
		}
		uint8_t *link = name + name_capacity;
		kernel_out name_out = { name, name_capacity, 0 };
		kernel_out link_out = { link, name_capacity, 0 };

		size_t entries = 0;
		status = kernel_env_plan_manifest_begin(plan, &entries);
		if (status != KERNEL_STATUS_OK) {
			inspect_env_end(context, &it);
			return status;
		}
		klisting list = { .context = context, .fill = true };
		for (size_t index = 0; index < entries; index++) {
			inspect_meta meta = { 0 };
			status = inspect_read(plan, true, index, &name_out,
					      &link_out, &meta);
			if (status == KERNEL_STATUS_OK) {
				status = inspect_emit(&list, &meta, name, link,
						      index);
			}
			if (status != KERNEL_STATUS_OK) {
				inspect_env_end(context, &it);
				return status;
			}
		}
		return inspect_env_release(context, &it, entries);
	}
}

static kernel_status inspect_open_walk(struct kernel_context *context,
				       const uint8_t *password,
				       size_t password_length)
{
	const uint16_t profile =
		context->route == NULL ? 0 : context->route->profile;
	if (profile == 0) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	uint64_t count = 0;
	kernel_status status = inspect_count(context, profile, password,
					     password_length, &count);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = kernel_reserve(context, (size_t)count, 0);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}

	status = inspect_open_manifest(context, profile, count, password,
				       password_length);
	if (status == KERNEL_STATUS_UNSUPPORTED) {
		status = inspect_open_entries(context, profile, count, password,
					      password_length);
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = inspect_mark_directories(context);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_seal(context);
	return KERNEL_STATUS_OK;
}

kernel_status kernel_inspect_open_password(struct kernel_context *context,
					   const uint8_t *password,
					   size_t password_length)
{
	return inspect_open_walk(context, password, password_length);
}

kernel_status kernel_inspect_open(struct kernel_context *context)
{
	return inspect_open_walk(context, NULL, 0);
}
