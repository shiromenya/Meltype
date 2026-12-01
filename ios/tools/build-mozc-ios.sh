#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Meltype Contributors
#
# Builds Mozc dictionary (mozc.data) and a single combined static library
# (libMeltypeMozc.a) for iOS from the pinned MOZC_COMMIT on macOS + Xcode.
# Outputs are placed in ios/MozcResources/ for use with ios/project.mozc.yml.
#
#   Usage: BAZEL=/path/to/bazelisk bash ios/tools/build-mozc-ios.sh [mozc_dir] [bazel_cache] [ios_cpu]
#   ios_cpu: arm64 (default, device) or sim_arm64 (simulator)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
MOZC_DIR="${1:-$HOME/mozc-ios}"
CACHE="${2:-}"
IOS_CPU="${3:-arm64}"
COMMIT="$(tr -d '[:space:]' < "$HERE/mozc/MOZC_COMMIT")"
OUT="$HERE/MozcResources"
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

# Mozc の iOS (TARGET=ios) ビルドで抜けている 2 か所を補正:
# 1) base/BUILD.bazel の mozc_version_txt に ios = ["--target_platform=iOS"] を追加
# 2) ルート BUILD.bazel の :macro に "MOZC_BUILD" を追加 (mac_util.mm の Unknown branding 回避)
git -C "$MOZC_DIR" checkout -q HEAD -- src/base/BUILD.bazel src/BUILD.bazel
perl -0pi -e 's/(macos = \["--target_platform=Mac"\],)/ios = ["--target_platform=iOS"],\n               $1/' "$SRC/base/BUILD.bazel"
grep -q 'target_platform=iOS' "$SRC/base/BUILD.bazel" || { echo "Failed to patch base/BUILD.bazel" >&2; exit 1; }

perl -0pi -e 's/(ios = \[\n *"MOZC_USE_MOZC_TESTING",\n)/$1            "MOZC_BUILD",\n/' "$SRC/BUILD.bazel"
perl -0ne 'exit(/ios = \[\s*"MOZC_USE_MOZC_TESTING",\s*"MOZC_BUILD",/ ? 0 : 1)' "$SRC/BUILD.bazel" || { echo "Failed to patch root BUILD.bazel" >&2; exit 1; }

cp "$HERE/mozc/meltype_mozc_ios.cc" "$SRC/converter/"
git -C "$MOZC_DIR" checkout -q HEAD -- src/converter/BUILD.bazel
printf '\n%s\n' "$(cat "$HERE/mozc/BUILD.fragment")" >> "$SRC/converter/BUILD.bazel"

cd "$SRC"
python3 build_tools/update_deps.py

COMMON_OPTS=(--config release_build)
if [[ -f "$ROOT/native/mozc/bazel-downloader.cfg" ]]; then
  COMMON_OPTS+=("--downloader_config=$ROOT/native/mozc/bazel-downloader.cfg")
fi
[[ -n "$CACHE" ]] && COMMON_OPTS+=("--disk_cache=$CACHE")

echo "== 1/3 Building meltype_mozc_ios (iOS $IOS_CPU) =="
IOS_OPTS=(
  --noenable_platform_specific_config
  --config=macos_env
  --define=TARGET=ios
  "--platforms=@build_bazel_apple_support//platforms:ios_${IOS_CPU}"
  --ios_minimum_os=16.0
  "${COMMON_OPTS[@]}"
)
"$BAZEL_BIN" build "${IOS_OPTS[@]}" //converter:meltype_mozc_ios

echo "== 2/3 Merging transitive static archives into libMeltypeMozc.a =="
ARCHIVE_LIST="$(mktemp)"
trap 'rm -f "$ARCHIVE_LIST"' EXIT
"$BAZEL_BIN" cquery "${IOS_OPTS[@]}" \
  'deps(//converter:meltype_mozc_ios)' --output=files \
  | grep '\.a$' | sort -u > "$ARCHIVE_LIST"

if [[ ! -s "$ARCHIVE_LIST" ]]; then
  echo "No static archives found for //converter:meltype_mozc_ios" >&2
  exit 1
fi

libtool -static -o "$OUT/libMeltypeMozc.a" -filelist "$ARCHIVE_LIST"

echo "== 3/3 Building mozc.data =="
"$BAZEL_BIN" build --config oss_macos "${COMMON_OPTS[@]}" //data_manager/oss:mozc.data
DATA_FILE="$("$BAZEL_BIN" cquery --config oss_macos "${COMMON_OPTS[@]}" //data_manager/oss:mozc.data --output=files | tail -n 1)"
cp -f "$DATA_FILE" "$OUT/mozc.data"

cp -f "$MOZC_DIR/LICENSE" "$OUT/MOZC-LICENSE.txt"
cp -f data/installer/credits_en.html "$OUT/MOZC-CREDITS.html"
ls -lh "$OUT/mozc.data" "$OUT/libMeltypeMozc.a"
echo "Built Mozc iOS artifacts in $OUT"
