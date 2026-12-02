#include "bridge.h"
#include "stdk.h"

#include <dlfcn.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <CoreFoundation/CoreFoundation.h>
#include <os/lock.h>

#define STDK_PROVIDER_COUNT	 4U
#define STDK_BASE_LOW		 UINT64_C(0x6E6B82F08D910000)
#define STDK_BASE_HIGH		 UINT64_C(0xA7A351053D6D0000)
#define STDK_NODE_PARAMETER_LOW	 (STDK_BASE_LOW | UINT64_C(0x240))
#define STDK_NODE_PARAMETER_HIGH (STDK_BASE_HIGH | UINT64_C(0x2040))

typedef struct provider_api {
	void *handle;
	uint32_t (*call)(stdk_call_envelope *);
	uint32_t (*submit)(stdk_call_envelope *, struct stdk_completion *);
	uint32_t (*group)(struct stdk_submission *, uint64_t,
			  const struct stdk_executor *);
	uint32_t (*poll)(struct stdk_completion *);
	uint32_t (*cancel)(struct stdk_completion *);
	uint64_t (*session_storage)(const char *, const char *);
	uint32_t (*session_create)(const char *, const char *, void *,
				   uint64_t);
	uint32_t (*session_bounded)(const char *, const char *, void *,
				    uint64_t, uint64_t, uint64_t, uint64_t,
				    uint64_t);
	uint32_t (*session_step)(void *, const uint8_t *, uint64_t, uint8_t *,
				 uint64_t, int, uint64_t *, int *);
	uint32_t (*session_failure)(void *, uint32_t *, uint64_t *);
	const char *(*session_catalog)(void);
	uint32_t (*session_destroy)(void *);
	uint32_t (*foreign_version)(struct stdk_foreign_version_info *);
	uint32_t (*foreign_query)(const struct stdk_foreign_query_request *);
	uint32_t (*foreign_call)(struct stdk_foreign_call_request *);
} provider_api;

static provider_api provider_apis[STDK_PROVIDER_COUNT];
static os_unfair_lock provider_apis_lock = OS_UNFAIR_LOCK_INIT;
static char provider_directory[PATH_MAX];
static bool provider_directory_ready;
static os_unfair_lock provider_directory_lock = OS_UNFAIR_LOCK_INIT;
static _Thread_local uint32_t selected_provider;
static _Thread_local char bridge_error[256];

static void bridge_set_error(const char *message)
{
	if (message == NULL) {
		bridge_error[0] = 0;
		return;
	}
	snprintf(bridge_error, sizeof(bridge_error), "%s", message);
}

const char *stdk_bridge_last_error(void)
{
	return bridge_error[0] == 0 ? "" : bridge_error;
}

static const char *const provider_filenames[STDK_PROVIDER_COUNT] = {
	"StdKOnprem.dylib",
	"StdKOffprem.dylib",
	"StdKVendor.dylib",
	"StdKSystem.dylib",
};

_Static_assert(sizeof(provider_filenames) / sizeof(provider_filenames[0]) ==
		       STDK_PROVIDER_COUNT,
	       "each provider ordinal names one library");

static const char *provider_filename(uint32_t provider)
{
	return provider < STDK_PROVIDER_COUNT ? provider_filenames[provider] :
						NULL;
}

static bool provider_directory_has_libraries(const char *path)
{
	if (path == NULL || path[0] == 0) {
		return false;
	}
	char probe[PATH_MAX];
	snprintf(probe, sizeof(probe), "%s/%s", path, "StdKOnprem.dylib");
	return access(probe, R_OK) == 0;
}

static bool directory_from_bundles(char *output, size_t capacity)
{
	CFArrayRef bundles = CFBundleGetAllBundles();
	if (bundles == NULL) {
		return false;
	}
	CFIndex count = CFArrayGetCount(bundles);
	for (CFIndex index = 0; index < count; index++) {
		CFBundleRef bundle =
			(CFBundleRef)(void *)CFArrayGetValueAtIndex(bundles,
								    index);
		if (bundle == NULL) {
			continue;
		}
		CFURLRef frameworks = CFBundleCopyPrivateFrameworksURL(bundle);
		if (frameworks == NULL) {
			continue;
		}
		UInt8 bytes[PATH_MAX];
		bool ok = CFURLGetFileSystemRepresentation(
				  frameworks, true, bytes, sizeof(bytes)) !=
			  false;
		CFRelease(frameworks);
		if (!ok) {
			continue;
		}
		char candidate[PATH_MAX];
		snprintf(candidate, sizeof(candidate), "%s/Providers",
			 (const char *)bytes);
		if (provider_directory_has_libraries(candidate)) {
			snprintf(output, capacity, "%s", candidate);
			return true;
		}
	}
	return false;
}

static bool directory_from_image(char *output, size_t capacity)
{
	Dl_info info;
	if (dladdr((void *)&stdk_call, &info) == 0 || info.dli_fname == NULL) {
		return false;
	}
	char path[PATH_MAX];
	if (realpath(info.dli_fname, path) == NULL) {
		snprintf(path, sizeof(path), "%s", info.dli_fname);
	}
	char *slash = strrchr(path, 0x2f);
	if (slash != NULL) {
		*slash = 0;
	}
	for (unsigned depth = 0; depth < 6; depth++) {
		const char *suffixes[] = { "Frameworks/Providers",
					   "Contents/Frameworks/Providers",
					   "Providers" };
		for (size_t index = 0;
		     index < sizeof(suffixes) / sizeof(suffixes[0]); index++) {
			char candidate[PATH_MAX];
			snprintf(candidate, sizeof(candidate), "%s/%s", path,
				 suffixes[index]);
			if (provider_directory_has_libraries(candidate)) {
				snprintf(output, capacity, "%s", candidate);
				return true;
			}
		}
		slash = strrchr(path, 0x2f);
		if (slash == NULL) {
			break;
		}
		*slash = 0;
	}
	return false;
}

static bool directory_from_containing_app(char *output, size_t capacity)
{
	CFBundleRef main = CFBundleGetMainBundle();
	if (main == NULL) {
		return false;
	}
	CFURLRef bundle_url = CFBundleCopyBundleURL(main);
	if (bundle_url == NULL) {
		return false;
	}
	char path[PATH_MAX];
	bool ok = CFURLGetFileSystemRepresentation(bundle_url, true,
						   (UInt8 *)path,
						   sizeof(path)) != false;
	CFRelease(bundle_url);
	if (!ok) {
		return false;
	}
	for (size_t length = strlen(path); length > 4; length = strlen(path)) {
		if (strcmp(path + length - 4, ".app") == 0) {
			break;
		}
		char *slash = strrchr(path, 0x2f);
		if (slash == NULL) {
			return false;
		}
		*slash = 0;
	}
	if (strlen(path) < 4 || strcmp(path + strlen(path) - 4, ".app") != 0) {
		return false;
	}
	CFURLRef app_url = CFURLCreateFromFileSystemRepresentation(
		kCFAllocatorDefault, (const UInt8 *)path, (CFIndex)strlen(path),
		true);
	if (app_url == NULL) {
		return false;
	}
	CFBundleRef app = CFBundleCreate(kCFAllocatorDefault, app_url);
	CFRelease(app_url);
	if (app == NULL) {
		return false;
	}
	CFURLRef frameworks = CFBundleCopyPrivateFrameworksURL(app);
	CFRelease(app);
	if (frameworks == NULL) {
		return false;
	}
	UInt8 bytes[PATH_MAX];
	bool frameworks_ok =
		CFURLGetFileSystemRepresentation(frameworks, true, bytes,
						 sizeof(bytes)) != false;
	CFRelease(frameworks);
	if (!frameworks_ok) {
		return false;
	}
	char candidate[PATH_MAX];
	snprintf(candidate, sizeof(candidate), "%s/Providers",
		 (const char *)bytes);
	if (!provider_directory_has_libraries(candidate)) {
		return false;
	}
	snprintf(output, capacity, "%s", candidate);
	return true;
}

static const char *provider_directory_get(void)
{
	os_unfair_lock_lock(&provider_directory_lock);
	if (!provider_directory_ready) {
		if (!directory_from_bundles(provider_directory,
					    sizeof(provider_directory)) &&
		    !directory_from_containing_app(
			    provider_directory, sizeof(provider_directory))) {
			(void)directory_from_image(provider_directory,
						   sizeof(provider_directory));
		}
		provider_directory_ready = provider_directory[0] != 0;
	}
	os_unfair_lock_unlock(&provider_directory_lock);
	return provider_directory[0] == 0 ? NULL : provider_directory;
}

static bool provider_symbol(void *handle, const char *name, void **output)
{
	void *symbol = dlsym(handle, name);
	if (symbol == NULL) {
		return false;
	}
	*output = symbol;
	return true;
}

static provider_api *provider_api_get(uint32_t provider)
{
	if (provider >= STDK_PROVIDER_COUNT) {
		bridge_set_error("unknown provider");
		return NULL;
	}
	os_unfair_lock_lock(&provider_apis_lock);
	provider_api *loaded = &provider_apis[provider];
	if (loaded->handle != NULL) {
		os_unfair_lock_unlock(&provider_apis_lock);
		return loaded;
	}
	const char *directory = provider_directory_get();
	if (directory == NULL) {
		bridge_set_error("no provider directory");
		os_unfair_lock_unlock(&provider_apis_lock);
		return NULL;
	}
	char path[PATH_MAX];
	snprintf(path, sizeof(path), "%s/%s", directory,
		 provider_filename(provider));
	void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (handle == NULL) {
		bridge_set_error(dlerror());
		os_unfair_lock_unlock(&provider_apis_lock);
		return NULL;
	}
	provider_api api;
	memset(&api, 0, sizeof(api));
	api.handle = handle;
	int ok = provider_symbol(handle, "stdk_call",
				 (void **)(void *)&api.call) &&
		 provider_symbol(handle, "stdk_submit",
				 (void **)(void *)&api.submit) &&
		 provider_symbol(handle, "stdk_group",
				 (void **)(void *)&api.group) &&
		 provider_symbol(handle, "stdk_poll",
				 (void **)(void *)&api.poll) &&
		 provider_symbol(handle, "stdk_cancel",
				 (void **)(void *)&api.cancel) &&
		 provider_symbol(handle, "stdk_session_storage",
				 (void **)(void *)&api.session_storage) &&
		 provider_symbol(handle, "stdk_session_create",
				 (void **)(void *)&api.session_create) &&
		 provider_symbol(handle, "stdk_session_bounded",
				 (void **)(void *)&api.session_bounded) &&
		 provider_symbol(handle, "stdk_session_step",
				 (void **)(void *)&api.session_step) &&
		 provider_symbol(handle, "stdk_session_failure",
				 (void **)(void *)&api.session_failure) &&
		 provider_symbol(handle, "stdk_session_catalog",
				 (void **)(void *)&api.session_catalog) &&
		 provider_symbol(handle, "stdk_session_destroy",
				 (void **)(void *)&api.session_destroy) &&
		 provider_symbol(handle, "stdk_foreign_version",
				 (void **)(void *)&api.foreign_version) &&
		 provider_symbol(handle, "stdk_foreign_query",
				 (void **)(void *)&api.foreign_query) &&
		 provider_symbol(handle, "stdk_foreign_call",
				 (void **)(void *)&api.foreign_call);
	if (ok == 0) {
		bridge_set_error(
			"the provider library is missing a StdK entry point");
		dlclose(handle);
		os_unfair_lock_unlock(&provider_apis_lock);
		return NULL;
	}
	*loaded = api;
	os_unfair_lock_unlock(&provider_apis_lock);
	return loaded;
}

static uint32_t envelope_provider(const stdk_call_envelope *call)
{
	if (call == NULL || call->request == NULL) {
		return 0;
	}
	for (const stdk_node *node = call->request; node != NULL;
	     node = node->next) {
		if (node->id.low != STDK_NODE_PARAMETER_LOW ||
		    node->id.high != STDK_NODE_PARAMETER_HIGH) {
			continue;
		}
		const uint16_t family = (uint16_t)(node->value_high >> 48);
		const uint32_t ordinal = (uint32_t)((node->value_high >> 16) &
						    UINT64_C(0xffffffff));
		if (family == 0 && ordinal == 6) {
			return (uint32_t)node->value_low;
		}
	}
	return 0;
}

uint32_t stdk_call(stdk_call_envelope *call)
{
	if (call == NULL) {
		return STDK_STATUS_INVALID_CALL;
	}
	provider_api *api = provider_api_get(envelope_provider(call));
	return api == NULL ? STDK_STATUS_UNSUPPORTED : api->call(call);
}

uint32_t stdk_submit(stdk_call_envelope *call,
		     struct stdk_completion *completion)
{
	if (call == NULL || completion == NULL) {
		return STDK_STATUS_INVALID_CALL;
	}
	provider_api *api = provider_api_get(envelope_provider(call));
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->submit(call, completion);
}

uint32_t stdk_group(struct stdk_submission *submissions, uint64_t count,
		    const struct stdk_executor *executor)
{
	if (submissions == NULL || count == 0 ||
	    count > SIZE_MAX / sizeof(struct stdk_submission)) {
		return STDK_STATUS_INVALID_CALL;
	}
	for (uint64_t index = 0; index < count; index++) {
		if (submissions[index].call == NULL ||
		    submissions[index].completion == NULL) {
			return STDK_STATUS_INVALID_CALL;
		}
		if (submissions[index].completion->state !=
		    STDK_COMPLETION_IN_PROGRESS) {
			return STDK_STATUS_INVALID_CALL;
		}
	}
	const uint32_t provider = envelope_provider(submissions[0].call);
	if (provider >= STDK_PROVIDER_COUNT) {
		return STDK_STATUS_UNSUPPORTED;
	}
	for (uint64_t index = 0; index < count; index++) {
		if (envelope_provider(submissions[index].call) != provider) {
			return STDK_STATUS_UNSUPPORTED;
		}
	}
	provider_api *api = provider_api_get(provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->group(submissions, count, executor);
}

uint32_t stdk_poll(struct stdk_completion *completion)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED : api->poll(completion);
}

uint32_t stdk_cancel(struct stdk_completion *completion)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED : api->cancel(completion);
}

uint64_t stdk_session_storage(const char *component, const char *verb)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? 0 : api->session_storage(component, verb);
}

uint32_t stdk_session_create(const char *component, const char *verb,
			     void *storage, uint64_t storage_length)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->session_create(component, verb, storage,
						 storage_length);
}

uint32_t stdk_session_bounded(const char *component, const char *verb,
			      void *storage, uint64_t storage_length,
			      uint64_t max_encoded, uint64_t max_decoded,
			      uint64_t max_work, uint64_t max_entries)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ?
		       STDK_STATUS_UNSUPPORTED :
		       api->session_bounded(component, verb, storage,
					    storage_length, max_encoded,
					    max_decoded, max_work, max_entries);
}

uint32_t stdk_session_step(void *session, const uint8_t *input,
			   uint64_t input_length, uint8_t *output,
			   uint64_t output_length, int end_of_input,
			   uint64_t counts[2], int *state)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->session_step(session, input, input_length,
					       output, output_length,
					       end_of_input, counts, state);
}

uint32_t stdk_session_failure(void *session, uint32_t *status, uint64_t *detail)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->session_failure(session, status, detail);
}

const char *stdk_session_catalog(void)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? "v1:" : api->session_catalog();
}

uint32_t stdk_session_destroy(void *session)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->session_destroy(session);
}

uint32_t stdk_foreign_version(struct stdk_foreign_version_info *version)
{
	provider_api *api = provider_api_get(selected_provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->foreign_version(version);
}

uint32_t stdk_foreign_query(const struct stdk_foreign_query_request *query)
{
	if (query == NULL) {
		return STDK_STATUS_INVALID_CALL;
	}
	provider_api *api = provider_api_get(query->provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED :
			     api->foreign_query(query);
}

uint32_t stdk_foreign_call(struct stdk_foreign_call_request *call)
{
	if (call == NULL) {
		return STDK_STATUS_INVALID_CALL;
	}
	provider_api *api = provider_api_get(call->provider);
	return api == NULL ? STDK_STATUS_UNSUPPORTED : api->foreign_call(call);
}

uint32_t stdk_bridge_set_provider(uint32_t provider)
{
	if (provider >= STDK_PROVIDER_COUNT) {
		bridge_set_error("unknown provider");
		return STDK_STATUS_INVALID_CALL;
	}
	selected_provider = provider;
	return provider_api_get(provider) == NULL ? STDK_STATUS_UNSUPPORTED :
						    STDK_STATUS_OK;
}

uint32_t stdk_bridge_provider(void)
{
	return selected_provider;
}

uint32_t stdk_bridge_available(uint32_t provider)
{
	return provider_api_get(provider) == NULL ? 0 : 1;
}
