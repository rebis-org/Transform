#ifndef KERNEL_ENVELOPE_H
#define KERNEL_ENVELOPE_H
#include <stdatomic.h>
#include "arena.h"
#include "bytes.h"
#include "vocab/tables.h"
#ifdef KERNEL_HAVE_STDK
#include "stdk.h"
#else
typedef struct stdk_node stdk_node;
#endif
struct kernel_envelope {
	uint8_t live;
	karena arena;
};

enum envelope_slot_scope {
	ENVELOPE_SCOPE_TOP = 0,
	ENVELOPE_SCOPE_ENTRY = 1,
	ENVELOPE_SCOPE_BOUNDARY = 2,
};

#define ENVELOPE_META_ANY	 0xFFU
#define ENVELOPE_WORKSPACE_FLOOR ((uint64_t)1 << 20)

struct envelope_slot_traits {
	uint8_t repr;
	uint8_t cardinality;
	uint8_t scope;
	uint8_t kind;
	bool request;
};

const struct envelope_slot_traits *envelope_traits(kernel_env_slot_op op);

struct kernel_env_param_slot {
	kernel_env_slot spec;
	stdk_node *bound;
};

struct kernel_env_plan {
	kernel_envelope *env;
	kernel_slice source;
	struct kernel_env_param_slot *slots;
	size_t slot_count;
	uint16_t operation;
	uint16_t profile;
	uint16_t target;
	size_t sink_capacity;
	uint64_t budget;
	uint64_t capabilities;
	uint64_t delivery_mode;
	uint64_t planning_bound;
	uint64_t provider;

	atomic_bool cancelled;
	bool source_borrowed;
	kernel_status outcome;
	const uint8_t *response;
	size_t response_length;

	bool manifest;
	size_t manifest_entries;
	stdk_node *manifest_groups;
	const stdk_node *manifest_cursor;
	size_t manifest_cursor_entry;
};

bool envelope_live(const kernel_envelope *env);
bool envelope_plan_live(const kernel_env_plan *plan);

static inline kernel_status envelope_status(uint32_t status)
{
	return status <= (uint32_t)KERNEL_STATUS_CONFLICT ?
		       (kernel_status)status :
		       KERNEL_STATUS_INTERNAL_FAILURE;
}

struct envelope_response_chain {
	stdk_node *response;
	stdk_node *diagnostic_root;
	stdk_node *diagnostics[kcount(kernel_vocab_diagnostics)];
};

stdk_node *
envelope_build_diagnostic(const struct envelope_response_chain *chain,
			  uint16_t id);
KERNEL_NODISCARD
kernel_status envelope_build_request(kernel_envelope *env,
				     kernel_env_plan *plan, uint8_t *sink,
				     uint64_t sink_capacity,
				     stdk_node **out_head);
KERNEL_NODISCARD
kernel_status envelope_build_response(kernel_envelope *env,
				      struct envelope_response_chain *chain);
KERNEL_NODISCARD
kernel_status envelope_build_response_params(kernel_envelope *env,
					     kernel_env_plan *plan,
					     stdk_node *response);
KERNEL_NODISCARD
kernel_status envelope_build_response_groups(kernel_envelope *env,
					     kernel_env_plan *plan,
					     stdk_node *response);
#define ENVELOPE_MANIFEST_WORD_MAX 8U

KERNEL_NODISCARD
kernel_status envelope_manifest_entry_read(kernel_env_plan *plan, size_t entry,
					   kernel_slice *name,
					   kernel_slice *link,
					   const uint16_t *word_params,
					   uint64_t *word_values,
					   size_t word_count);
KERNEL_NODISCARD
kernel_status kernel_env_plan_manifest_begin(kernel_env_plan *plan,
					     size_t *out_entries);
KERNEL_NODISCARD
kernel_status kernel_env_plan_borrow_bytes(kernel_env_plan *plan,
					   uint16_t param, size_t index,
					   kernel_slice *out);

static inline kernel_status kernel_env_run_status(kernel_env_plan *plan)
{
	kernel_slice response = { nullptr, 0 };
	const kernel_status scheduled =
		kernel_env_run(plan, nullptr, nullptr, nullptr);
	return scheduled == KERNEL_STATUS_OK ?
		       kernel_env_plan_response(plan, &response) :
		       scheduled;
}
#endif
