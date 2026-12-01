#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Meltype Contributors
#
# Builds Mozc dictionary (mozc.data) and the in-process iOS C bridge library
# from the pinned MOZC_COMMIT on macOS + Xcode.
#   Usage: BAZEL=/path/to/bazelisk bash ios/tools/build-mozc-ios.sh [mozc_dir] [bazel_cache]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOZC_DIR="${1:-$HOME/mozc-ios}"
CACHE="${2:-}"
COMMIT="$(tr -d '[:space:]' < "$HERE/mozc/MOZC_COMMIT")"
OUT="$HERE/build/mozc"
BAZEL_BIN="${BAZEL:-bazel}"

if [[ ! -d "$MOZC_DIR/.git" ]]; then
  mkdir -p "$MOZC_DIR"
  git -C "$MOZC_DIR" init -q
  git -C "$MOZC_DIR" remote add origin https://github.com/google/mozc.git
  git -C "$MOZC_DIR" fetch -q --depth 1 origin "$COMMIT"
  git -C "$MOZC_DIR" checkout -q FETCH_HEAD
  git -C "$MOZC_DIR" submodule update -q --init --recursive --depth 1
fi

SRC="$MOZC_DIR/src"
mkdir -p "$OUT"

# user_dictionary_importer の visibility に //converter:__pkg__ を追加 (build-mozc-helper.sh と同じ)
DICT_RULES="$SRC/dictionary/BUILD.bazel"
perl -0pi -e 's/(textual_hdrs = \[":pos_map"\],\n( *)visibility = \[\n)(?!\2    "\/\/converter:__pkg__",)/$1$2    "\/\/converter:__pkg__",\n/' "$DICT_RULES"

cp "$HERE/mozc/meltype_mozc_ios.cc" "$SRC/converter/"
git -C "$MOZC_DIR" checkout -q HEAD -- src/converter/BUILD.bazel
printf '\n%s\n' "$(cat "$HERE/mozc/BUILD.fragment")" >> "$SRC/converter/BUILD.bazel"

cd "$SRC"
python3 build_tools/update_deps.py

COMMON_OPTS=(--config release_build)
[[ -n "$CACHE" ]] && COMMON_OPTS+=("--disk_cache=$CACHE")

echo "== 1/2 Building mozc.data =="
"$BAZEL_BIN" build --config oss_macos "${COMMON_OPTS[@]}" //data_manager/oss:mozc.data
DATA_FILE="$("$BAZEL_BIN" cquery --config oss_macos "${COMMON_OPTS[@]}" //data_manager/oss:mozc.data --output=files | tail -n 1)"
cp -f "$DATA_FILE" "$OUT/mozc.data"

echo "== 2/2 Building meltype_mozc_ios (iOS arm64) =="
"$BAZEL_BIN" build --config oss_ios --ios_minimum_os=16.0 "${COMMON_OPTS[@]}" //converter:meltype_mozc_ios

cp -f "$MOZC_DIR/LICENSE" "$OUT/MOZC-LICENSE.txt"
cp -f data/installer/credits_en.html "$OUT/MOZC-CREDITS.html"
echo "Built Mozc artifacts in $OUT"
