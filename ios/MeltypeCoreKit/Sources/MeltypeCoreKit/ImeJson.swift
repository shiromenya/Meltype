// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation

// Core (src/Meltype.Core/Ime) とのやり取りの JSON。
// FrontProtocolTests (src/Meltype.Core.Tests) が ImeOutput から ImeEventFactory の手前までの Decodable 構造体のフィールドを検査する。

/// 本体の応答 (ImeOutput) のうち、iOS で使う項目。
public struct ImeOutput: Decodable, Sendable {
    public let state: ImeState
    public let result: SessionResult
}

public enum LanguageMode: String, Decodable, Sendable {
    case japanese = "Japanese"
    case alphanumeric = "Alphanumeric"
}

public struct ImeState: Decodable, Sendable {
    public let languageMode: LanguageMode
}

public struct SessionResult: Decodable, Sendable {
    public let consumed: Bool
    public let commits: [ImeCommit]
    public let view: ImeView?
}

public struct ImeCommit: Decodable, Sendable, Equatable {
    public let text: String
    public let removeBefore: String?
    public let moveCaretBack: Int
}

public struct ImeView: Decodable, Sendable, Equatable {
    public let text: String
    public let converting: Bool
    public let clauses: [String]
    public let selectedClause: Int
    /// 変換中の文字の中のカーソルを、末尾から何文字 (UTF-16) 前に置くか。
    public let caretBack: Int
    public let candidates: ImeCandidates?
}

public struct ImeCandidates: Decodable, Sendable, Equatable {
    public let items: [String]
    public let selected: Int
}

/// Core に送る出来事 (ImeEvent) を組み立てる。
public enum ImeEventFactory {
    public static let version = 1
    public static let instance = "ios"

    public static let vkBack = 0x08
    public static let vkReturn = 0x0D
    public static let vkSpace = 0x20
    public static let vkLeft = 0x25
    public static let vkRight = 0x27

    public static func characterKey(_ ch: UnicodeScalar, shift: Bool, field: ImeFieldFacts) -> String {
        event(type: "KeyPressed", field: field, extra: [
            "key": ["ch": Int(ch.value), "shift": shift],
        ])
    }

    public static func virtualKey(_ vk: Int, shift: Bool = false, field: ImeFieldFacts) -> String {
        var key: [String: Any] = ["vk": vk]
        if shift { key["shift"] = true }
        return event(type: "KeyPressed", field: field, extra: ["key": key])
    }

    public static func commitRequested(field: ImeFieldFacts?, focusLeft: Bool = false) -> String {
        event(type: "CommitRequested", field: field, extra: [
            "caret": caretObject(focusLeft: focusLeft),
        ])
    }

    public static func committedByApp(field: ImeFieldFacts?, focusLeft: Bool = false) -> String {
        event(type: "CommittedByApp", field: field, extra: [
            "caret": caretObject(focusLeft: focusLeft),
        ])
    }

    public static func focusEntered(field: ImeFieldFacts?) -> String {
        event(type: "CaretMoved", field: field, extra: [
            "caret": caretObject(focusEntered: true),
        ])
    }

    public static func caretMoved(field: ImeFieldFacts?) -> String {
        event(type: "CaretMoved", field: field, extra: [
            "caret": caretObject(),
        ])
    }

    public static func modeToggleRequested(field: ImeFieldFacts?) -> String {
        event(type: "ModeToggleRequested", field: field)
    }

    public static func japaneseModeSelected(field: ImeFieldFacts?) -> String {
        event(type: "JapaneseModeSelected", field: field)
    }

    public static func alphanumericModeSelected(field: ImeFieldFacts?) -> String {
        event(type: "AlphanumericModeSelected", field: field)
    }

    public static func conversionFinished(field: ImeFieldFacts?) -> String {
        event(type: "ConversionFinished", field: field)
    }

    public static func candidateClicked(index: Int, field: ImeFieldFacts?) -> String {
        event(type: "CandidateClicked", field: field, extra: [
            "index": index,
            "commitThroughClause": true,
        ])
    }

    public static func parse(_ json: String) throws -> ImeOutput {
        guard let data = json.data(using: .utf8) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return try JSONDecoder().decode(ImeOutput.self, from: data)
    }

    private static func caretObject(focusEntered: Bool = false, focusLeft: Bool = false) -> [String: Any] {
        var dict: [String: Any] = ["moved": true, "passedKey": 0]
        if focusEntered { dict["focusEntered"] = true }
        if focusLeft { dict["focusLeft"] = true }
        return dict
    }

    private static func event(type: String, field: ImeFieldFacts?, extra: [String: Any] = [:]) -> String {
        var root: [String: Any] = [
            "version": version,
            "type": type,
            "instance": instance,
        ]
        if let field {
            root["field"] = field.toJSONObject()
        }
        for (k, v) in extra {
            root[k] = v
        }
        guard let data = try? JSONSerialization.data(withJSONObject: root),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

/// 入力欄の事実 (ImeField)。
public struct ImeFieldFacts: Sendable, Equatable {
    public let before: String?
    public let after: String?
    public let composing: Bool
    public let traits: [String]
    public let canRemove: Bool
    public let selection: String?
    public let app: String?

    public init(
        before: String? = nil,
        after: String? = nil,
        composing: Bool = false,
        traits: [String] = [],
        canRemove: Bool = true,
        selection: String? = nil,
        app: String? = nil
    ) {
        self.before = before
        self.after = after
        self.composing = composing
        self.traits = traits
        self.canRemove = canRemove
        self.selection = selection
        self.app = app
    }

    fileprivate func toJSONObject() -> [String: Any] {
        var obj: [String: Any] = [
            "composing": composing,
            "traits": traits,
            "canRemove": canRemove,
        ]
        if let before { obj["before"] = before }
        if let after { obj["after"] = after }
        if let selection { obj["selection"] = selection }
        if let app { obj["app"] = app }
        return obj
    }
}
