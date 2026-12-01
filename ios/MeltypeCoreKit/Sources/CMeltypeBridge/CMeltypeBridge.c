// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

#include "CMeltypeBridge.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t (*fn_android_init_t)(meltype_mozc_callback_t);
typedef void (*fn_set_conversion_ready_t)(meltype_ready_callback_t);
typedef void* (*fn_ime_create_t)(void);
typedef uint8_t* (*fn_ime_handle_t)(void*, const uint8_t*);
typedef void (*fn_ime_destroy_t)(void*);
typedef void (*fn_free_t)(void*);
typedef void (*fn_shutdown_t)(void);
typedef uint8_t* (*fn_data_directory_t)(void);
typedef uint8_t* (*fn_version_t)(void);
typedef uint8_t* (*fn_typed_reading_t)(const uint8_t*, const uint8_t*);
typedef uint8_t* (*fn_user_dictionary_t)(const uint8_t*, const uint8_t*);

static struct {
    bool loaded;
    fn_android_init_t android_init;
    fn_set_conversion_ready_t set_conversion_ready;
    fn_ime_create_t ime_create;
    fn_ime_handle_t ime_handle;
    fn_ime_destroy_t ime_destroy;
    fn_free_t free_fn;
    fn_shutdown_t shutdown_fn;
    fn_data_directory_t data_directory;
    fn_version_t version;
    fn_typed_reading_t typed_reading;
    fn_user_dictionary_t user_dictionary;
} g_api = {0};

static char g_last_error[512] = {0};

static void record_dlerror(const char* context) {
    const char* err = dlerror();
    snprintf(g_last_error, sizeof(g_last_error), "%s: %s", context, err ? err : "symbol missing");
}

static bool resolve_from(void* handle, const char* source) {
    if (!handle) {
        record_dlerror(source);
        return false;
    }
    fn_android_init_t init_fn = (fn_android_init_t)dlsym(handle, "meltype_android_init");
    fn_ime_create_t create_fn = (fn_ime_create_t)dlsym(handle, "meltype_ime_create");
    fn_ime_handle_t handle_fn = (fn_ime_handle_t)dlsym(handle, "meltype_ime_handle");
    fn_ime_destroy_t destroy_fn = (fn_ime_destroy_t)dlsym(handle, "meltype_ime_destroy");
    fn_free_t free_fn = (fn_free_t)dlsym(handle, "meltype_free");
    if (!init_fn || !create_fn || !handle_fn || !destroy_fn || !free_fn) {
        record_dlerror(source);
        return false;
    }
    g_api.android_init = init_fn;
    g_api.set_conversion_ready = (fn_set_conversion_ready_t)dlsym(handle, "meltype_set_conversion_ready");
    g_api.ime_create = create_fn;
    g_api.ime_handle = handle_fn;
    g_api.ime_destroy = destroy_fn;
    g_api.free_fn = free_fn;
    g_api.shutdown_fn = (fn_shutdown_t)dlsym(handle, "meltype_shutdown");
    g_api.data_directory = (fn_data_directory_t)dlsym(handle, "meltype_data_directory");
    g_api.version = (fn_version_t)dlsym(handle, "meltype_version");
    g_api.typed_reading = (fn_typed_reading_t)dlsym(handle, "meltype_typed_reading");
    g_api.user_dictionary = (fn_user_dictionary_t)dlsym(handle, "meltype_user_dictionary");
    g_api.loaded = true;
    g_last_error[0] = '\0';
    return true;
}

bool cmeltype_load(const char* explicit_path) {
    if (g_api.loaded) return true;

    if (explicit_path && explicit_path[0] != '\0') {
        void* h = dlopen(explicit_path, RTLD_NOW | RTLD_LOCAL);
        return resolve_from(h, explicit_path);
    }

    const char* env_path = getenv("MELTYPE_NATIVE_LIB");
    if (env_path && env_path[0] != '\0') {
        void* h = dlopen(env_path, RTLD_NOW | RTLD_LOCAL);
        return resolve_from(h, env_path);
    }

    // Statically linked symbols in the main binary / app extension.
    if (resolve_from(RTLD_DEFAULT, "RTLD_DEFAULT")) return true;

    // Embedded framework or dylib fallbacks.
    static const char* const candidates[] = {
        "@rpath/MeltypeNative.framework/MeltypeNative",
        "@rpath/libMeltypeNative.dylib",
        "@executable_path/Frameworks/MeltypeNative.framework/MeltypeNative",
        "@executable_path/../../Frameworks/MeltypeNative.framework/MeltypeNative",
        NULL
    };
    for (int i = 0; candidates[i] != NULL; ++i) {
        void* h = dlopen(candidates[i], RTLD_NOW | RTLD_LOCAL);
        if (resolve_from(h, candidates[i])) return true;
    }
    return false;
}

bool cmeltype_is_loaded(void) {
    return g_api.loaded;
}

const char* cmeltype_last_error(void) {
    return g_last_error;
}

int32_t cmeltype_inprocess_init(meltype_mozc_callback_t mozc_request) {
    return g_api.loaded && g_api.android_init ? g_api.android_init(mozc_request) : 0;
}

void cmeltype_set_conversion_ready(meltype_ready_callback_t notify) {
    if (g_api.loaded && g_api.set_conversion_ready) g_api.set_conversion_ready(notify);
}

void* cmeltype_ime_create(void) {
    return g_api.loaded && g_api.ime_create ? g_api.ime_create() : NULL;
}

uint8_t* cmeltype_ime_handle(void* handle, const uint8_t* json) {
    return g_api.loaded && g_api.ime_handle ? g_api.ime_handle(handle, json) : NULL;
}

void cmeltype_ime_destroy(void* handle) {
    if (g_api.loaded && g_api.ime_destroy) g_api.ime_destroy(handle);
}

void cmeltype_free(void* ptr) {
    if (g_api.loaded && g_api.free_fn && ptr) g_api.free_fn(ptr);
}

void cmeltype_shutdown(void) {
    if (g_api.loaded && g_api.shutdown_fn) g_api.shutdown_fn();
}

uint8_t* cmeltype_data_directory(void) {
    return g_api.loaded && g_api.data_directory ? g_api.data_directory() : NULL;
}

uint8_t* cmeltype_version(void) {
    return g_api.loaded && g_api.version ? g_api.version() : NULL;
}

uint8_t* cmeltype_typed_reading(const uint8_t* data_directory, const uint8_t* input) {
    return g_api.loaded && g_api.typed_reading ? g_api.typed_reading(data_directory, input) : NULL;
}

uint8_t* cmeltype_user_dictionary(const uint8_t* data_directory, const uint8_t* request) {
    return g_api.loaded && g_api.user_dictionary ? g_api.user_dictionary(data_directory, request) : NULL;
}

uint8_t* cmeltype_strdup_utf8(const char* text) {
    if (!text) return NULL;
    size_t len = strlen(text);
    uint8_t* buf = (uint8_t*)malloc(len + 1);
    if (!buf) return NULL;
    memcpy(buf, text, len);
    buf[len] = 0;
    return buf;
}
