#ifndef KERNEL_ENV_H
#define KERNEL_ENV_H
#include <stdatomic.h>
#include "primitives.h"
#include "vocab/tables.h"
#ifdef KERNEL_HAVE_STDK
#include "stdk.h"
#else
typedef struct stdk_node stdk_node;
#endif
struct kernel_env {
	uint8_t live;
	karena arena;
};

static inline karena_mark env_mark_here(const kernel_env *env)
{
	return karena_mark_here(&env->arena);
}

static inline void env_rewind(kernel_env *env, karena_mark mark)
{
	karena_rewind(&env->arena, mark);
}

static inline void env_commit(kernel_env *env)
{
	karena_commit(&env->arena);
}

static inline void env_reclaim(kernel_env *env, karena_mark mark)
{
	karena_reclaim(&env->arena, mark);
}

static inline void *env_bump(kernel_env *env, size_t size, size_t align)
{
	return karena_claim(&env->arena, size, align);
}

enum env_slot_scope {
	ENV_SCOPE_TOP = 0,
	ENV_SCOPE_ENTRY = 1,
	ENV_SCOPE_BOUNDARY = 2,
};

#define ENV_META_ANY 0xFFU

struct env_slot_traits {
	uint8_t repr;
	uint8_t cardinality;
	uint8_t scope;
	uint8_t kind;
	bool request;
};

const struct env_slot_traits *env_traits(kernel_env_slot_op op);

struct kernel_env_param_slot {
	kernel_env_slot spec;
	stdk_node *bound;
};

struct kernel_env_plan {
	kernel_env *env;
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

	atomic_bool cancelled;
	bool source_borrowed;
	kernel_status outcome;
	const uint8_t *response;
	size_t response_length;

	bool manifest;
	size_t manifest_entries;
	stdk_node *manifest_groups;
};

bool env_live(const kernel_env *env);
bool env_plan_live(const kernel_env_plan *plan);

static inline kernel_status env_status(uint32_t status)
{
	return status <= (uint32_t)KERNEL_STATUS_CONFLICT ?
		       (kernel_status)status :
		       KERNEL_STATUS_INTERNAL_FAILURE;
}

struct env_response_chain {
	stdk_node *response;
	stdk_node *diagnostic_root;
	stdk_node *diagnostics[kcount(kernel_vocab_diagnostics)];
};

stdk_node *env_build_diagnostic(const struct env_response_chain *chain,
				uint16_t id);
stdk_node *env_build_request(kernel_env *env, kernel_env_plan *plan,
			     uint8_t *sink, uint64_t sink_capacity);
bool env_build_response(kernel_env *env, struct env_response_chain *chain);
kernel_status env_build_response_params(kernel_env *env, kernel_env_plan *plan,
					stdk_node *response);
kernel_status env_build_response_groups(kernel_env *env, kernel_env_plan *plan,
					stdk_node *response);
kernel_status kernel_env_plan_manifest_begin(kernel_env_plan *plan,
					     size_t *out_entries);
kernel_status kernel_env_plan_read_manifest_word(kernel_env_plan *plan,
						 size_t entry, uint16_t param,
						 uint64_t *out);
kernel_status kernel_env_plan_read_manifest_bytes(kernel_env_plan *plan,
						  size_t entry, uint16_t param,
						  kernel_out *out);

static inline kernel_status kernel_env_run_status(kernel_env_plan *plan)
{
	kernel_slice response = { NULL, 0 };
	const kernel_status scheduled = kernel_env_run(plan, NULL, NULL, NULL);
	return scheduled == KERNEL_STATUS_OK ?
		       kernel_env_plan_response(plan, &response) :
		       scheduled;
}
#endif
