#ifndef QUICKJS_SHIM_H
#define QUICKJS_SHIM_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "quickjs.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
	uint64_t words[2];
} QjsValue;

enum {
	QJS_FAULT_NONE = 0,
	QJS_FAULT_EXCEPTION = 1,
	QJS_FAULT_OOM = 2,
};

QjsValue qjs_undefined(void);
JSValue qjs_throw_oom(JSContext *ctx);
QjsValue qjs_from_jsvalue(JSValue value);
JSValue qjs_to_jsvalue(QjsValue value);

bool qjs_is_exception(QjsValue value);
bool qjs_is_string(QjsValue value);
bool qjs_is_function(JSContext *ctx, QjsValue value);
void qjs_free_value(JSContext *ctx, QjsValue value);

QjsValue qjs_new_string(JSContext *ctx, const char *bytes, size_t length);
const char *qjs_to_cstring(JSContext *ctx, QjsValue value, size_t *length);
void qjs_free_cstring(JSContext *ctx, const char *string);
bool qjs_to_double(JSContext *ctx, QjsValue value, double *out);

QjsValue qjs_eval(JSContext *ctx, const char *code, size_t length,
		  const char *filename);
QjsValue qjs_get_global(JSContext *ctx, const char *name);
QjsValue qjs_call(JSContext *ctx, QjsValue function, const QjsValue *arguments,
		  int count);
bool qjs_define_function(JSContext *ctx, const char *name,
			 JSCFunctionMagic *function, int length, int magic);

char *qjs_take_exception(JSContext *ctx, int *fault_code);
void qjs_clear_exception(JSContext *ctx);

#ifdef __cplusplus
}
#endif
#endif
