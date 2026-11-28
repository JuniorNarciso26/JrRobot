/* JrBot - on-demand offline pt-BR speech. The optional vTTS runtime is Apache-2.0.
 * Keep model weights and buffers in PSRAM; never retain them while idle.
 * The microphone, Live and autonomous recognition keep their existing I2S owner.
 * This file is inert when JRBOT_WITH_VTTS=0 (normal 5.5 firmware build). */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "nvs.h"
#include "jr_board.h"
#include "jr_brain.h"
#if JRBOT_WITH_VOICE_UNIFIED
#include "jr_voice.h"
#endif
#include "jr_resource_manager.h"
#include "jr_tts.h"

#ifndef JRBOT_WITH_VTTS
#define JRBOT_WITH_VTTS 0
#endif

#if JRBOT_WITH_VTTS
#include "driver/gpio.h"
#include "driver/i2s_std.h"
#include "vtts.h"
#include "vtts_lex.h"
#include "vtts_text.h"

extern const uint8_t model_s_start[] asm("_binary_model_s_vtts_start");
extern const uint8_t model_s_end[] asm("_binary_model_s_vtts_end");
extern const uint8_t model_m_start[] asm("_binary_model_m_vtts_start");
extern const uint8_t model_m_end[] asm("_binary_model_m_vtts_end");
extern const uint8_t lex_en_start[] asm("_binary_lex_en_bin_start");
extern const uint8_t lex_en_end[] asm("_binary_lex_en_bin_end");

int64_t vtts_now_us(void) { return esp_timer_get_time(); }
#endif

#define JR_TTS_MAX_AUDIO_SECONDS 12
#define JR_TTS_MANUAL_MAX_AUDIO_SECONDS 60
#define JR_TTS_PSRAM_RESERVE (256U * 1024U)
#define JR_TTS_FRAME_CAP 128
#define JR_TTS_FIRST_FRAMES 12
#ifndef JR_TTS_STREAM_HOLD_MS
#define JR_TTS_STREAM_HOLD_MS 2000U
#endif
#ifndef JR_TTS_STREAM_PREBUFFER_MS
#define JR_TTS_STREAM_PREBUFFER_MS 8000U
#endif
#define JR_WAKE_REPLY_TEXT "Olá! Eu sou o JrBot."
#define JR_WAKE_CACHE_MAX_SAMPLES (22050U * 3U)
#define JR_TTS_COOPERATIVE_YIELD_US 150000LL

static const char *TAG = "jrbot_tts";
static portMUX_TYPE state_lock = portMUX_INITIALIZER_UNLOCKED;
static jr_tts_status_t state = {
    .available = JRBOT_WITH_VTTS != 0,
    .busy = false,
    .settings = {
        .enabled = false, .model = 's', .volume = 75,
        .gain_db = 6, .debuzz_db = 0, .speed = 1.0f, .expression = 1.0f,
    },
    .last_error = ESP_OK,
};

static bool initialized = false;
#if JRBOT_WITH_VTTS
static SemaphoreHandle_t synth_mutex;
#endif

void jr_tts_init(void)
{
    if (initialized) return;
    initialized = true;
    nvs_handle_t nvs;
    if (nvs_open("jrtts", NVS_READONLY, &nvs) == ESP_OK) {
        jr_tts_settings_t c;
        portENTER_CRITICAL(&state_lock);
        c = state.settings;
        portEXIT_CRITICAL(&state_lock);
        uint8_t model = 0;
        int32_t num = 0;
        if (nvs_get_u8(nvs, "model", &model) == ESP_OK && (model == 's' || model == 'm')) c.model = (char)model;
        if (nvs_get_i32(nvs, "volume", &num) == ESP_OK && num >= 0 && num <= 100) c.volume = num;
        if (nvs_get_i32(nvs, "gain", &num) == ESP_OK && num >= 0 && num <= 24) c.gain_db = num;
        if (nvs_get_i32(nvs, "debuzz", &num) == ESP_OK && num >= 0 && num <= 12) c.debuzz_db = num;
        if (nvs_get_i32(nvs, "speed", &num) == ESP_OK && num >= 700 && num <= 1600) c.speed = num / 1000.0f;
        if (nvs_get_i32(nvs, "expr", &num) == ESP_OK && num >= 500 && num <= 2500) c.expression = num / 1000.0f;
        nvs_close(nvs);
        portENTER_CRITICAL(&state_lock);
        state.settings = c; /* Always boot with speech OFF. */
        portEXIT_CRITICAL(&state_lock);
    }
#if JRBOT_WITH_VTTS
    if (!synth_mutex) synth_mutex = xSemaphoreCreateMutex();
#endif
    ESP_LOGI(TAG, "voice=%s enabled=0 model=%c gain_db=%d",
             state.available ? "vtts_ptbr" : "not_compiled",
             state.settings.model, state.settings.gain_db);
}

void jr_tts_get_status(jr_tts_status_t *out)
{
    if (!out) return;
    portENTER_CRITICAL(&state_lock);
    *out = state;
    portEXIT_CRITICAL(&state_lock);
}

static bool valid_settings(const jr_tts_settings_t *c)
{
    return c && (c->model == 's' || c->model == 'm') &&
           c->volume >= 0 && c->volume <= 100 &&
           c->gain_db >= 0 && c->gain_db <= 24 &&
           c->debuzz_db >= 0 && c->debuzz_db <= 12 &&
           isfinite(c->speed) && c->speed >= 0.7f && c->speed <= 1.6f &&
           isfinite(c->expression) && c->expression >= 0.5f && c->expression <= 2.5f;
}

esp_err_t jr_tts_configure(const jr_tts_settings_t *settings)
{
    if (!valid_settings(settings)) return ESP_ERR_INVALID_ARG;
    if (settings->enabled && !state.available) return ESP_ERR_NOT_SUPPORTED;
    portENTER_CRITICAL(&state_lock);
    if (state.busy) {
        portEXIT_CRITICAL(&state_lock);
        return ESP_ERR_INVALID_STATE;
    }
    state.settings = *settings;
    portEXIT_CRITICAL(&state_lock);

    /* Persist tuning, never automatic speech activation. A failed NVS save
     * does not undo the runtime settings; the user can retry. */
    nvs_handle_t nvs;
    esp_err_t err = nvs_open("jrtts", NVS_READWRITE, &nvs);
    if (err != ESP_OK) return err;
    (void)nvs_set_u8(nvs, "model", (uint8_t)settings->model);
    (void)nvs_set_i32(nvs, "volume", settings->volume);
    (void)nvs_set_i32(nvs, "gain", settings->gain_db);
    (void)nvs_set_i32(nvs, "debuzz", settings->debuzz_db);
    (void)nvs_set_i32(nvs, "speed", (int32_t)(settings->speed * 1000.0f + 0.5f));
    (void)nvs_set_i32(nvs, "expr", (int32_t)(settings->expression * 1000.0f + 0.5f));
    err = nvs_commit(nvs);
    nvs_close(nvs);
    return err;
}

#if JRBOT_WITH_VTTS
typedef struct {
    jr_tts_settings_t opts;
    char text[JR_TTS_MAX_TEXT_BYTES + 1];
    bool voice_suspended;
    bool wake_reply;              /* Authorized only after WakeNet detected a user wakeword. */
    int64_t requested_us;
    TaskHandle_t wake_waiter;     /* WakeNet task: wait while microphone pins are released. */
} jr_tts_job_t;

/* Single producer publishes only fully written PCM; player never reads ahead.
 * Storage remains bounded to the existing 60-second utterance allocation. */
typedef struct {
    const jr_tts_job_t *job;
    const int16_t *pcm;
    size_t published;
    int rate;
    bool producer_done;
    esp_err_t producer_error, playback_error;
    SemaphoreHandle_t data, done;
} jr_tts_stream_t;

static void stream_snapshot(jr_tts_stream_t *stream, size_t *count, bool *done, esp_err_t *err)
{
    portENTER_CRITICAL(&state_lock);
    *count = stream->published;
    *done = stream->producer_done;
    *err = stream->producer_error;
    portEXIT_CRITICAL(&state_lock);
}

typedef struct {
    vtts_model *model;
    void *arena;
    size_t arena_bytes;
    int16_t *pcm;
    size_t count;
    size_t cap;
    uint32_t segments;
    float speed;
    esp_err_t error;
    int64_t last_yield_us;
    jr_tts_stream_t *stream;
} jr_tts_synth_t;

/* This tiny reply is prepared only when Autonomous is enabled and kept in
 * PSRAM for subsequent wakewords. Never free a published cache pointer: the
 * WakeNet voice task may be playing it while the background worker exits. */
typedef struct {
    const int16_t *pcm;
    size_t count;
    int sample_rate;
    bool started;
    bool finished;
} jr_tts_wake_cache_t;
static jr_tts_wake_cache_t wake_cache = {0};

static bool cached_reply(const int16_t **pcm, size_t *count, int *sample_rate)
{
    bool ready;
    portENTER_CRITICAL(&state_lock);
    ready = wake_cache.pcm != NULL && wake_cache.count != 0;
    if (ready) {
        *pcm = wake_cache.pcm;
        *count = wake_cache.count;
        *sample_rate = wake_cache.sample_rate;
    }
    portEXIT_CRITICAL(&state_lock);
    return ready;
}

static void cache_reply_pcm(const int16_t *pcm, size_t count, int sample_rate)
{
    if (!pcm || !count || count > JR_WAKE_CACHE_MAX_SAMPLES || sample_rate != 22050) return;
    const size_t bytes = count * sizeof(int16_t);
    int16_t *copy = heap_caps_malloc(bytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!copy) {
        ESP_LOGW(TAG, "JR_TTS_WAKE_CACHE alloc_failed bytes=%u", (unsigned)bytes);
        return;
    }
    memcpy(copy, pcm, bytes);
    portENTER_CRITICAL(&state_lock);
    bool already_cached = wake_cache.pcm != NULL;
    if (!already_cached) {
        wake_cache.pcm = copy;
        wake_cache.count = count;
        wake_cache.sample_rate = sample_rate;
    }
    portEXIT_CRITICAL(&state_lock);
    if (already_cached) {
        heap_caps_free(copy);
        return;
    }
    ESP_LOGI(TAG, "JR_TTS_WAKE_CACHE_READY bytes=%u audio_ms=%u",
             (unsigned)bytes, (unsigned)(count * 1000 / (size_t)sample_rate));
}

static bool wait_for_cached_reply(void)
{
    /* If a first wake happens while prewarming, reuse the same render rather
     * than launching a second expensive synthesis. */
    for (int i = 0; i < 140; ++i) {
        const int16_t *pcm = NULL;
        size_t count = 0;
        int rate = 0;
        if (cached_reply(&pcm, &count, &rate)) return true;
        portENTER_CRITICAL(&state_lock);
        bool pending = wake_cache.started && !wake_cache.finished;
        portEXIT_CRITICAL(&state_lock);
        if (!pending) return false;
        vTaskDelay(pdMS_TO_TICKS(60));
    }
    return false;
}

/* Native vTTS PCM callback: write, then publish an immutable prefix. */
static int on_pcm(const float *pcm, long n, void *opaque)
{
    jr_tts_synth_t *c = (jr_tts_synth_t *)opaque;
    if (c->stream) {
        portENTER_CRITICAL(&state_lock);
        esp_err_t played = c->stream->playback_error;
        portEXIT_CRITICAL(&state_lock);
        if (played != ESP_OK) { c->error = played; return 1; }
    }
    if (n < 0 || (size_t)n > c->cap - c->count) {
        c->error = ESP_ERR_INVALID_SIZE;
        return 1;
    }
    for (long i = 0; i < n; ++i) {
        float v = pcm[i];
        if (v > 1.0f) v = 1.0f;
        if (v < -1.0f) v = -1.0f;
        c->pcm[c->count++] = (int16_t)lrintf(v * 32767.0f);
    }
    if (c->stream) {
        portENTER_CRITICAL(&state_lock);
        c->stream->published = c->count;
        portEXIT_CRITICAL(&state_lock);
        xSemaphoreGive(c->stream->data);
    }
    /* The model is CPU-heavy (~5.8 seconds observed on HW04). Periodically
     * block this worker for one RTOS tick so IDLE0 can feed its watchdog. */
    int64_t now = esp_timer_get_time();
    if (!c->last_yield_us || now - c->last_yield_us >= JR_TTS_COOPERATIVE_YIELD_US) {
        c->last_yield_us = now;
        vTaskDelay(1);
    }
    return 0;
}

static int on_ids(const int32_t *ids, int n, void *opaque)
{
    jr_tts_synth_t *c = (jr_tts_synth_t *)opaque;
    if (c->segments++) {
        size_t gap = ((size_t)c->model->sample_rate * 100) / 1000;
        if (c->count + gap > c->cap) { c->error = ESP_ERR_INVALID_SIZE; return 1; }
        memset(c->pcm + c->count, 0, gap * sizeof(int16_t));
        c->count += gap;
    }
    const int first = c->segments == 1 ? JR_TTS_FIRST_FRAMES : JR_TTS_FRAME_CAP;
    long produced = vtts_synthesize_stream_ex(c->model, ids, n, c->speed,
                                               first, JR_TTS_FRAME_CAP,
                                               on_pcm, c, c->arena, c->arena_bytes);
    if (produced < 0) { if (c->error == ESP_OK) c->error = ESP_FAIL; return 1; }
    return c->error == ESP_OK ? 0 : 1;
}

/* Pronunciation-only alias: never change displayed/stored input or upstream.
 * Accented spelling keeps these sounds on the Portuguese frontend. Final
 * pronunciation still needs listening on HW04. Match whole names only. */
#define JR_TTS_BRAND_SPOKEN "djêi ár bót"
static bool brand_word_byte(unsigned char ch)
{
    return ch >= 128 || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
           (ch >= '0' && ch <= '9') || ch == '_';
}

static bool brand_at(const char *text, size_t at)
{
    static const char name[] = "jrbot";
    if (at && brand_word_byte((unsigned char)text[at - 1])) return false;
    for (size_t j = 0; j < sizeof(name) - 1; ++j) {
        unsigned char ch = (unsigned char)text[at + j];
        if (ch >= 'A' && ch <= 'Z') ch += 'a' - 'A';
        if (ch != (unsigned char)name[j]) return false;
    }
    return !brand_word_byte((unsigned char)text[at + sizeof(name) - 1]);
}

static bool brand_pronunciation(const char *input, char *output, size_t capacity)
{
    size_t used = 0;
    if (!capacity) return false;
    for (size_t i = 0; input[i];) {
        const bool brand = brand_at(input, i);
        const char *piece = brand ? JR_TTS_BRAND_SPOKEN : input + i;
        size_t bytes = brand ? strlen(JR_TTS_BRAND_SPOKEN) : 1;
        if (bytes >= capacity - used) return false;
        memcpy(output + used, piece, bytes);
        used += bytes;
        i += brand ? 5 : 1;
    }
    output[used] = '\0';
    return true;
}

static int pronounced_text_to_ids(const char *text, vtts_text_ws *ws,
                                  const vtts_text_opts *opts, jr_tts_synth_t *c)
{
    bool found = false;
    for (size_t i = 0; text[i] && !found; ++i) found = brand_at(text, i);
    if (!found) return vtts_text_to_ids_ex(text, ws, opts, on_ids, c);
    char *spoken = heap_caps_malloc(JR_TTS_MAX_TEXT_BYTES + 1, MALLOC_CAP_SPIRAM);
    if (!spoken) { c->error = ESP_ERR_NO_MEM; return -1; }
    int result = -1;
    if (!brand_pronunciation(text, spoken, JR_TTS_MAX_TEXT_BYTES + 1)) {
        c->error = ESP_ERR_INVALID_SIZE;
    } else {
        result = vtts_text_to_ids_ex(spoken, ws, opts, on_ids, c);
    }
    heap_caps_free(spoken);
    return result;
}

/* Relative to 0 dB: linear below -3 dBFS, soft saturation above. */
static float shape(float v)
{
    float a = fabsf(v);
    if (a <= 0.7f) return v;
    float over = (a - 0.7f) / 0.3f;
    float y = 0.7f + 0.3f * over / (1.0f + over);
    return v < 0.0f ? -y : y;
}

static esp_err_t play_pcm_blocks(const jr_tts_settings_t *opts, const int16_t *pcm, size_t count, int sample_rate,
                          int64_t requested_us, jr_tts_stream_t *stream)
{
    i2s_chan_handle_t tx = NULL;
    i2s_chan_config_t cfg = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_AUTO, I2S_ROLE_MASTER);
    cfg.auto_clear = true;
    cfg.dma_desc_num = 4;
    cfg.dma_frame_num = 256;
    esp_err_t err = i2s_new_channel(&cfg, &tx, NULL);
    if (err != ESP_OK) return err;

    i2s_std_config_t std = {
        .clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(sample_rate),
        .slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO),
        .gpio_cfg = {
            .mclk = I2S_GPIO_UNUSED,
            .bclk = JR_AUDIO_BCLK_GPIO,
            .ws = JR_AUDIO_LRC_GPIO,
            .dout = JR_AUDIO_DIN_GPIO,
            .din = I2S_GPIO_UNUSED,
        },
    };
    err = i2s_channel_init_std_mode(tx, &std);
    if (err == ESP_OK) err = i2s_channel_enable(tx);
    if (err != ESP_OK) {
        (void)i2s_del_channel(tx);
        return err;
    }

    const float amplitude = (float)opts->volume / 100.0f;
    const float gain = powf(10.0f, (float)opts->gain_db / 20.0f);
    const float hf = powf(10.0f, -(float)opts->debuzz_db / 20.0f);
    const float alpha = 1.0f - expf(-2.0f * 3.14159265f * 6000.0f / (float)sample_rate);
    float low = 0.0f;
    int16_t stereo[512];
    bool starved = false;
    for (size_t pos = 0; err == ESP_OK;) {
        if (stream) {
            bool done;
            stream_snapshot(stream, &count, &done, &err);
            if (err != ESP_OK) break;
            if (pos == count) {
                if (done) break;
                if (!starved) {
                    portENTER_CRITICAL(&state_lock);
                    state.last_underruns++;
                    portEXIT_CRITICAL(&state_lock);
                    ESP_LOGW(TAG, "JR_TTS_STREAM_STARVED submitted_ms=%lu",
                             (unsigned long)(pos * 1000U / (size_t)sample_rate));
                    starved = true;
                }
                xSemaphoreTake(stream->data, portMAX_DELAY);
                continue;
            }
            starved = false;
        } else if (pos == count) break;
            size_t frames = count - pos;
            if (frames > 256) frames = 256;
            for (size_t i = 0; i < frames; ++i) {
                float v = pcm[pos + i] / 32767.0f;
                if (opts->debuzz_db > 0) {
                    low += alpha * (v - low);
                    v = low + (v - low) * hf;
                }
                v = shape(v * gain) * amplitude;
                int32_t sample = (int32_t)lrintf(v * 32767.0f);
                if (sample > 32767) sample = 32767;
                if (sample < -32768) sample = -32768;
                stereo[2 * i] = stereo[2 * i + 1] = (int16_t)sample;
            }
            size_t sent = 0;
            size_t bytes = frames * 2 * sizeof(int16_t);
            err = i2s_channel_write(tx, stereo, bytes, &sent, pdMS_TO_TICKS(1500));
            if (err == ESP_OK && sent != bytes) err = ESP_ERR_INVALID_SIZE;
            if (err == ESP_OK && pos == 0) {
                uint32_t elapsed = (uint32_t)((esp_timer_get_time() - requested_us) / 1000);
                portENTER_CRITICAL(&state_lock);
                state.last_first_audio_ms = elapsed;
                portEXIT_CRITICAL(&state_lock);
                ESP_LOGI(TAG, "JR_TTS_FIRST_AUDIO latency_ms=%lu progressive=%d", (unsigned long)elapsed, stream ? 1 : 0);
            }
            pos += frames;
    }
    if (err == ESP_OK) {
        memset(stereo, 0, sizeof(stereo));
        size_t discarded = 0;
        /* Push more zero frames than the complete DMA ring before disabling,
         * so the last spoken samples have time to leave the device. */
        for (int i = 0; i < 5 && err == ESP_OK; ++i) {
            err = i2s_channel_write(tx, stereo, sizeof(stereo), &discarded, pdMS_TO_TICKS(300));
            if (err == ESP_OK && discarded != sizeof(stereo)) err = ESP_ERR_INVALID_SIZE;
        }
    }
    (void)i2s_channel_disable(tx);
    (void)i2s_del_channel(tx);
    (void)gpio_reset_pin((gpio_num_t)JR_AUDIO_BCLK_GPIO);
    (void)gpio_reset_pin((gpio_num_t)JR_AUDIO_LRC_GPIO);
    (void)gpio_set_direction((gpio_num_t)JR_AUDIO_DIN_GPIO, GPIO_MODE_OUTPUT);
    (void)gpio_set_level((gpio_num_t)JR_AUDIO_DIN_GPIO, 0);
    return err;
}

static esp_err_t play_pcm(const jr_tts_settings_t *opts, const int16_t *pcm, size_t count,
                          int rate, int64_t requested_us)
{
    return play_pcm_blocks(opts, pcm, count, rate, requested_us, NULL);
}

static void stream_player(void *opaque)
{
    jr_tts_stream_t *stream = opaque;
    size_t count;
    bool done;
    esp_err_t err;
    const size_t target = (size_t)stream->rate * JR_TTS_STREAM_PREBUFFER_MS / 1000U;
    for (;;) {
        stream_snapshot(stream, &count, &done, &err);
        if (err != ESP_OK || done || count >= target) break;
        xSemaphoreTake(stream->data, portMAX_DELAY);
    }
    if (err == ESP_OK && count) {
        ESP_LOGI(TAG, "JR_TTS_STREAM_READY buffered_ms=%lu hold_ms=%u",
                 (unsigned long)(count * 1000U / (size_t)stream->rate), JR_TTS_STREAM_HOLD_MS);
        /* Short utterances already fully generated need no additional hold. */
        if (!done) vTaskDelay(pdMS_TO_TICKS(JR_TTS_STREAM_HOLD_MS));
        err = play_pcm_blocks(&stream->job->opts, stream->pcm, count, stream->rate,
                              stream->job->requested_us, stream);
    }
    portENTER_CRITICAL(&state_lock);
    stream->playback_error = err;
    portEXIT_CRITICAL(&state_lock);
    xSemaphoreGive(stream->done);
    vTaskDelete(NULL);
}

static esp_err_t synth_stream(const jr_tts_job_t *job, jr_tts_synth_t *c,
                             vtts_text_ws *ws, const vtts_text_opts *opts,
                             uint32_t *audio_ms, uint32_t *synth_ms, float *rtf)
{
    jr_tts_stream_t stream = {.job=job, .pcm=c->pcm, .rate=c->model->sample_rate};
    stream.data = xSemaphoreCreateBinary();
    stream.done = xSemaphoreCreateBinary();
    esp_err_t result = ESP_ERR_NO_MEM;
    if (!stream.data || !stream.done) goto finish;
    if (xTaskCreatePinnedToCore(stream_player, "tts_stream", 4096, &stream, 5, NULL, 0) != pdPASS)
        goto finish;
    c->stream = &stream;
    int64_t start = esp_timer_get_time();
    /* Let upstream split/normalize text and emit its native PCM windows. */
    int chunks = pronounced_text_to_ids(job->text, ws, opts, c);
    int64_t elapsed = esp_timer_get_time() - start;
    result = c->error != ESP_OK ? c->error : (chunks > 0 && c->count ? ESP_OK : ESP_FAIL);
    portENTER_CRITICAL(&state_lock);
    stream.published = c->count;
    stream.producer_error = result;
    stream.producer_done = true;
    portEXIT_CRITICAL(&state_lock);
    xSemaphoreGive(stream.data);
    *audio_ms = (uint32_t)(c->count * 1000U / (size_t)stream.rate);
    *synth_ms = (uint32_t)(elapsed / 1000);
    *rtf = *audio_ms ? (float)elapsed / (1000.0f * *audio_ms) : 0.0f;
    ESP_LOGI(TAG, "JR_TTS_STREAM_GENERATED chunks=%d audio_ms=%lu synth_ms=%lu rtf=%.3f result=%s",
             chunks, (unsigned long)*audio_ms, (unsigned long)*synth_ms,
             (double)*rtf, esp_err_to_name(result));
    /* Includes early playback/I2S failure: never release a buffer still in use. */
    xSemaphoreTake(stream.done, portMAX_DELAY);
    if (result == ESP_OK) result = stream.playback_error;
    c->stream = NULL;
finish:
    if (stream.data) vSemaphoreDelete(stream.data);
    if (stream.done) vSemaphoreDelete(stream.done);
    return result;
}

static esp_err_t synth_and_play(const jr_tts_job_t *job, uint32_t *audio_ms,
                                uint32_t *synth_ms, float *rtf, bool cache_only)
{
    if (jr_brain_enabled() && !job->wake_reply && !job->voice_suspended) return ESP_ERR_INVALID_STATE;

    if (job->wake_reply && !cache_only) {
        /* The normal path uses an immutable PCM clip, generated earlier when
         * Autonomous was turned on. No model load, PSRAM arena or TTS inference
         * is needed at wake time. If prewarm is still running, reuse its work. */
        const int16_t *ready_pcm = NULL;
        size_t ready_count = 0;
        int ready_rate = 0;
        if (!cached_reply(&ready_pcm, &ready_count, &ready_rate)) {
            (void)wait_for_cached_reply();
        }
        if (cached_reply(&ready_pcm, &ready_count, &ready_rate)) {
            if (!jr_resource_i2s_acquire(JR_I2S_OWNER_TTS, 0, "tts_wake_cached"))
                return ESP_ERR_INVALID_STATE;
            *audio_ms = (uint32_t)(ready_count * 1000U / (size_t)ready_rate);
            *synth_ms = 0;
            *rtf = 0.0f;
            ESP_LOGI(TAG, "JR_TTS_WAKE_CACHE_HIT audio_ms=%lu bytes=%lu",
                     (unsigned long)*audio_ms,
                     (unsigned long)(ready_count * sizeof(int16_t)));
            esp_err_t played = play_pcm(&job->opts, ready_pcm, ready_count, ready_rate, job->requested_us);
            jr_resource_i2s_release(JR_I2S_OWNER_TTS, "tts_wake_cached_done");
            return played;
        }
        portENTER_CRITICAL(&state_lock);
        bool still_preparing = wake_cache.started && !wake_cache.finished;
        portEXIT_CRITICAL(&state_lock);
        if (still_preparing) {
            ESP_LOGW(TAG, "JR_TTS_WAKE_CACHE not_ready_timeout; preserve beep_and_face");
            return ESP_ERR_TIMEOUT;
        }
        /* Prewarm could not start or failed; retain the existing lazy vTTS
         * synthesis as a fallback, and opportunistically populate the cache. */
    }

    bool i2s_owned = false;
    bool synth_locked = false;
    esp_err_t err = ESP_ERR_NO_MEM;
    void *weights = NULL;
    vtts_model *model = NULL;
    void *arena = NULL;
    vtts_text_ws *ws = NULL;
    int16_t *pcm = NULL;
    if (!cache_only) {
        if (!jr_resource_i2s_acquire(JR_I2S_OWNER_TTS, 0, "tts_speak"))
            return ESP_ERR_INVALID_STATE;
        i2s_owned = true;
    }
    if (!synth_mutex || xSemaphoreTake(synth_mutex, pdMS_TO_TICKS(15000)) != pdTRUE) {
        err = ESP_ERR_TIMEOUT;
        goto cleanup;
    }
    synth_locked = true;

    const uint8_t *start = job->opts.model == 'm' ? model_m_start : model_s_start;
    const uint8_t *end = job->opts.model == 'm' ? model_m_end : model_s_end;
    size_t bytes = (size_t)(end - start);
    const uint8_t *blob = start;
    weights = heap_caps_aligned_alloc(16, bytes, MALLOC_CAP_SPIRAM);
    if (weights) { memcpy(weights, start, bytes); blob = (const uint8_t *)weights; }

    model = heap_caps_calloc(1, sizeof(*model), MALLOC_CAP_SPIRAM);
    if (!model) goto cleanup;
    if (vtts_init(model, blob, bytes) != 0) { err = ESP_FAIL; goto cleanup; }
    if (model->sample_rate != 22050) { err = ESP_ERR_NOT_SUPPORTED; goto cleanup; }
    vtts_set_expressiveness(model, job->opts.expression);
    size_t arena_bytes = vtts_stream_arena_bytes(model, VTTS_TEXT_MAX_IDS, JR_TTS_FRAME_CAP);
    arena = heap_caps_aligned_alloc(16, arena_bytes, MALLOC_CAP_SPIRAM);
    ws = heap_caps_malloc(sizeof(*ws), MALLOC_CAP_SPIRAM);
    if (!arena || !ws) goto cleanup;
    size_t cap = (size_t)model->sample_rate * JR_TTS_MAX_AUDIO_SECONDS;
    if (!cache_only && !job->wake_reply) {
        /* Bound a complete clip by both time and the largest contiguous PSRAM
         * block, retaining a reserve for other device work. Streaming may have played a prefix. */
        size_t largest = heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM);
        if (largest <= JR_TTS_PSRAM_RESERVE) goto cleanup;
        cap = (largest - JR_TTS_PSRAM_RESERVE) / sizeof(int16_t);
        size_t max_samples = (size_t)model->sample_rate * JR_TTS_MANUAL_MAX_AUDIO_SECONDS;
        if (cap > max_samples) cap = max_samples;
        ESP_LOGI(TAG, "JR_TTS_CAPACITY capacity_ms=%lu text_bytes=%u",
                 (unsigned long)(cap * 1000U / (size_t)model->sample_rate), (unsigned)strlen(job->text));
    }
    pcm = heap_caps_malloc(cap * sizeof(int16_t), MALLOC_CAP_SPIRAM);
    if (!pcm) goto cleanup;

    vtts_lex lex;
    bool has_lex = vtts_lex_init(&lex, lex_en_start, (size_t)(lex_en_end - lex_en_start)) == 0;
    vtts_text_opts opts = {.lang = VTTS_LANG_PT, .lex = has_lex ? &lex : NULL};
    jr_tts_synth_t c = {.model=model, .arena=arena, .arena_bytes=arena_bytes,
                         .pcm=pcm, .count=0, .cap=cap, .speed=job->opts.speed,
                         .error=ESP_OK, .last_yield_us=esp_timer_get_time()};
    if (!cache_only && !job->wake_reply) {
        err = synth_stream(job, &c, ws, &opts, audio_ms, synth_ms, rtf);
        goto cleanup;
    }
    int64_t started_us = esp_timer_get_time();
    int chunks = pronounced_text_to_ids(job->text, ws, &opts, &c);
    int64_t synth_us = esp_timer_get_time() - started_us;
    if (c.error != ESP_OK || chunks <= 0 || c.count == 0) {
        err = c.error != ESP_OK ? c.error : ESP_FAIL;
        goto cleanup;
    }
    *audio_ms = (uint32_t)(c.count * 1000U / (size_t)model->sample_rate);
    *synth_ms = (uint32_t)(synth_us / 1000);
    *rtf = (float)synth_us * model->sample_rate / (1000000.0f * (float)c.count);
    ESP_LOGI(TAG, "model=%c chunks=%d audio_ms=%lu synth_ms=%lu rtf=%.3f psram_free=%u cache_only=%d",
             job->opts.model, chunks, (unsigned long)*audio_ms, (unsigned long)*synth_ms,
             (double)*rtf, (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM),
             cache_only ? 1 : 0);

    if (cache_only || job->wake_reply) {
        cache_reply_pcm(c.pcm, c.count, model->sample_rate);
    }
    if (cache_only) {
        const int16_t *ready_pcm = NULL;
        size_t ready_count = 0;
        int ready_rate = 0;
        err = cached_reply(&ready_pcm, &ready_count, &ready_rate) ? ESP_OK : ESP_ERR_NO_MEM;
    } else {
        /* Uncached wake fallback retains complete-clip playback. */
        err = play_pcm(&job->opts, c.pcm, c.count, model->sample_rate, job->requested_us);
    }

cleanup:
    if (pcm) heap_caps_free(pcm);
    if (ws) heap_caps_free(ws);
    if (arena) heap_caps_free(arena);
    if (model) heap_caps_free(model);
    if (weights) heap_caps_free(weights);
    if (synth_locked) xSemaphoreGive(synth_mutex);
    if (i2s_owned) jr_resource_i2s_release(JR_I2S_OWNER_TTS, "tts_speak_done");
    return err;
}

static void wake_cache_task(void *opaque)
{
    (void)opaque;
    /* Lightweight acknowledgement: always use Lite S, speed 1.0, expression
     * 1.0. Playback still respects the user's current volume/gain/filter. */
    jr_tts_status_t snapshot = {0};
    jr_tts_get_status(&snapshot);
    jr_tts_job_t job = {.opts=snapshot.settings, .wake_reply=true};
    job.opts.model = 's';
    job.opts.speed = 1.0f;
    job.opts.expression = 1.0f;
    snprintf(job.text, sizeof(job.text), "%s", JR_WAKE_REPLY_TEXT);
    uint32_t audio_ms = 0, synth_ms = 0;
    float rtf = 0.0f;
    ESP_LOGI(TAG, "JR_TTS_WAKE_CACHE_PREPARE start model=s");
    esp_err_t err = synth_and_play(&job, &audio_ms, &synth_ms, &rtf, true);
    portENTER_CRITICAL(&state_lock);
    wake_cache.finished = true;
    portEXIT_CRITICAL(&state_lock);
    ESP_LOGI(TAG, "JR_TTS_WAKE_CACHE_PREPARE done=%s synth_ms=%lu rtf=%.3f",
             esp_err_to_name(err), (unsigned long)synth_ms, (double)rtf);
    vTaskDelete(NULL);
}

static void voice_task(void *opaque)
{
    jr_tts_job_t *job = (jr_tts_job_t *)opaque;
    uint32_t audio_ms = 0, synth_ms = 0;
    float rtf = 0.0f;
    esp_err_t err=ESP_OK;
#if JRBOT_WITH_VOICE_UNIFIED
    if (!job->wake_reply) {
        err=jr_voice_suspend_for_tts(25000);
        job->voice_suspended=err==ESP_OK;
    }
#endif
    if(err==ESP_OK) err=synth_and_play(job, &audio_ms, &synth_ms, &rtf, false);
#if JRBOT_WITH_VOICE_UNIFIED
    if(job->voice_suspended) jr_voice_resume_after_tts();
#endif
    portENTER_CRITICAL(&state_lock);
    state.busy = false;
    state.last_error = err;
    state.last_audio_ms = audio_ms;
    state.last_synth_ms = synth_ms;
    state.last_rtf = rtf;
    state.last_total_ms = (uint32_t)((esp_timer_get_time() - job->requested_us) / 1000);
    if (err == ESP_OK) state.utterances++;
    portEXIT_CRITICAL(&state_lock);
    ESP_LOGI(TAG, "JR_TTS done source=%s result=%s",
             job->wake_reply ? "wake" : "manual", esp_err_to_name(err));
    TaskHandle_t wake_waiter = job->wake_waiter;
    free(job);
    if (wake_waiter) xTaskNotifyGive(wake_waiter);  /* I2S has been released. */
    vTaskDelete(NULL);
}
#endif

static esp_err_t start_speech(const char *utf8, bool from_wake)
{
    size_t length = utf8 ? strnlen(utf8, JR_TTS_MAX_TEXT_BYTES + 1) : 0;
    if (!length || length > JR_TTS_MAX_TEXT_BYTES) return ESP_ERR_INVALID_ARG;
    for (size_t i = 0; i < length; ++i) {
        unsigned char c = (unsigned char)utf8[i];
        if (c < 32 && c != '\n' && c != '\t') return ESP_ERR_INVALID_ARG;
    }
#if JRBOT_WITH_VTTS
#if !JRBOT_WITH_VOICE_UNIFIED
    if (jr_brain_enabled() && !from_wake) return ESP_ERR_INVALID_STATE;
#endif
    jr_tts_job_t *job = malloc(sizeof(*job));
    if (!job) return ESP_ERR_NO_MEM;
    portENTER_CRITICAL(&state_lock);
    /* Manual TTS still boots OFF. A physical WakeNet trigger explicitly
     * authorizes this one short reply, independently of the manual switch. */
    if ((!state.settings.enabled && !from_wake) || state.busy) {
        portEXIT_CRITICAL(&state_lock);
        free(job);
        return ESP_ERR_INVALID_STATE;
    }
    job->opts = state.settings;
    job->requested_us = esp_timer_get_time();
    job->voice_suspended = false;
    job->wake_reply = from_wake;
    job->wake_waiter = from_wake ? xTaskGetCurrentTaskHandle() : NULL;
    memcpy(job->text, utf8, length + 1);
    state.busy = true;
    state.last_first_audio_ms = 0;
    state.last_total_ms = 0;
    state.last_underruns = 0;
    portEXIT_CRITICAL(&state_lock);
    /* vTTS upstream parallel worker is pinned to core 1; run synthesis caller
     * on core 0 so its two-core kernels do not contend on the same core. */
    /* At idle priority, long frontend/model calls cannot continuously starve
     * IDLE0 between PCM callbacks. Keep the short wake path as accepted. */
    BaseType_t created = xTaskCreatePinnedToCore(voice_task, "jr_tts", 10240, job,
                                               from_wake ? 5 : tskIDLE_PRIORITY, NULL, 0);
    if (created != pdPASS) {
        portENTER_CRITICAL(&state_lock);
        state.busy = false;
        portEXIT_CRITICAL(&state_lock);
        free(job);
        return ESP_ERR_NO_MEM;
    }
    if (from_wake) {
        /* Only jr_voice's core-1 task uses this path. The vTTS worker runs on
         * core 0, allowing the upstream core-1 inference worker to run.
         * Keep the microphone closed until synthesis and playback complete. */
        (void)ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
        jr_tts_status_t result = {0};
        jr_tts_get_status(&result);
        return result.last_error;
    }
    return ESP_OK;
#else
    (void)from_wake;
    return ESP_ERR_NOT_SUPPORTED;
#endif
}

esp_err_t jr_tts_say(const char *utf8)
{
    return start_speech(utf8, false);
}

esp_err_t jr_tts_reply_to_wake(const char *utf8)
{
    return start_speech(utf8, true);
}

void jr_tts_prepare_wake_reply(void)
{
#if JRBOT_WITH_VTTS
    if (!initialized) jr_tts_init();
    portENTER_CRITICAL(&state_lock);
    bool start = !wake_cache.started;
    if (start) wake_cache.started = true;
    portEXIT_CRITICAL(&state_lock);
    if (!start) return;  /* At most one generation per boot. */

    /* Prepare on CPU0 without acquiring I2S. WakeNet listens on CPU1. The
     * low-priority task yields periodically to keep Wi-Fi and IDLE0 alive. */
    if (xTaskCreatePinnedToCore(wake_cache_task, "jr_tts_cache", 10240,
                                NULL, 1, NULL, 0) != pdPASS) {
        portENTER_CRITICAL(&state_lock);
        wake_cache.finished = true;
        portEXIT_CRITICAL(&state_lock);
        ESP_LOGW(TAG, "JR_TTS_WAKE_CACHE_PREPARE task_create_failed");
    }
#endif
}
