#ifndef IAPK_BRIDGE_H
#define IAPK_BRIDGE_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct IapkEngine IapkEngine;

typedef void (*IapkFrameCallback)(
    void *ctx,
    const uint8_t *rgba_pixels,
    int32_t width,
    int32_t height,
    int32_t dirty_x,
    int32_t dirty_y,
    int32_t dirty_w,
    int32_t dirty_h
);

typedef void (*IapkAudioCallback)(
    void *ctx,
    const int16_t *pcm_stereo_48k,
    size_t sample_count
);

typedef void (*IapkLogCallback)(
    void *ctx,
    int32_t priority,
    const char *tag,
    const char *message
);

typedef void (*IapkEventCallback)(
    void *ctx,
    int32_t kind,
    const char *payload
);

typedef void (*IapkSizeCallback)(
    void *ctx,
    int32_t width,
    int32_t height
);

/* Web engine command from the guest (tinydroid.WebEngine.tell):
   "there", "open SCALE FOLDER", "page N", "send N {cdp json}",
   "shut N", "quit", "own". Return false if unavailable.
   Answers/events go back through iapk_web_push(page, cdp_json). */
typedef bool (*IapkWebCallback)(void *ctx, const char *cmd);

/* GPU driver (guest GLES): op 0=create(share)->ctx, 1=destroy(ctx),
   2=current(ctx)->bool, 3=is_es()->bool. Address resolves a gl* symbol. */
typedef uint64_t (*IapkGlCallback)(void *ctx, int32_t op, uint64_t arg);
typedef uintptr_t (*IapkGlAddressCallback)(void *ctx, const char *name);

typedef struct IapkCallbacks {
    void *ctx;
    IapkFrameCallback on_frame;
    IapkAudioCallback on_audio;
    IapkLogCallback on_log;
    IapkEventCallback on_event;
    IapkSizeCallback on_resize;
    IapkWebCallback on_web;
    IapkGlCallback on_gl;
    IapkGlAddressCallback on_gl_address;
} IapkCallbacks;

typedef struct IapkConfig {
    const char *system_dir;
    const char *data_dir;
    const char *apk_guest_path;
    const char *locale;
    const char *timezone;
    int32_t width;
    int32_t height;
    int32_t dpi;
    uint32_t ram_budget_mb;
    uint32_t target_fps;
    bool network_enabled;
    bool audio_enabled;
} IapkConfig;

typedef struct IapkStats {
    uint64_t rss_kb;
    uint64_t java_heap_bytes;
    uint64_t classes_loaded;
    uint64_t thread_count;
    uint64_t instructions;
    int32_t screen_width;
    int32_t screen_height;
    bool running;
} IapkStats;

typedef struct IapkApkInfo {
    char *package_name;
    char *app_label;
    char *version_name;
    uint8_t *icon_png_data;
    size_t icon_png_len;
    uint32_t icon_bg_argb;
    bool valid;
} IapkApkInfo;

/* Event kinds delivered to IapkEventCallback */
enum {
    IAPK_EVENT_HOME = 1,
    IAPK_EVENT_OPEN = 2,
    IAPK_EVENT_KEYBOARD_SHOW = 3,
    IAPK_EVENT_KEYBOARD_HIDE = 4,
    IAPK_EVENT_DRAWN = 5,
    IAPK_EVENT_IDLE = 6,
    IAPK_EVENT_CRASH = 7,
    IAPK_EVENT_EXIT = 8,
    IAPK_EVENT_OTHER = 9
};

/* Push a DevTools-protocol message for a guest web page. */
void iapk_web_push(int32_t page, const char *cdp_json);

/* Lifecycle */
IapkEngine *iapk_engine_create(
    const IapkConfig *config,
    const IapkCallbacks *callbacks,
    char **error_out
);

void iapk_engine_destroy(IapkEngine *engine);

/* Advance VM execution by up to max_ms milliseconds.
 * Returns recommended sleep time in milliseconds (>= 0), or -1.0 if exited. */
double iapk_engine_step(IapkEngine *engine, double max_ms);

/* Input & Control */
void iapk_engine_touch(IapkEngine *engine, int32_t action, float x, float y);
void iapk_engine_wheel(IapkEngine *engine, float x, float y, float dx, float dy, bool notch);
void iapk_engine_key(IapkEngine *engine, int32_t action, int32_t keycode, int32_t meta);
void iapk_engine_text(IapkEngine *engine, const char *utf8_text);
void iapk_engine_compose(IapkEngine *engine, const char *utf8_text);
void iapk_engine_rotate(IapkEngine *engine, const char *orientation);
void iapk_engine_set_fps(IapkEngine *engine, uint32_t fps);
void iapk_engine_set_network(IapkEngine *engine, bool enabled);
void iapk_engine_set_audio(IapkEngine *engine, bool enabled);
void iapk_engine_sync_storage(IapkEngine *engine);
void iapk_engine_gc(IapkEngine *engine);
void iapk_engine_get_stats(IapkEngine *engine, IapkStats *out_stats);

/* APK inspection (extracts package name, label, version, icon PNG) */
IapkApkInfo iapk_inspect_apk(const char *host_apk_path);
void iapk_free_apk_info(IapkApkInfo info);
void iapk_free_string(char *s);

#ifdef __cplusplus
}
#endif

#endif /* IAPK_BRIDGE_H */
