/* Experimental fixed-window STT. Caller owns the mic and releases it before inference. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "jr_usb_terminal.h"
#include "jr_stt.h"
#include "jr_stt_aliases.h"
#include "jr_face.h"
#include "sram_pool.h"
#include "stt_engine.h"
#if JRBOT_WITH_VOICE_UNIFIED
#include "mmrt_s3.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#endif
#define RATE 16000
#define SAMPLES (5 * RATE)
static int16_t *pcm;
static bool captured;
static volatile unsigned window_ms=5000;
static unsigned captured_samples;
unsigned jr_stt_window_ms(void) { return window_ms; }
esp_err_t jr_stt_set_window_ms(unsigned milliseconds) {
    if(milliseconds<1000 || milliseconds>5000 || milliseconds%500) return ESP_ERR_INVALID_ARG;
    window_ms=milliseconds;
    return ESP_OK;
}
static void emit(const char *line) {
    ESP_LOGI("jrbot_stt", "%s", line);
    jr_usb_terminal_emit(line);
}
esp_err_t jr_stt_reserve(void) {
    return sram_pool_reserve() ? ESP_ERR_NO_MEM : ESP_OK;
}
esp_err_t jr_stt_open(void) {
    if (pcm) return ESP_OK;
#if !JRBOT_WITH_VOICE_UNIFIED
    int rc=stt_engine_open();
    if (rc) { stt_engine_close(); emit("JR_STT_ERROR stage=model"); return ESP_FAIL; }
#endif
    pcm=heap_caps_malloc(SAMPLES*sizeof(*pcm), MALLOC_CAP_SPIRAM|MALLOC_CAP_8BIT);
    if (!pcm) { stt_engine_close(); return ESP_ERR_NO_MEM; }
    char ready[128];
    snprintf(ready,sizeof(ready),"JR_STT_READY engine=babytalk language=en window_ms=%u actions=happy_sad_aliases",jr_stt_window_ms());
    emit(ready);
    return ESP_OK;
}
void jr_stt_close(void) {
    free(pcm); pcm=NULL; captured=false;
    stt_engine_close();
}
esp_err_t jr_stt_capture(i2s_chan_handle_t rx, const volatile bool *cancel) {
    captured=false;
    const unsigned duration=window_ms;
    const unsigned target=RATE*duration/1000;
    if (!pcm || !rx) return ESP_ERR_INVALID_STATE;
    int32_t raw[256];
    /* Flush microphone startup transient before the capture prompt. */
    for(int i=0;i<8;++i) {
        size_t bytes=0;
        if (*cancel) return ESP_ERR_INVALID_STATE;
        esp_err_t err=i2s_channel_read(rx,raw,sizeof(raw),&bytes,350);
        if(err!=ESP_OK || bytes!=sizeof(raw)) return ESP_FAIL;
    }
    char prompt[112];
    snprintf(prompt,sizeof(prompt),"JR_STT_LISTENING: FALE AGORA em ingles | window_ms=%u",duration);
    emit(prompt);
    int peak=0; size_t count=0;
    const int64_t start=esp_timer_get_time();
    while(count<target) {
        if (*cancel) { emit("JR_STT_CANCELLED"); return ESP_ERR_INVALID_STATE; }
        size_t bytes=0;
        esp_err_t err=i2s_channel_read(rx,raw,sizeof(raw),&bytes,350);
        if(err!=ESP_OK || !bytes || bytes>sizeof(raw) || bytes%sizeof(*raw) ||
           esp_timer_get_time()-start>(int64_t)(duration+3000)*1000) {
            emit("JR_STT_ERROR stage=capture"); return ESP_FAIL;
        }
        for(size_t j=0;j<bytes/sizeof(*raw) && count<target;++j) {
            int value=raw[j]>>16; /* Same 1x PCM conversion validated in isolated test. */
            pcm[count++]=(int16_t)value;
            int magnitude=value<0 ? -value : value;
            if(magnitude>peak) peak=magnitude;
        }
    }
    captured_samples=(unsigned)count;
    captured=true;
    char line[128];
    snprintf(line,sizeof(line),"JR_STT_CAPTURED samples=%u peak=%d gain=1",(unsigned)count,peak);
    emit(line);
    return ESP_OK;
}
void jr_stt_transcribe(const volatile bool *cancel) {
    if(!captured || *cancel) return;
    captured=false;
    emit("JR_STT_PROCESSING");
    const int64_t start=esp_timer_get_time();
    stt_result_t result;
#if JRBOT_WITH_VOICE_UNIFIED
    size_t internal=heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
    size_t largest=heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL);
    if (internal<32768 || largest<8192) {
        char budget[128];
        snprintf(budget,sizeof(budget),"JR_STT_ERROR stage=memory internal=%u largest=%u need_internal=32768",
                 (unsigned)internal,(unsigned)largest);
        emit(budget);
        return;
    }
    UBaseType_t priority=uxTaskPriorityGet(NULL);
    vTaskPrioritySet(NULL,1);
    int rc=stt_engine_open();
    if (!rc) rc=stt_engine_run(pcm,(int)captured_samples,&result);
    stt_engine_close(); /* returns the SIMD arena before wake/TTS can reload */
    if (rc) mmrt_s3_deinit(); /* also unwind a partially failed engine_open */
    vTaskPrioritySet(NULL,priority);
#else
    int rc=stt_engine_run(pcm,(int)captured_samples,&result);
#endif
    if(*cancel) { emit("JR_STT_CANCELLED"); return; }
    if(rc) { emit("JR_STT_ERROR stage=inference"); return; }
    char line[480];
    const char *text=result.text[0]?result.text:"(vazio)";
    for(size_t offset=0;offset<strlen(text);offset+=440) {
        snprintf(line,sizeof(line),"%s: %.440s",offset?"JR_STT_TEXT_CONT":"JR_STT_TEXT",text+offset);
        emit(line);
    }
    snprintf(line,sizeof(line),"JR_STT_TIME total_ms=%.1f frames=%d fe_ms=%.1f model_ms=%.1f dec_ms=%.1f",(esp_timer_get_time()-start)/1000.0,result.frames,(double)result.fe_ms,(double)result.model_ms,(double)result.dec_ms);
    emit(line);
    const jr_stt_face_match_t *match=jr_stt_match_face(result.text);
    if (!match) {
        emit("JR_STT_COMMAND result=unmatched action=none");
        return;
    }
    if (*cancel) { emit("JR_STT_CANCELLED"); return; }
    bool applied=jr_face_set_expression(match->expression);
    if (applied) jr_face_increment_command_count();
    snprintf(line,sizeof(line),"JR_STT_COMMAND action=face expression=%s alias=\"%s\" result=%s",
             match->expression,match->alias,applied?"ok":"error");
    emit(line);
}
