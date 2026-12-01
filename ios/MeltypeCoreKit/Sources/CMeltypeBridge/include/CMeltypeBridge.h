// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

#ifndef CMELTYPE_BRIDGE_H
#define CMELTYPE_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint8_t* (*meltype_mozc_callback_t)(const uint8_t* request);
typedef void (*meltype_ready_callback_t)(void);

/// Resolves Meltype.Core C API symbols from an explicit library path (if non-NULL),
/// MELTYPE_NATIVE_LIB, embedded framework, or RTLD_DEFAULT (statically linked).
bool cmeltype_load(const char* explicit_path);

/// Returns true if Meltype.Core C API symbols have been resolved.
bool cmeltype_is_loaded(void);

/// Returns the last dlopen/dlsym diagnostic string if loading failed.
const char* cmeltype_last_error(void);

int32_t cmeltype_inprocess_init(meltype_mozc_callback_t mozc_request);
void cmeltype_set_conversion_ready(meltype_ready_callback_t notify);
void* cmeltype_ime_create(void);
uint8_t* cmeltype_ime_handle(void* handle, const uint8_t* json);
void cmeltype_ime_destroy(void* handle);
void cmeltype_free(void* ptr);
void cmeltype_shutdown(void);
uint8_t* cmeltype_data_directory(void);
uint8_t* cmeltype_version(void);
uint8_t* cmeltype_typed_reading(const uint8_t* data_directory, const uint8_t* input);
uint8_t* cmeltype_user_dictionary(const uint8_t* data_directory, const uint8_t* request);

/// Allocates a NUL-terminated UTF-8 buffer with malloc (for returning from mozc_request to Core).
uint8_t* cmeltype_strdup_utf8(const char* text);

#ifdef __cplusplus
}
#endif

#endif // CMELTYPE_BRIDGE_H
