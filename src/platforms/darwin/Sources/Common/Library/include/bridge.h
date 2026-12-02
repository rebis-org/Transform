#ifndef STDK_BRIDGE_H
#define STDK_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t stdk_bridge_set_provider(uint32_t provider);
uint32_t stdk_bridge_provider(void);
uint32_t stdk_bridge_available(uint32_t provider);
const char *stdk_bridge_last_error(void);

#ifdef __cplusplus
}
#endif

#endif
