// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

#ifndef MELTYPE_MOZC_BRIDGE_H
#define MELTYPE_MOZC_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int32_t meltype_mozc_ios_init(const char* _Nullable mozc_data_path, const char* _Nullable user_profile_dir);
uint8_t* _Nullable meltype_mozc_ios_request(const uint8_t* _Nullable request_utf8);
const char* _Nullable meltype_mozc_ios_last_error(void);

#ifdef __cplusplus
}
#endif

#endif // MELTYPE_MOZC_BRIDGE_H
