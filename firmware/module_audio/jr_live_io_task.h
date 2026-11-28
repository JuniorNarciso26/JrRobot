#pragma once
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#if JRBOT_WITH_VOICE_UNIFIED
#include "freertos/idf_additions.h"
#include "esp_heap_caps.h"
#endif
/* Audio I/O tasks copy data through the I2S driver; stacks are not DMA buffers.
 * Keep the peer/TLS task internal. Match the Caps creation/deletion APIs. */
static inline BaseType_t jr_live_io_create(TaskFunction_t function, const char *name,
    unsigned bytes, UBaseType_t priority, TaskHandle_t *handle, BaseType_t core) {
#if JRBOT_WITH_VOICE_UNIFIED
    return xTaskCreatePinnedToCoreWithCaps(function,name,bytes,NULL,priority,handle,core,
                                         MALLOC_CAP_SPIRAM|MALLOC_CAP_8BIT);
#else
    return xTaskCreatePinnedToCore(function,name,bytes,NULL,priority,handle,core);
#endif
}
static inline void jr_live_io_delete(void) {
#if JRBOT_WITH_VOICE_UNIFIED
    vTaskDeleteWithCaps(NULL);
#else
    vTaskDelete(NULL);
#endif
}
