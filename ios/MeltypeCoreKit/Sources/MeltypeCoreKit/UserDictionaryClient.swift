// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import CMeltypeBridge
import Foundation

public struct UserWordEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(reading)\t\(word)\t\(pos)\t\(category)" }
    public let reading: String
    public let word: String
    public let pos: String
    public let category: String

    public init(reading: String, word: String, pos: String = "名詞", category: String = "") {
        self.reading = reading
        self.word = word
        self.pos = pos
        self.category = category
    }
}

public struct UserDictionaryResult: Sendable, Equatable {
    public let words: [UserWordEntry]?
    public let error: String?
}

/// Core の meltype_typed_reading / meltype_user_dictionary を呼び出して userdict.txt を管理する。
public final class UserDictionaryClient: Sendable {
    public let dataDirectoryPath: String

    public init(dataDirectoryURL: URL) {
        self.dataDirectoryPath = dataDirectoryURL.path
    }

    /// ローマ字を含む読み (例: "kigoutou") をひらがな ("きごうとう") に変換する。
    public func toHiragana(_ rawReading: String) -> String {
        guard cmeltype_load(nil) else {
            return rawReading.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return dataDirectoryPath.withCString { dirPtr in
            rawReading.withCString { inputPtr in
                let dirU8 = UnsafeRawPointer(dirPtr).assumingMemoryBound(to: UInt8.self)
                let inU8 = UnsafeRawPointer(inputPtr).assumingMemoryBound(to: UInt8.self)
                guard let outPtr = cmeltype_typed_reading(dirU8, inU8) else {
                    return rawReading.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                defer { cmeltype_free(outPtr) }
                return String(cString: outPtr)
            }
        }
    }

    public func list() -> UserDictionaryResult {
        send(RequestPayload(op: "list", reading: nil, word: nil, target: nil))
    }

    public func add(reading: String, word: String) -> UserDictionaryResult {
        let hiragana = toHiragana(reading)
        return send(RequestPayload(op: "add", reading: hiragana, word: word, target: nil))
    }

    public func edit(target: UserWordEntry, reading: String, word: String) -> UserDictionaryResult {
        let hiragana = toHiragana(reading)
        return send(RequestPayload(op: "edit", reading: hiragana, word: word, target: target))
    }

    public func remove(target: UserWordEntry) -> UserDictionaryResult {
        send(RequestPayload(op: "remove", reading: nil, word: nil, target: target))
    }

    private struct RequestPayload: Encodable {
        let op: String
        let reading: String?
        let word: String?
        let target: UserWordEntry?
    }

    private struct ResponsePayload: Decodable {
        let words: [UserWordEntry]?
        let error: String?
    }

    private func send(_ payload: RequestPayload) -> UserDictionaryResult {
        guard cmeltype_load(nil) else {
            return UserDictionaryResult(words: nil, error: "変換エンジンを読み込めませんでした。")
        }
        try? FileManager.default.createDirectory(atPath: dataDirectoryPath, withIntermediateDirectories: true)
        guard let reqData = try? JSONEncoder().encode(payload),
              let reqString = String(data: reqData, encoding: .utf8) else {
            return UserDictionaryResult(words: nil, error: "要求を作成できませんでした。")
        }

        let responseJSON: String? = dataDirectoryPath.withCString { dirPtr in
            reqString.withCString { reqPtr in
                let dirU8 = UnsafeRawPointer(dirPtr).assumingMemoryBound(to: UInt8.self)
                let reqU8 = UnsafeRawPointer(reqPtr).assumingMemoryBound(to: UInt8.self)
                guard let outPtr = cmeltype_user_dictionary(dirU8, reqU8) else { return nil }
                defer { cmeltype_free(outPtr) }
                return String(cString: outPtr)
            }
        }

        guard let responseJSON,
              let data = responseJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ResponsePayload.self, from: data) else {
            return UserDictionaryResult(words: nil, error: "応答を読めませんでした。")
        }
        return UserDictionaryResult(words: decoded.words, error: decoded.error)
    }
}
