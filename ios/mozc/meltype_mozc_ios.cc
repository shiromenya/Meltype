// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors
//
// iOS Keyboard Extension 向けインプロセス Mozc C ブリッジ。
// アプリバンドル内の mozc.data を DataManager::CreateFromFile (mmap) で読み込み、
// Dirty Memory を抑えながら native/mozc/meltype_mozc_helper.cc と同一の 1 行プロトコルを処理する。

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "absl/status/status.h"
#include "absl/strings/str_split.h"
#include "absl/strings/string_view.h"
#include "base/system_util.h"
#include "composer/composer.h"
#include "config/config_handler.h"
#include "converter/attribute.h"
#include "converter/candidate.h"
#include "converter/converter_interface.h"
#include "converter/segments.h"
#include "data_manager/data_manager.h"
#include "dictionary/dictionary_interface.h"
#include "dictionary/user_dictionary_importer.h"
#include "dictionary/user_dictionary_util.h"
#include "engine/engine.h"
#include "protocol/commands.pb.h"
#include "protocol/config.pb.h"
#include "protocol/user_dictionary_storage.pb.h"
#include "request/conversion_request.h"

namespace {

constexpr char kUnitSeparator = '\x1f';
constexpr char kRecordSeparator = '\x1e';
constexpr char kUserDictionaryMark = '\x1d';

class IosMozcHelper {
 public:
  explicit IosMozcHelper(std::unique_ptr<mozc::Engine> engine)
      : engine_(std::move(engine)),
        config_(mozc::config::ConfigHandler::DefaultConfig()),
        converter_(engine_->GetConverter()),
        composer_(request_, config_) {}

  std::string Convert(absl::string_view context, absl::string_view reading) {
    mozc::Segments segments;
    if (!context.empty()) {
      (void)converter_->ReconstructHistory(&segments, context);
    }
    composer_.Reset();
    composer_.SetPreeditTextForTestOnly(reading);
    if (!converter_->StartConversion(BuildRequest(), &segments)) return "";

    std::string out;
    for (size_t i = 0; i < segments.conversion_segments_size(); ++i) {
      const mozc::Segment& segment = segments.conversion_segment(i);
      if (i > 0) out += kRecordSeparator;
      out += segment.key();
      for (size_t j = 0; j < segment.candidates_size(); ++j) {
        const auto& candidate = segment.candidate(j);
        if (candidate.attributes & mozc::converter::Attribute::COMMAND_CANDIDATE) continue;
        out += kUnitSeparator;
        if (candidate.attributes & mozc::converter::Attribute::USER_DICTIONARY) {
          out += kUserDictionaryMark;
        }
        out += candidate.value;
      }
    }
    return out;
  }

  std::string Reverse(absl::string_view text) {
    std::string key;
    for (const char c : text) {
      if (c >= '0' && c <= '9') {
        key += "\xEF\xBC";
        key += static_cast<char>('\x90' + (c - '0'));
      } else {
        key += c;
      }
    }
    mozc::Segments segments;
    if (!converter_->StartReverseConversion(&segments, key)) return "";
    std::string reading;
    for (size_t i = 0; i < segments.conversion_segments_size(); ++i) {
      const mozc::Segment& segment = segments.conversion_segment(i);
      if (segment.candidates_size() == 0) return "";
      reading += segment.candidate(0).value;
    }
    std::string half;
    for (size_t i = 0; i < reading.size(); ++i) {
      if (i + 2 < reading.size() && reading[i] == '\xEF' && reading[i + 1] == '\xBC' &&
          reading[i + 2] >= '\x90' && reading[i + 2] <= '\x99') {
        half += static_cast<char>('0' + (reading[i + 2] - '\x90'));
        i += 2;
      } else {
        half += reading[i];
      }
    }
    return half;
  }

  bool SetDictionary(absl::string_view words) {
    mozc::user_dictionary::UserDictionaryStorage storage;
    mozc::user_dictionary::UserDictionary* dictionary = storage.add_dictionaries();
    for (absl::string_view record : absl::StrSplit(words, kRecordSeparator, absl::SkipEmpty())) {
      const std::vector<absl::string_view> fields = absl::StrSplit(record, kUnitSeparator);
      if (fields.size() < 3) return false;
      const mozc::user_dictionary::RawEntry raw{
          .key = std::string(fields[0]),
          .value = std::string(fields[1]),
          .pos = std::string(fields[2]),
      };
      mozc::user_dictionary::UserDictionary::Entry entry;
      if (!mozc::user_dictionary::ConvertEntry(raw, &entry)) {
        entry.set_key(raw.key);
        entry.set_value(raw.value);
        entry.set_pos(mozc::user_dictionary::UserDictionary::NOUN);
      }
      mozc::user_dictionary::SanitizeEntry(&entry);
      if (!mozc::user_dictionary::ValidateEntry(entry).ok()) continue;
      *dictionary->add_entries() = std::move(entry);
    }
    mozc::dictionary::UserDictionaryInterface& user_dictionary =
        engine_->GetModulesForTesting().GetUserDictionary();
    user_dictionary.WaitForReloader();
    return user_dictionary.Load(storage);
  }

 private:
  mozc::ConversionRequest BuildRequest() {
    mozc::ConversionRequest::Options options = {
        .request_type = mozc::ConversionRequest::CONVERSION,
        .max_conversion_candidates_size = 64,
        .create_partial_candidates = false,
    };
    return mozc::ConversionRequestBuilder()
        .SetComposer(composer_)
        .SetRequestView(request_)
        .SetConfigView(config_)
        .SetOptions(std::move(options))
        .Build();
  }

  std::unique_ptr<mozc::Engine> engine_;
  const mozc::commands::Request request_;
  const mozc::config::Config config_;
  std::shared_ptr<const mozc::ConverterInterface> converter_;
  mozc::composer::Composer composer_;
};

std::mutex g_mutex;
std::unique_ptr<IosMozcHelper> g_helper;
std::string g_last_error;

uint8_t* MallocString(const std::string& s) {
  auto* buf = static_cast<uint8_t*>(std::malloc(s.size() + 1));
  if (!buf) return nullptr;
  std::memcpy(buf, s.data(), s.size());
  buf[s.size()] = 0;
  return buf;
}

}  // namespace

#define MELTYPE_EXPORT __attribute__((visibility("default"))) __attribute__((used))

extern "C" MELTYPE_EXPORT const char* meltype_mozc_ios_last_error(void) {
  std::lock_guard<std::mutex> lock(g_mutex);
  return g_last_error.c_str();
}

extern "C" MELTYPE_EXPORT int32_t meltype_mozc_ios_init(const char* mozc_data_path,
                                                        const char* user_profile_dir) {
  if (!mozc_data_path || mozc_data_path[0] == '\0') {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_last_error = "empty mozc_data_path";
    return 0;
  }
  std::lock_guard<std::mutex> lock(g_mutex);
  if (g_helper) return 1;

  if (user_profile_dir && user_profile_dir[0] != '\0') {
    mozc::SystemUtil::SetUserProfileDirectory(user_profile_dir);
  }
  auto dm = mozc::DataManager::CreateFromFile(mozc_data_path);
  if (!dm.ok()) {
    g_last_error = std::string("DataManager: ") + std::string(dm.status().message());
    std::fprintf(stderr, "[MeltypeMozc] DataManager::CreateFromFile failed: %s\n",
                 g_last_error.c_str());
    return 0;
  }
  auto engine = mozc::Engine::CreateEngine(std::move(*dm));
  if (!engine.ok()) {
    g_last_error = std::string("Engine: ") + std::string(engine.status().message());
    std::fprintf(stderr, "[MeltypeMozc] Engine::CreateEngine failed: %s\n",
                 g_last_error.c_str());
    return 0;
  }
  g_helper = std::make_unique<IosMozcHelper>(*std::move(engine));
  g_last_error.clear();
  return 1;
}

extern "C" MELTYPE_EXPORT uint8_t* meltype_mozc_ios_request(const uint8_t* request_utf8) {
  if (!request_utf8) return nullptr;
  std::lock_guard<std::mutex> lock(g_mutex);
  if (!g_helper) return MallocString("");

  absl::string_view line(reinterpret_cast<const char*>(request_utf8));
  if (!line.empty() && line.back() == '\n') line.remove_suffix(1);
  if (!line.empty() && line.back() == '\r') line.remove_suffix(1);

  const std::vector<absl::string_view> fields = absl::StrSplit(line, '\t');
  if (fields.empty()) return MallocString("");
  if (fields[0] == "C" && fields.size() >= 3) {
    return MallocString(g_helper->Convert(fields[1], fields[2]));
  }
  if (fields[0] == "R" && fields.size() >= 2) {
    return MallocString(g_helper->Reverse(fields[1]));
  }
  if (fields[0] == "D" && fields.size() >= 2) {
    return MallocString(g_helper->SetDictionary(fields[1]) ? "OK" : "NG");
  }
  return MallocString("");
}
