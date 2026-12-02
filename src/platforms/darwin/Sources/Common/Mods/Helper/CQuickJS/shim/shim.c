#include "shim.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(sizeof(JSValue) <= sizeof(QjsValue),
	       "QjsValue must carry one JSValue.");

static QjsValue wrap(JSValue value)
{
	QjsValue out = { { 0, 0 } };
	memcpy(&out, &value, sizeof(value));
	return out;
}

static JSValue unwrap(QjsValue value)
{
	JSValue out;
	memset(&out, 0, sizeof(out));
	memcpy(&out, &value, sizeof(out));
	return out;
}

QjsValue qjs_from_jsvalue(JSValue value)
{
	return wrap(value);
}

JSValue qjs_to_jsvalue(QjsValue value)
{
	return unwrap(value);
}

QjsValue qjs_undefined(void)
{
	return wrap(JS_UNDEFINED);
}

JSValue qjs_throw_oom(JSContext *ctx)
{
	return JS_ThrowOutOfMemory(ctx);
}

bool qjs_is_exception(QjsValue value)
{
	return JS_IsException(unwrap(value));
}

bool qjs_is_string(QjsValue value)
{
	return JS_IsString(unwrap(value));
}

bool qjs_is_function(JSContext *ctx, QjsValue value)
{
	return JS_IsFunction(ctx, unwrap(value));
}

void qjs_free_value(JSContext *ctx, QjsValue value)
{
	JS_FreeValue(ctx, unwrap(value));
}

QjsValue qjs_new_string(JSContext *ctx, const char *bytes, size_t length)
{
	if (!bytes) {
		length = 0;
	}
	return wrap(JS_NewStringLen(ctx, bytes ? bytes : "", length));
}

const char *qjs_to_cstring(JSContext *ctx, QjsValue value, size_t *length)
{
	return JS_ToCStringLen(ctx, length, unwrap(value));
}

void qjs_free_cstring(JSContext *ctx, const char *string)
{
	JS_FreeCString(ctx, string);
}

QjsValue qjs_eval(JSContext *ctx, const char *code, size_t length,
		  const char *filename)
{
	return wrap(JS_Eval(ctx, code, length, filename, JS_EVAL_TYPE_GLOBAL));
}

QjsValue qjs_get_global(JSContext *ctx, const char *name)
{
	JSValue global = JS_GetGlobalObject(ctx);
	JSValue value = JS_GetPropertyStr(ctx, global, name);
	JS_FreeValue(ctx, global);
	return wrap(value);
}

QjsValue qjs_call(JSContext *ctx, QjsValue function, const QjsValue *arguments,
		  int count)
{
	JSValue *values = NULL;
	JSValue result;
	if (count > 0) {
		values = malloc((size_t)count * sizeof(JSValue));
		if (!values) {
			return wrap(JS_ThrowOutOfMemory(ctx));
		}
		for (int index = 0; index < count; index++) {
			values[index] = unwrap(arguments[index]);
		}
	}
	result = JS_Call(ctx, unwrap(function), JS_UNDEFINED, count, values);
	free(values);
	return wrap(result);
}

bool qjs_define_function(JSContext *ctx, const char *name,
			 JSCFunctionMagic *function, int length, int magic)
{
	JSValue global = JS_GetGlobalObject(ctx);
	JSValue value = JS_NewCFunctionMagic(ctx, function, name, length,
					     JS_CFUNC_generic_magic, magic);
	if (JS_IsException(value)) {
		JS_FreeValue(ctx, global);
		return false;
	}
	int status = JS_SetPropertyStr(ctx, global, name, value);
	JS_FreeValue(ctx, global);
	return status > 0;
}

static void discard_exception(JSContext *ctx)
{
	JSValue pending = JS_GetException(ctx);
	JS_FreeValue(ctx, pending);
}

bool qjs_to_double(JSContext *ctx, QjsValue value, double *out)
{
	JSValue js = unwrap(value);
	if (!JS_IsNumber(js)) {
		return false;
	}
	double number = 0;
	if (JS_ToFloat64(ctx, &number, js) < 0) {
		discard_exception(ctx);
		return false;
	}
	*out = number;
	return true;
}

static JSValue read_property(JSContext *ctx, JSValue object, const char *name)
{
	JSValue value = JS_GetPropertyStr(ctx, object, name);
	if (JS_IsException(value)) {
		discard_exception(ctx);
		return JS_UNDEFINED;
	}
	return value;
}

static const char *read_string(JSContext *ctx, JSValue value)
{
	if (!JS_IsString(value)) {
		return NULL;
	}
	size_t length = 0;
	const char *text = JS_ToCStringLen(ctx, &length, value);
	if (!text) {
		discard_exception(ctx);
	}
	return text;
}

#define QJS_NAME_BYTES	  128
#define QJS_MESSAGE_BYTES 4096
#define QJS_STACK_BYTES	  8192

char *qjs_take_exception(JSContext *ctx, int *fault_code)
{
	if (fault_code) {
		*fault_code = QJS_FAULT_EXCEPTION;
	}
	JSValue exception = JS_GetException(ctx);
	if (JS_IsNull(exception)) {
		if (fault_code) {
			*fault_code = QJS_FAULT_OOM;
		}
		return NULL;
	}
	if (JS_IsUninitialized(exception)) {
		return strdup("unknown error");
	}

	char *description = NULL;
	if (JS_IsObject(exception)) {
		JSValue name_value = read_property(ctx, exception, "name");
		JSValue message_value =
			read_property(ctx, exception, "message");
		JSValue stack_value = read_property(ctx, exception, "stack");
		const char *name = read_string(ctx, name_value);
		const char *message = read_string(ctx, message_value);
		const char *stack = read_string(ctx, stack_value);
		const char *label = name ? name : "Error";
		size_t name_length = strnlen(label, QJS_NAME_BYTES);
		size_t message_length =
			message ? strnlen(message, QJS_MESSAGE_BYTES) : 0;
		size_t stack_length = stack ? strnlen(stack, QJS_STACK_BYTES) :
					      0;
		size_t capacity =
			name_length + message_length + stack_length + 8;
		description = malloc(capacity);
		if (description) {
			snprintf(description, capacity, "%.*s: %.*s%s%.*s",
				 (int)name_length, label, (int)message_length,
				 message ? message : "", stack ? "\n" : "",
				 (int)stack_length, stack ? stack : "");
		}
		if (name) {
			JS_FreeCString(ctx, name);
		}
		if (message) {
			JS_FreeCString(ctx, message);
		}
		if (stack) {
			JS_FreeCString(ctx, stack);
		}
		JS_FreeValue(ctx, name_value);
		JS_FreeValue(ctx, message_value);
		JS_FreeValue(ctx, stack_value);
	} else {
		size_t length = 0;
		const char *text = JS_ToCStringLen(ctx, &length, exception);
		const char *fallback = "unknown error";
		if (text) {
			size_t take = length < QJS_MESSAGE_BYTES ?
					      length :
					      QJS_MESSAGE_BYTES;
			description = malloc(take + 1);
			if (description) {
				memcpy(description, text, take);
				description[take] = '\0';
			}
			JS_FreeCString(ctx, text);
		} else {
			discard_exception(ctx);
			description = strdup(fallback);
		}
	}
	JS_FreeValue(ctx, exception);
	return description;
}

void qjs_clear_exception(JSContext *ctx)
{
	discard_exception(ctx);
}
