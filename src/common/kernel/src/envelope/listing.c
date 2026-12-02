#include <stdlib.h>
#include <string.h>

#include "container.h"
#include "envelope/envelope.h"
#include "text.h"

#define ENGINE_WORKSPACE_SLACK ((uint64_t)24 << 20)
#define ENGINE_NAME_INITIAL    ((size_t)4096)
#define ENGINE_NAME_MAX	       ((size_t)1 << 20)
#define ENGINE_NAME_ROUNDS     8
#define ENGINE_EXTRA_SLOTS     8

typedef struct engine_env {
	kernel_envelope *env;
	karena_mark mark;
	karena_mark base;
} engine_env;

static kernel_status engine_env_begin(struct kernel_context *context,
				      engine_env *it, size_t envelope_capacity)
{
	it->mark = karena_mark_here(&context->arena);
	it->env = nullptr;
	kernel_status status = KERNEL_STATUS_OK;
	uint8_t *block = kernel_bump(context, envelope_capacity, &status);
	if (block == nullptr) {
		return status;
	}
	status = kernel_env_create((kernel_arena){ block, envelope_capacity },
				   &it->env);
	if (status != KERNEL_STATUS_OK) {
		karena_rewind(&context->arena, it->mark);
		return status;
	}
	it->base = karena_mark_here(&it->env->arena);
	return KERNEL_STATUS_OK;
}

static void engine_env_abort(struct kernel_context *context, engine_env *it)
{
	kernel_env_destroy(it->env);
	karena_rewind(&context->arena, it->mark);
}

static uint64_t engine_requirement(const struct kernel_context *context,
				   size_t count)
{
	const uint64_t source = (uint64_t)context->size;
	uint64_t requirement = UINT64_MAX;
	if (source <= UINT64_MAX / 2) {
		const uint64_t sum = source * 2;
		requirement = sum > UINT64_MAX - ENGINE_WORKSPACE_SLACK ?
				      UINT64_MAX :
				      sum + ENGINE_WORKSPACE_SLACK;
	}
	if (requirement == UINT64_MAX ||
	    context->arena.capacity <= context->arena.used) {
		return requirement;
	}
	const size_t alignment = _Alignof(max_align_t);
	const uintptr_t at =
		(uintptr_t)context->arena.base + context->arena.used;
	const size_t padding = (alignment - (at & (alignment - 1))) &
			       (alignment - 1);
	if (context->arena.capacity - context->arena.used <= padding) {
		return requirement;
	}
	const uint64_t available =
		context->arena.capacity - context->arena.used - padding;
	const uint64_t reserve =
		count > (SIZE_MAX - alignment) / sizeof(knamed) ?
			UINT64_MAX :
			((uint64_t)count * sizeof(knamed)) + alignment;
	const uint64_t remaining = available > reserve ? available - reserve :
							 0;
	return remaining > requirement ? remaining : requirement;
}

static size_t engine_password_slot(kernel_env_slot *slot, kernel_slice password)
{
	if (password.len == 0) {
		return 0;
	}
	slot[0] = (kernel_env_slot){
		.bytes = password,
		.op = KERNEL_ENVELOPE_BYTES,
		.param = KERNEL_PARAM_CRYPTO_PASSWORD,
	};
	return 1;
}

static size_t engine_volume_slots(const struct kernel_context *context,
				  kernel_env_slot *slots)
{
	for (size_t index = 0; index < context->volume_count; index++) {
		slots[index] = (kernel_env_slot){
			.bytes = context->volume_tail[index],
			.op = KERNEL_ENVELOPE_VOLUME,
			.param = KERNEL_PARAM_ARCHIVE_VOLUMES,
		};
	}
	return context->volume_count;
}

static kernel_status engine_run(kernel_envelope *env,
				const struct kernel_context *context,
				const kernel_env_slot *slots, size_t slot_count,
				uint16_t profile, kernel_env_plan **out_plan)
{
	const kernel_env_call call = {
		.source = { context->data, context->size },
		.slots = slots,
		.slot_count = slot_count,
		.operation = KERNEL_OP_QUERY,
		.profile = profile,
		.target = KERNEL_OP_READ,
		.source_kind = KERNEL_ENVELOPE_SOURCE_BORROW,
	};
	kernel_status status = kernel_env_plan_create(env, &call, out_plan);
	if (status == KERNEL_STATUS_OK) {
		status = kernel_env_run_status(*out_plan);
	}
	return status;
}

static kernel_status engine_count(struct kernel_context *context,
				  uint16_t profile, kernel_slice password,
				  size_t *out_count)
{
	if (context->volume_count > SIZE_MAX - ENGINE_EXTRA_SLOTS ||
	    (context->volume_count + ENGINE_EXTRA_SLOTS) >
		    SIZE_MAX / sizeof(kernel_env_slot)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_status status = KERNEL_STATUS_OK;
	kernel_env_slot *slots = kernel_bump(
		context,
		(context->volume_count + ENGINE_EXTRA_SLOTS) * sizeof(*slots),
		&status);
	if (slots == nullptr) {
		return status;
	}
	size_t count = engine_volume_slots(context, slots);
	count += engine_password_slot(&slots[count], password);
	const karena_mark mark = karena_mark_here(&context->arena);
	const uint64_t requirement = engine_requirement(context, 0);
	if (requirement == UINT64_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	engine_env it;
	status = engine_env_begin(context, &it, (size_t)requirement);
	kernel_env_plan *plan = nullptr;
	kernel_slice response = { nullptr, 0 };
	if (status == KERNEL_STATUS_OK) {
		status = engine_run(it.env, context, slots, count, profile,
				    &plan);
	}
	if (status == KERNEL_STATUS_OK) {
		status = kernel_env_plan_response(plan, &response);
	}
	if (status == KERNEL_STATUS_OK) {
		*out_count = response.len;
	}
	if (it.env != nullptr) {
		engine_env_abort(context, &it);
	}
	karena_rewind(&context->arena, mark);
	return status;
}

typedef struct engine_meta {
	uint64_t size;
	uint64_t modification_time;
	uint64_t encrypted;
	size_t name_length;
	size_t link_length;
} engine_meta;

static kernel_status engine_read(kernel_env_plan *plan, bool manifest,
				 size_t entry, kernel_slice *name,
				 kernel_slice *link, engine_meta *meta)
{
	static const uint16_t word_params[] = {
		KERNEL_PARAM_ENTRY_SIZE,
		KERNEL_PARAM_ENTRY_MTIME,
		KERNEL_PARAM_ENTRY_ENCRYPTED,
	};
	if (manifest) {
		uint64_t values[kcount(word_params)] = { 0 };
		const kernel_status status = envelope_manifest_entry_read(
			plan, entry, name, link, word_params, values,
			kcount(word_params));
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		meta->size = values[0];
		meta->modification_time = values[1];
		meta->encrypted = values[2];
	} else {
		kernel_status status = kernel_env_plan_borrow_bytes(
			plan, KERNEL_PARAM_ENTRY_NAME, 0, name);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		status = kernel_env_plan_borrow_bytes(
			plan, KERNEL_PARAM_ENTRY_LINK_NAME, 0, link);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		status = kernel_env_plan_read_word(
			plan, KERNEL_PARAM_ENTRY_SIZE, 0, &meta->size);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		status = kernel_env_plan_read_word(plan,
						   KERNEL_PARAM_ENTRY_MTIME, 0,
						   &meta->modification_time);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		status = kernel_env_plan_read_word(plan,
						   KERNEL_PARAM_ENTRY_ENCRYPTED,
						   0, &meta->encrypted);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
	}
	meta->name_length = name->len;
	meta->link_length = link->len;
	return KERNEL_STATUS_OK;
}

static size_t engine_entry_slots(const struct kernel_context *context,
				 kernel_env_slot *slots, kernel_slice password,
				 size_t ordinal, size_t name_capacity)
{
	size_t count = engine_volume_slots(context, slots);
	count += engine_password_slot(&slots[count], password);
	slots[count++] = (kernel_env_slot){
		.word = (uint64_t)ordinal,
		.op = KERNEL_ENVELOPE_SCALAR,
		.param = KERNEL_PARAM_ARCHIVE_ORDINAL,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_MARKER,
		.param = KERNEL_PARAM_ARCHIVE_ENTRY,
	};
	slots[count++] = (kernel_env_slot){
		.bytes = { nullptr, name_capacity },
		.op = KERNEL_ENVELOPE_OUT_BYTES,
		.param = KERNEL_PARAM_ENTRY_NAME,
	};
	slots[count++] = (kernel_env_slot){
		.bytes = { nullptr, name_capacity },
		.op = KERNEL_ENVELOPE_OUT_BYTES,
		.param = KERNEL_PARAM_ENTRY_LINK_NAME,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_SIZE,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_MTIME,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_ENCRYPTED,
	};
	return count;
}

static size_t engine_manifest_slots(const struct kernel_context *context,
				    kernel_env_slot *slots,
				    kernel_slice password, size_t name_capacity)
{
	size_t count = engine_volume_slots(context, slots);
	count += engine_password_slot(&slots[count], password);
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_MARKER,
		.param = KERNEL_PARAM_ARCHIVE_ENTRY,
	};
	slots[count++] = (kernel_env_slot){
		.bytes = { nullptr, name_capacity },
		.op = KERNEL_ENVELOPE_OUT_BYTES,
		.param = KERNEL_PARAM_ENTRY_NAME,
	};
	slots[count++] = (kernel_env_slot){
		.bytes = { nullptr, name_capacity },
		.op = KERNEL_ENVELOPE_OUT_BYTES,
		.param = KERNEL_PARAM_ENTRY_LINK_NAME,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_SIZE,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_MTIME,
	};
	slots[count++] = (kernel_env_slot){
		.op = KERNEL_ENVELOPE_OUT_SCALAR,
		.param = KERNEL_PARAM_ENTRY_ENCRYPTED,
	};
	return count;
}

static kernel_status engine_emit(klisting *list, const engine_meta *meta,
				 kernel_slice name, kernel_slice link,
				 uint64_t payload)
{
	const bool directory =
		(name.len > 0 && name.ptr[name.len - 1] == '/') != 0;
	return klist_emit(list,
			  &(struct kentry){
				  .e = {
					  .name = name,
					  .link = link,
					  .uncompressed_size = meta->size,
					  .modification_time =
						  meta->modification_time,
					  .kind = directory ?
							  KERNEL_ENTRY_DIRECTORY :
							  KERNEL_ENTRY_FILE,
					  .is_encrypted =
						  meta->encrypted != 0,
					  .size_known = true,
				  },
				  .payload = payload,
			  },
			  nullptr);
}

static int engine_child_order(const knamed *candidate,
			      const uint8_t *parent_name, size_t parent_length)
{
	const size_t common = candidate->length < parent_length ?
				      candidate->length :
				      parent_length;
	const int order = memcmp(candidate->name, parent_name, common);
	if (order != 0) {
		return order;
	}
	if (candidate->length <= parent_length) {
		return -1;
	}
	const uint8_t byte = candidate->name[parent_length];
	if (byte != '/') {
		return byte < '/' ? -1 : 1;
	}
	return candidate->length == parent_length + 1 ? 0 : 1;
}

static bool engine_has_child(const knamed *sorted, size_t count,
			     const uint8_t *parent_name, size_t parent_length)
{
	size_t low = 0;
	size_t high = count;
	while (low < high) {
		const size_t mid = low + ((high - low) / 2);
		if (engine_child_order(&sorted[mid], parent_name,
				       parent_length) < 0) {
			low = mid + 1;
		} else {
			high = mid;
		}
	}
	while (low < count && engine_child_order(&sorted[low], parent_name,
						 parent_length) == 0) {
		low++;
	}
	if (low == count) {
		return false;
	}
	const knamed *child = &sorted[low];
	return (child->length > parent_length + 1 &&
		child->name[parent_length] == '/' &&
		memcmp(child->name, parent_name, parent_length) == 0) != 0;
}

static kernel_status engine_mark_directories(struct kernel_context *context)
{
	const size_t count = context->entry_total;
	if (count < 2) {
		return KERNEL_STATUS_OK;
	}
	kernel_status status = KERNEL_STATUS_OK;
	const karena_mark mark = karena_mark_here(&context->arena);
	knamed *sorted = kernel_bump(context, count * sizeof(*sorted), &status);
	if (sorted == nullptr) {
		return status;
	}
	for (size_t index = 0; index < count; index++) {
		const kernel_entry *entry = &context->entries[index];
		sorted[index] =
			(knamed){ entry->name.ptr, entry->name.len, index };
	}
	qsort(sorted, count, sizeof(*sorted), knamed_order);

	for (size_t index = 0; index < count; index++) {
		const knamed *parent = &sorted[index];
		kernel_entry *entry = &context->entries[parent->index];
		if (entry->kind != KERNEL_ENTRY_FILE) {
			continue;
		}
		if (engine_has_child(sorted, count, parent->name,
				     parent->length)) {
			entry->kind = KERNEL_ENTRY_DIRECTORY;
		}
	}
	karena_rewind(&context->arena, mark);
	return KERNEL_STATUS_OK;
}

static kernel_status engine_open_entries(struct kernel_context *context,
					 kernel_env_slot *slots,
					 uint16_t profile, size_t count,
					 kernel_slice password)
{
	const uint64_t requirement = engine_requirement(context, count);
	if (requirement == UINT64_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	engine_env it;
	kernel_status status =
		engine_env_begin(context, &it, (size_t)requirement);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	size_t name_capacity = ENGINE_NAME_INITIAL;
	unsigned rounds = 0;
	size_t staged = 0;
	klisting list = { .context = context, .fill = true };
	for (size_t index = 0; index < count; index++) {
		const size_t slot_count = engine_entry_slots(
			context, slots, password, index, name_capacity);
		karena_reclaim(&it.env->arena, it.base + staged);
		kernel_env_plan *plan = nullptr;
		status = engine_run(it.env, context, slots, slot_count, profile,
				    &plan);
		if (status == KERNEL_STATUS_INSUFFICIENT_CAPACITY) {
			if (name_capacity >= ENGINE_NAME_MAX ||
			    rounds >= ENGINE_NAME_ROUNDS) {
				kernel_env_destroy(it.env);
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			rounds++;
			name_capacity *= 2;
			index--;
			continue;
		}
		if (status != KERNEL_STATUS_OK) {
			kernel_env_destroy(it.env);
			return status;
		}
		engine_meta meta = { 0 };
		kernel_slice borrowed_name = { nullptr, 0 };
		kernel_slice borrowed_link = { nullptr, 0 };
		status = engine_read(plan, false, 0, &borrowed_name,
				     &borrowed_link, &meta);
		if (status != KERNEL_STATUS_OK) {
			kernel_env_destroy(it.env);
			return status;
		}
		uint8_t *const base = it.env->arena.base + it.base + staged;
		if (borrowed_name.len != 0) {
			memmove(base, borrowed_name.ptr, borrowed_name.len);
		}
		uint8_t *const link_at = base + borrowed_name.len;
		if (borrowed_link.len != 0) {
			memmove(link_at, borrowed_link.ptr, borrowed_link.len);
		}
		staged += borrowed_name.len + borrowed_link.len;
		const kernel_slice name = { borrowed_name.len == 0 ?
						    kernel_absent(context) :
						    base,
					    borrowed_name.len };
		const kernel_slice link = { borrowed_link.len == 0 ?
						    kernel_absent(context) :
						    link_at,
					    borrowed_link.len };
		status = engine_emit(&list, &meta, name, link, index);
		if (status != KERNEL_STATUS_OK) {
			kernel_env_destroy(it.env);
			return status;
		}
	}
	kernel_env_destroy(it.env);
	return KERNEL_STATUS_OK;
}

static kernel_status engine_open_manifest(struct kernel_context *context,
					  kernel_env_slot *slots,
					  uint16_t profile, size_t count,
					  kernel_slice password)
{
	const uint64_t requirement = engine_requirement(context, count);
	if (requirement == UINT64_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	size_t name_capacity = ENGINE_NAME_INITIAL;
	unsigned rounds = 0;
	for (;;) {
		const size_t slot_count = engine_manifest_slots(
			context, slots, password, name_capacity);
		engine_env it;
		kernel_status status =
			engine_env_begin(context, &it, (size_t)requirement);
		if (status != KERNEL_STATUS_OK) {
			return status;
		}
		kernel_env_plan *plan = nullptr;
		status = engine_run(it.env, context, slots, slot_count, profile,
				    &plan);
		if (status == KERNEL_STATUS_OK) {
			plan->manifest = true;
			plan->manifest_entries = count;
			status = kernel_env_run_status(plan);
		}
		if (status == KERNEL_STATUS_UNSUPPORTED) {
			engine_env_abort(context, &it);
			return KERNEL_STATUS_UNSUPPORTED;
		}
		if (status == KERNEL_STATUS_INSUFFICIENT_CAPACITY) {
			if (name_capacity >= ENGINE_NAME_MAX ||
			    rounds >= ENGINE_NAME_ROUNDS) {
				engine_env_abort(context, &it);
				return KERNEL_STATUS_RESOURCE_LIMIT;
			}
			rounds++;
			name_capacity *= 2;
			engine_env_abort(context, &it);
			continue;
		}
		if (status != KERNEL_STATUS_OK) {
			engine_env_abort(context, &it);
			return status;
		}
		size_t entries = 0;
		status = kernel_env_plan_manifest_begin(plan, &entries);
		if (status != KERNEL_STATUS_OK || entries != count) {
			engine_env_abort(context, &it);
			return status != KERNEL_STATUS_OK ?
				       status :
				       KERNEL_STATUS_INVALID_DATA;
		}
		klisting list = { .context = context, .fill = true };
		for (size_t index = 0; index < entries; index++) {
			engine_meta meta = { 0 };
			kernel_slice name = { nullptr, 0 };
			kernel_slice link = { nullptr, 0 };
			status = engine_read(plan, true, index, &name, &link,
					     &meta);
			if (status != KERNEL_STATUS_OK) {
				engine_env_abort(context, &it);
				return status;
			}
			if (name.len == 0) {
				name.ptr = kernel_absent(context);
			}
			if (link.len == 0) {
				link.ptr = kernel_absent(context);
			}
			status = engine_emit(&list, &meta, name, link, index);
			if (status != KERNEL_STATUS_OK) {
				engine_env_abort(context, &it);
				return status;
			}
		}
		kernel_env_destroy(it.env);
		return KERNEL_STATUS_OK;
	}
}

static kernel_status engine_open_walk(struct kernel_context *context,
				      kernel_slice password)
{
	const uint16_t profile =
		context->route == nullptr ? 0 : context->route->profile;
	if (profile == 0) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	size_t count = 0;
	kernel_status status = engine_count(context, profile, password, &count);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = kernel_reserve(context, count, 0);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (count == 0) {
		kernel_seal(context);
		return KERNEL_STATUS_OK;
	}
	if (context->volume_count > SIZE_MAX - ENGINE_EXTRA_SLOTS ||
	    (context->volume_count + ENGINE_EXTRA_SLOTS) >
		    SIZE_MAX / sizeof(kernel_env_slot)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_env_slot *slots = kernel_bump(
		context,
		(context->volume_count + ENGINE_EXTRA_SLOTS) * sizeof(*slots),
		&status);
	if (slots == nullptr) {
		return status;
	}
	status = engine_open_manifest(context, slots, profile, count, password);
	if (status == KERNEL_STATUS_UNSUPPORTED) {
		status = engine_open_entries(context, slots, profile, count,
					     password);
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	status = engine_mark_directories(context);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	kernel_seal(context);
	return KERNEL_STATUS_OK;
}

kernel_status kernel_engine_open(struct kernel_context *context,
				 kernel_slice password)
{
	return engine_open_walk(context, password);
}
