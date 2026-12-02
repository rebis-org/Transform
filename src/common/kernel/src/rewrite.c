#include <stdlib.h>
#include <string.h>

#include "bytes.h"
#include "container.h"
#include "envelope/envelope.h"
#include "text.h"
#include "vocab.h"

static bool rw_name_valid(kernel_slice name)
{
	if (name.len == 0 || name.len > KERNEL_PATH_LIMIT ||
	    name.ptr == nullptr || name.ptr[0] == '/' ||
	    name.ptr[name.len - 1] == '/') {
		return false;
	}
	size_t segment = 0;
	for (size_t index = 0; index < name.len; index++) {
		const uint8_t ch = name.ptr[index];
		if (ch == 0) {
			return false;
		}
		if (ch == '/') {
			if (segment == 1 && name.ptr[index - 1] == '.') {
				return false;
			}
			if (segment == 2 && name.ptr[index - 1] == '.' &&
			    name.ptr[index - 2] == '.') {
				return false;
			}
			segment = 0;
			continue;
		}
		segment++;
	}
	if (segment == 1 && name.ptr[name.len - 1] == '.') {
		return false;
	}
	if (segment == 2 && name.ptr[name.len - 1] == '.' &&
	    name.ptr[name.len - 2] == '.') {
		return false;
	}
	return true;
}

static const struct kformat_row *rw_route(kernel_context *source)
{
	const struct kformat_row *route = source == nullptr ? nullptr :
							      source->route;
	return (route != nullptr && route->writable) != 0 ? route : nullptr;
}

static kernel_status rw_env_read_payload(kernel_envelope *env,
					 kernel_context *source, size_t index,
					 size_t initial_capacity,
					 kernel_slice *out_payload)
{
	if (env == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const struct kformat_row *route = rw_route(source);
	if (route == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const karena_mark mark = karena_mark_here(&env->arena);
	const kernel_env_slot slots[1] = {
		{ .bytes = { nullptr, 0 },
		  .word = index,
		  .op = KERNEL_ENVELOPE_SCALAR,
		  .param = KERNEL_PARAM_ARCHIVE_ORDINAL },
	};
	const kernel_env_call call = {
		.source = { source->data, source->size },
		.slots = slots,
		.slot_count = 1,
		.sink_capacity = initial_capacity,
		.operation = KERNEL_OP_READ,
		.profile = route->profile,
		.source_kind = KERNEL_ENVELOPE_SOURCE_BORROW,
	};
	kernel_env_plan *plan = nullptr;
	kernel_status status = kernel_env_plan_create(env, &call, &plan);
	if (status == KERNEL_STATUS_OK) {
		status = kernel_env_run_status(plan);
	}
	kernel_slice response = { nullptr, 0 };
	if (status == KERNEL_STATUS_OK) {
		status = kernel_env_plan_response(plan, &response);
	}
	if (status == KERNEL_STATUS_OK) {
		status = kernel_dup(source, response, out_payload);
	}
	karena_reclaim(&env->arena, mark);
	return status;
}

static kernel_status rw_load_payload(kernel_envelope *env,
				     kernel_context *source, size_t index,
				     const kernel_entry *entry,
				     kernel_slice *out_payload)
{
	const kernel_status materializable = kentry_payload(entry);
	if (materializable != KERNEL_STATUS_OK) {
		return materializable;
	}
	const uint64_t size = entry->uncompressed_size;
	if (entry->compression_method != 0) {
		const size_t initial = (size_t)(size > 4096 ? size : 4096);
		return rw_env_read_payload(env, source, index, initial,
					   out_payload);
	}
	kernel_entry_view view = { 0 };
	kernel_entry_page page = {
		.first = index,
		.entries = &view,
		.capacity = 1,
	};
	kernel_status status = kernel_page(source, &page);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	if (view.payload.ptr == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	return kernel_dup(source, view.payload, out_payload);
}

typedef struct rw_index {
	const kernel_edit_op **rows;
	size_t count;
} rw_index;

static int rw_index_order(const void *left, const void *right)
{
	const kernel_edit_op *const *const a =
		(const kernel_edit_op *const *const)left;
	const kernel_edit_op *const *const b =
		(const kernel_edit_op *const *const)right;
	return (*a)->index<(*b)->index ? -1 : (*a)->index>(*b)->index;
}

static kernel_status rw_index_build(kernel_context *source,
				    const kernel_edit_op *ops, size_t op_count,
				    rw_index *out)
{
	size_t count = 0;
	for (size_t index = 0; index < op_count; index++) {
		if (ops[index].kind != KERNEL_EDIT_ADD) {
			count++;
		}
	}
	out->rows = nullptr;
	out->count = count;
	if (count == 0) {
		return KERNEL_STATUS_OK;
	}
	kernel_status status = KERNEL_STATUS_OK;
	const kernel_edit_op **rows = (const kernel_edit_op **)kernel_bump(
		source, count * sizeof(*rows), &status);
	if (rows == nullptr) {
		return status;
	}
	size_t filled = 0;
	for (size_t index = 0; index < op_count; index++) {
		if (ops[index].kind != KERNEL_EDIT_ADD) {
			rows[filled++] = &ops[index];
		}
	}
	qsort((void *)rows, count, sizeof(*rows), rw_index_order);
	out->rows = rows;
	return KERNEL_STATUS_OK;
}

static const kernel_edit_op *rw_index_find(const rw_index *index, size_t at)
{
	size_t low = 0;
	size_t high = index->count;
	while (low < high) {
		const size_t mid = low + ((high - low) / 2);
		if (index->rows[mid]->index < at) {
			low = mid + 1;
		} else {
			high = mid;
		}
	}
	return low < index->count && index->rows[low]->index == at ?
		       index->rows[low] :
		       nullptr;
}

struct rw_facts {
	kernel_slice name;
	kernel_name_encoding name_encoding;
	size_t link_length;
	size_t payload_length;
	size_t stored_length;
	kernel_slice replacement;
	bool is_link;
	bool is_file;
};

static bool rw_op_valid(const kernel_edit_op *op, size_t count)
{
	switch (op->kind) {
	case KERNEL_EDIT_DELETE:
		return op->index < count;
	case KERNEL_EDIT_RENAME:
		return (op->index < count && rw_name_valid(op->name)) != 0;
	case KERNEL_EDIT_REPLACE:
		return (op->index < count && (op->payload.ptr != nullptr ||
					      op->payload.len == 0)) != 0;
	case KERNEL_EDIT_ADD:
		return (rw_name_valid(op->name) &&
			(op->payload.ptr != nullptr || op->payload.len == 0)) !=
		       0;
	}
	return false;
}

static kernel_status rw_facts_of(kernel_context *source, size_t at,
				 const kernel_edit_op *op, struct rw_facts *out)
{
	const kernel_entry *entry = &source->entries[at];
	*out = (struct rw_facts){
		.name = entry->name,
		.name_encoding = entry->name_encoding,
		.link_length = entry->link.len,
	};

	if (!ksize_from(entry->uncompressed_size, nullptr) ||
	    !ksize_from(entry->compressed_size, nullptr)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (op != nullptr && op->kind == KERNEL_EDIT_RENAME) {
		out->name = op->name;
		out->name_encoding = KERNEL_NAME_ENCODING_UTF8;
	}
	if (entry->kind == KERNEL_ENTRY_SYMLINK ||
	    entry->kind == KERNEL_ENTRY_HARDLINK) {
		if (op != nullptr && op->kind == KERNEL_EDIT_REPLACE) {
			return KERNEL_STATUS_UNSUPPORTED;
		}
		out->is_link = true;
		return KERNEL_STATUS_OK;
	}
	if (entry->kind != KERNEL_ENTRY_FILE) {
		return KERNEL_STATUS_OK;
	}
	out->is_file = true;
	if (op != nullptr && op->kind == KERNEL_EDIT_REPLACE) {
		out->replacement = op->payload;
		out->payload_length = op->payload.len;
		out->stored_length = op->payload.len;
		return KERNEL_STATUS_OK;
	}
	const kernel_status ready = kentry_payload(entry);
	if (ready != KERNEL_STATUS_OK) {
		return ready;
	}
	out->payload_length = (size_t)entry->uncompressed_size;
	out->stored_length = entry->compression_method == 0 ?
				     out->payload_length :
				     (size_t)entry->compressed_size;
	return KERNEL_STATUS_OK;
}

static kernel_status rw_validate(kernel_context *source,
				 const kernel_edit_op *ops, size_t op_count)
{
	if (source == nullptr || (ops == nullptr && op_count > 0)) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (rw_route(source) == nullptr) {
		return KERNEL_STATUS_UNSUPPORTED;
	}
	const size_t count = source->entry_total;
	for (size_t index = 0; index < op_count; index++) {
		if (!rw_op_valid(&ops[index], count)) {
			return KERNEL_STATUS_INVALID_CALL;
		}
	}
	const karena_mark mark = karena_mark_here(&source->arena);
	rw_index script;
	kernel_status status = rw_index_build(source, ops, op_count, &script);
	if (status != KERNEL_STATUS_OK) {
		karena_rewind(&source->arena, mark);
		return status;
	}
	status = KERNEL_STATUS_OK;
	for (size_t at = 0; at + 1 < script.count; at++) {
		if (script.rows[at]->index == script.rows[at + 1]->index) {
			status = KERNEL_STATUS_INVALID_CALL;
			break;
		}
	}
	karena_rewind(&source->arena, mark);
	return status;
}

static kernel_status rw_unique(kernel_context *source,
			       const kernel_entry_view *items, size_t count,
			       const uint8_t *introduced)
{
	if (count < 2) {
		return KERNEL_STATUS_OK;
	}
	kernel_status status = KERNEL_STATUS_OK;
	const karena_mark mark = karena_mark_here(&source->arena);
	knamed *sorted = kernel_bump(source, count * sizeof(*sorted), &status);
	if (sorted == nullptr) {
		return status;
	}
	for (size_t index = 0; index < count; index++) {
		sorted[index] = (knamed){ items[index].entry.name.ptr,
					  items[index].entry.name.len, index };
	}
	qsort(sorted, count, sizeof(*sorted), knamed_order);
	kernel_status verdict = KERNEL_STATUS_OK;
	for (size_t index = 0; index + 1 < count; index++) {
		const knamed *left = &sorted[index];
		const knamed *right = &sorted[index + 1];
		if (left->length == right->length &&
		    memcmp(left->name, right->name, left->length) == 0 &&
		    (introduced[left->index] != 0 ||
		     introduced[right->index] != 0)) {
			verdict = KERNEL_STATUS_INVALID_CALL;
			break;
		}
	}
	karena_rewind(&source->arena, mark);
	return verdict;
}

#define RW_READ_FLOOR ((size_t)4096)
#define RW_SINK_FLOOR ((size_t)512 * 1024)
#define RW_PLAN_SLACK ((size_t)16 * 1024 * 1024)

static kernel_status rw_sum(size_t *total, size_t extra)
{
	if (*total > SIZE_MAX - extra) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	*total += extra;
	return KERNEL_STATUS_OK;
}

static kernel_status rw_sum_rows(size_t *total, size_t count, size_t width)
{
	size_t bytes = 0;
	if (kckd_mul(&bytes, count, width)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	return rw_sum(total, karena_round(bytes));
}

static size_t rw_capacity(size_t count, size_t op_count)
{
	size_t capacity = 0;
	if (!kadd(count, op_count, SIZE_MAX, &capacity) ||
	    !kadd(capacity, 1, SIZE_MAX, &capacity)) {
		return SIZE_MAX;
	}
	return capacity;
}

static size_t rw_slot_count(size_t count, bool tar)
{
	size_t slots = 0;
	if (kckd_mul(&slots, count, tar ? 9 : 5)) {
		return SIZE_MAX;
	}
	return slots;
}

kernel_status kernel_rewrite_demand(kernel_context *source,
				    const kernel_edit_op *ops, size_t op_count,
				    kernel_rewrite_budget *out_budget)
{
	if (out_budget == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	kernel_status status = rw_validate(source, ops, op_count);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const size_t count = source->entry_total;
	const size_t capacity = rw_capacity(count, op_count);
	if (capacity == SIZE_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const karena_mark mark = karena_mark_here(&source->arena);
	rw_index script;
	ktry(rw_index_build(source, ops, op_count, &script));
	size_t materialized = 0;
	size_t copies = 0;
	size_t output = 0;
	size_t largest = 0;
	ktry(rw_sum_rows(&materialized, script.count,
			 sizeof(kernel_edit_op *)));
	ktry(rw_sum_rows(&materialized, capacity, sizeof(kernel_entry_view)));
	ktry(rw_sum_rows(&materialized, capacity, 1));
	for (size_t at = 0; at < count; at++) {
		const kernel_edit_op *op = rw_index_find(&script, at);
		if (op != nullptr && op->kind == KERNEL_EDIT_DELETE) {
			continue;
		}
		struct rw_facts facts;
		ktry(rw_facts_of(source, at, op, &facts));
		ktry(rw_sum_rows(&materialized, 1, facts.name.len));
		ktry(rw_sum_rows(&copies, 1, facts.name.len));
		if (facts.is_link) {
			ktry(rw_sum_rows(&materialized, 1, facts.link_length));
			continue;
		}
		if (!facts.is_file) {
			continue;
		}
		ktry(rw_sum_rows(&materialized, 1, facts.payload_length));
		ktry(rw_sum_rows(&copies, 1, facts.payload_length));
		ktry(rw_sum(&output, facts.stored_length));
		if (facts.payload_length > largest) {
			largest = facts.payload_length;
		}
	}
	for (size_t index = 0; index < op_count; index++) {
		const kernel_edit_op *op = &ops[index];
		if (op->kind != KERNEL_EDIT_ADD) {
			continue;
		}
		ktry(rw_sum_rows(&materialized, 1, op->name.len));
		ktry(rw_sum_rows(&materialized, 1, op->payload.len));
		ktry(rw_sum_rows(&copies, 1, op->name.len + op->payload.len));
		ktry(rw_sum(&output, op->payload.len));
		if (op->payload.len > largest) {
			largest = op->payload.len;
		}
	}
	ktry(rw_sum_rows(&materialized, capacity, sizeof(knamed)));
	const size_t source_size = source->size;
	size_t doubled = 0;
	size_t sink = 0;
	if (kckd_mul(&doubled, source_size, 2)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	sink = doubled > RW_SINK_FLOOR ? doubled : RW_SINK_FLOOR;
	size_t read_peak = largest > RW_READ_FLOOR ? largest : RW_READ_FLOOR;
	ktry(rw_sum(&read_peak, read_peak));
	ktry(rw_sum(&read_peak, (size_t)ENVELOPE_WORKSPACE_FLOOR));
	ktry(rw_sum(&read_peak, karena_round(64 * 1024)));
	size_t write_peak = 0;
	ktry(rw_sum(&write_peak, copies));
	ktry(rw_sum_rows(&write_peak,
			 rw_slot_count(capacity,
				       source->format == KERNEL_FORMAT_TAR),
			 sizeof(kernel_env_slot)));
	size_t sink_peak = 0;
	ktry(rw_sum(&sink_peak, sink));
	ktry(rw_sum(&sink_peak, sink));
	if (output > sink_peak) {
		sink_peak = output;
	}
	ktry(rw_sum(&write_peak, sink_peak));
	ktry(rw_sum(&write_peak, (size_t)ENVELOPE_WORKSPACE_FLOOR));
	ktry(rw_sum(&write_peak, karena_round(64 * 1024)));
	ktry(rw_sum(&write_peak, RW_PLAN_SLACK));
	out_budget->source = materialized;
	out_budget->envelope = read_peak > write_peak ? read_peak : write_peak;
fail:
	karena_rewind(&source->arena, mark);
	return status;
}

static kernel_status rw_materialize(kernel_envelope *env,
				    kernel_context *source,
				    const kernel_edit_op *ops, size_t op_count,
				    kernel_entry_view **out_items,
				    size_t *out_count)
{
	kernel_status status = rw_validate(source, ops, op_count);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const size_t count = source->entry_total;
	const size_t capacity = rw_capacity(count, op_count);
	if (capacity == SIZE_MAX) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const karena_mark mark = karena_mark_here(&source->arena);
	kernel_status claim_status = KERNEL_STATUS_OK;
	rw_index script;
	status = rw_index_build(source, ops, op_count, &script);
	if (status != KERNEL_STATUS_OK) {
		goto fail;
	}
	size_t item_bytes = 0;
	if (kckd_mul(&item_bytes, capacity, sizeof(kernel_entry_view))) {
		status = KERNEL_STATUS_RESOURCE_LIMIT;
		goto fail;
	}
	kernel_entry_view *items = (kernel_entry_view *)kernel_bump(
		source, item_bytes, &claim_status);
	if (items == nullptr) {
		status = claim_status;
		goto fail;
	}
	uint8_t *introduced = kernel_bump(source, capacity, &claim_status);
	if (introduced == nullptr) {
		status = claim_status;
		goto fail;
	}
	size_t used = 0;
	for (size_t at = 0; at < count; at++) {
		const kernel_entry *entry = &source->entries[at];
		const kernel_edit_op *op = rw_index_find(&script, at);
		if (op != nullptr && op->kind == KERNEL_EDIT_DELETE) {
			continue;
		}
		struct rw_facts facts;
		status = rw_facts_of(source, at, op, &facts);
		if (status != KERNEL_STATUS_OK) {
			goto fail;
		}
		const size_t slot = used++;
		kernel_entry_view *item = &items[slot];
		*item = (kernel_entry_view){ 0 };
		introduced[slot] =
			(op != nullptr && op->kind == KERNEL_EDIT_RENAME) != 0;
		status = kernel_dup(source, facts.name, &item->entry.name);
		if (status != KERNEL_STATUS_OK) {
			goto fail;
		}
		item->entry.modification_time = entry->modification_time;
		item->entry.kind = entry->kind;
		item->entry.name_encoding = facts.name_encoding;
		item->entry.link = (kernel_slice){ kernel_absent(source), 0 };
		item->payload = (kernel_slice){ kernel_absent(source), 0 };
		if (facts.is_link) {
			kernel_slice link = { entry->link.ptr,
					      facts.link_length };
			status = kernel_dup(source, link, &item->entry.link);
			if (status != KERNEL_STATUS_OK) {
				goto fail;
			}
			continue;
		}
		if (!facts.is_file) {
			continue;
		}
		if (facts.replacement.ptr != nullptr) {
			status = kernel_dup(source, facts.replacement,
					    &item->payload);
			if (status != KERNEL_STATUS_OK) {
				goto fail;
			}
			continue;
		}
		status =
			rw_load_payload(env, source, at, entry, &item->payload);
		if (status != KERNEL_STATUS_OK) {
			goto fail;
		}
	}
	for (size_t index = 0; index < op_count; index++) {
		const kernel_edit_op *op = &ops[index];
		if (op->kind != KERNEL_EDIT_ADD) {
			continue;
		}
		kernel_entry_view *item = &items[used];
		introduced[used++] = 1;
		*item = (kernel_entry_view){ 0 };
		status = kernel_dup(source, op->name, &item->entry.name);
		if (status != KERNEL_STATUS_OK) {
			goto fail;
		}
		item->entry.link = (kernel_slice){ kernel_absent(source), 0 };
		item->entry.modification_time = op->modification_time;
		item->entry.kind = KERNEL_ENTRY_FILE;
		status = kernel_dup(source, op->payload, &item->payload);
		if (status != KERNEL_STATUS_OK) {
			goto fail;
		}
	}
	status = rw_unique(source, items, used, introduced);
	if (status != KERNEL_STATUS_OK) {
		goto fail;
	}
	*out_items = items;
	*out_count = used;
	return KERNEL_STATUS_OK;
fail:
	karena_rewind(&source->arena, mark);
	return status;
}

kernel_status kernel_rewrite_preview(kernel_envelope *env,
				     kernel_context *source,
				     const kernel_edit_op *ops, size_t op_count,
				     kernel_entry_view **out_items,
				     size_t *out_count)
{
	if (out_items == nullptr || out_count == nullptr || source == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	return rw_materialize(env, source, ops, op_count, out_items, out_count);
}

static uint64_t rw_typeflag(kernel_entry_kind kind)
{
	switch (kind) {
	case KERNEL_ENTRY_DIRECTORY:
		return 0x35;
	case KERNEL_ENTRY_SYMLINK:
		return 0x32;
	case KERNEL_ENTRY_HARDLINK:
		return 0x31;
	case KERNEL_ENTRY_FILE:
	default:
		return 0x30;
	}
}

static kernel_env_slot *rw_plan_entry(kernel_env_slot *slot,
				      const kernel_entry_view *item, bool tar)
{
	kernel_env_slot *cursor = slot;
	*cursor++ = (kernel_env_slot){ .op = KERNEL_ENVELOPE_ENTRY_BEGIN };
	*cursor++ = (kernel_env_slot){ .bytes = item->entry.name,
				       .op = KERNEL_ENVELOPE_ENTRY_BYTES,
				       .param = KERNEL_PARAM_ENTRY_NAME };
	*cursor++ = (kernel_env_slot){ .bytes = item->payload,
				       .op = KERNEL_ENVELOPE_ENTRY_BYTES,
				       .param = KERNEL_PARAM_ENTRY_DATA };

	*cursor++ = (kernel_env_slot){
		.word = item->entry.mode,
		.op = KERNEL_ENVELOPE_ENTRY_SCALAR,
		.param = KERNEL_PARAM_ENTRY_MODE,
	};
	if (tar) {
		*cursor++ = (kernel_env_slot){
			.word = item->entry.modification_time,
			.op = KERNEL_ENVELOPE_ENTRY_SCALAR,
			.param = KERNEL_PARAM_ENTRY_MTIME,
		};
		*cursor++ = (kernel_env_slot){
			.word = rw_typeflag(item->entry.kind),
			.op = KERNEL_ENVELOPE_ENTRY_SCALAR,
			.param = KERNEL_PARAM_ENTRY_TYPEFLAG,
		};
		*cursor++ = (kernel_env_slot){
			.bytes = item->entry.link,
			.op = KERNEL_ENVELOPE_ENTRY_BYTES,
			.param = KERNEL_PARAM_ENTRY_LINK_NAME,
		};
		*cursor++ =
			(kernel_env_slot){ .word = 0,
					   .op = KERNEL_ENVELOPE_ENTRY_SCALAR,
					   .param = KERNEL_PARAM_ENTRY_UID };
	}
	*cursor++ = (kernel_env_slot){ .op = KERNEL_ENVELOPE_ENTRY_END };
	return cursor;
}

kernel_status
kernel_rewrite_plan_provider(kernel_envelope *env, kernel_context *source,
			     uint64_t provider, const kernel_edit_op *ops,
			     size_t op_count, kernel_env_plan **out_plan)
{
	if (env == nullptr || out_plan == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	kernel_entry_view *items = nullptr;
	size_t count = 0;
	kernel_status status =
		rw_materialize(env, source, ops, op_count, &items, &count);
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const struct kformat_row *route = rw_route(source);
	const bool tar = source->format == KERNEL_FORMAT_TAR;
	size_t slot_count = rw_slot_count(count, tar);
	if (slot_count == SIZE_MAX ||
	    slot_count > SIZE_MAX / sizeof(kernel_env_slot)) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	kernel_env_slot *slots = nullptr;
	if (slot_count != 0) {
		slots = kernel_bump(source, slot_count * sizeof(*slots),
				    &status);
		if (slots == nullptr) {
			return status;
		}
	}
	kernel_env_slot *cursor = slots;
	for (size_t index = 0; index < count; index++) {
		cursor = rw_plan_entry(cursor, &items[index], tar);
	}
	const kernel_env_call call = {
		.slots = slots,
		.slot_count = slot_count,
		.sink_capacity = source->size > (512 * 1024) ?
					 ksat_mul(source->size, 2) :
					 (512 * 1024),
		.operation = KERNEL_OP_WRITE,
		.profile = route->profile,
	};
	return kernel_env_plan_create_provider(env, &call, provider, out_plan);
}

kernel_status kernel_rewrite_plan(kernel_envelope *env, kernel_context *source,
				  const kernel_edit_op *ops, size_t op_count,
				  kernel_env_plan **out_plan)
{
	return kernel_rewrite_plan_provider(env, source, 0, ops, op_count,
					    out_plan);
}
