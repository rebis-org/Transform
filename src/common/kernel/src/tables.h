#ifndef KERNEL_TABLES_H
#define KERNEL_TABLES_H

#include "kernel.h"

struct kernel_kind_row {
	const char *wire_name;
	const char *const *aliases;
};

struct kernel_kind_compound {
	const char *suffix;
	kernel_name_kind kind;
};
extern const struct kernel_kind_row kernel_kind_table[];
extern const size_t kernel_kind_count;
extern const struct kernel_kind_compound kernel_kind_compounds[];
extern const size_t kernel_kind_compound_count;

struct kernel_volume_scheme {
	kernel_format format;
	const char *prefix;
	const char *suffix;
	const char *terminal;
	uint8_t width;
	uint8_t minimum;
	uint8_t run_floor;
	bool bare_head;
	bool byte_split;
};

struct kernel_volume_base {
	const char *base;
	kernel_format format;
};
extern const struct kernel_volume_scheme kernel_volume_schemes[];
extern const size_t kernel_volume_scheme_count;
extern const struct kernel_volume_base kernel_volume_bases[];
extern const size_t kernel_volume_base_count;
#endif
