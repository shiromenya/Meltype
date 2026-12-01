// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation

public enum LayoutId: String, Sendable, Equatable, CaseIterable {
    case romaji
    case qwerty
    case symbols
    case symbols2

    public var isEnglish: Bool { self == .qwerty }
}

public enum KeyAction: Sendable, Equatable {
    case romaji(Character)
    case text(String)
    case shift
    case delete
    case space
    case enter
    case switchLayout(LayoutId)
    case backToLetters
    case toggleLanguage
    case emoji
    case nextInputMode // iOS 地球儀キー (advanceToNextInputMode)
    case dismissKeyboard // iPad 用キーボード収納キー (dismissKeyboard)
}

public struct KeySpec: Sendable, Equatable, Identifiable {
    public let id: String
    public let action: KeyAction
    public let label: String
    public let accessibilityLabel: String
    public let widthWeight: Double

    public init(
        id: String,
        action: KeyAction,
        label: String,
        accessibilityLabel: String? = nil,
        widthWeight: Double = 1.0
    ) {
        self.id = id
        self.action = action
        self.label = label
        self.accessibilityLabel = accessibilityLabel ?? label
        self.widthWeight = widthWeight
    }
}

public struct KeyboardLayoutSpec: Sendable, Equatable {
    public let id: LayoutId
    public let rows: [[KeySpec]]

    public init(id: LayoutId, rows: [[KeySpec]]) {
        self.id = id
        self.rows = rows
    }
}

/// Shift キーの状態 (通常・1文字のみ大文字・CapsLock)。
public enum ShiftMode: Sendable, Equatable {
    case off
    case oneShot
    case capsLock

    public var isUppercase: Bool { self != .off }

    public mutating func tap(isDoubleTap: Bool) {
        if isDoubleTap {
            self = .capsLock
            return
        }
        switch self {
        case .off:
            self = .oneShot
        case .oneShot, .capsLock:
            self = .off
        }
    }

    public mutating func consumeAfterCharacter() {
        if self == .oneShot {
            self = .off
        }
    }
}

/// 本家 Android 版 (Layouts.kt) に準拠したキーボード配列定義。
public enum KeyLayouts {
    public static func layout(
        for id: LayoutId,
        needsGlobeKey: Bool,
        originLetterLayout: LayoutId = .romaji,
        enterLabel: String? = nil,
        includeDismissKey: Bool = false
    ) -> KeyboardLayoutSpec {
        switch id {
        case .romaji:
            return romaji(needsGlobeKey: needsGlobeKey, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue, includeDismissKey: includeDismissKey)
        case .qwerty:
            return qwerty(needsGlobeKey: needsGlobeKey, enterLabel: enterLabel ?? "return", includeDismissKey: includeDismissKey)
        case .symbols:
            return symbols(needsGlobeKey: needsGlobeKey, origin: originLetterLayout, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue, includeDismissKey: includeDismissKey)
        case .symbols2:
            return symbols2(needsGlobeKey: needsGlobeKey, origin: originLetterLayout, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue, includeDismissKey: includeDismissKey)
        }
    }

    public static func backLabel(for target: LayoutId) -> String {
        target.isEnglish ? "ABC" : "あa"
    }

    private static func romajiLetters(_ chars: String, row: Int) -> [KeySpec] {
        chars.enumerated().map { idx, ch in
            let s = String(ch)
            return KeySpec(id: "r\(row)_\(idx)_\(s)", action: .romaji(ch), label: s)
        }
    }

    private static func textKeys(_ chars: String, row: Int) -> [KeySpec] {
        chars.enumerated().map { idx, ch in
            let s = String(ch)
            return KeySpec(id: "t\(row)_\(idx)_\(s)", action: .text(s), label: s)
        }
    }

    private static func appendDismissIfNeeded(_ bottom: inout [KeySpec], include: Bool) {
        if include {
            bottom.append(KeySpec(id: "dismiss", action: .dismissKeyboard, label: "⌨", accessibilityLabel: "キーボードを閉じる", widthWeight: 1.05))
        }
    }

    public static func romaji(needsGlobeKey: Bool, enterLabel: String = "改行", includeDismissKey: Bool = false) -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "sym", action: .switchLayout(.symbols), label: "?123", accessibilityLabel: "数字と記号", widthWeight: 1.35),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.05))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "lang", action: .toggleLanguage, label: "あa", accessibilityLabel: "かな・英字切り替え", widthWeight: 1.15),
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "kuten_comma", action: .text("、"), label: "、", widthWeight: 0.95),
            KeySpec(id: "space", action: .space, label: "空白", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 2.65 : 3.7),
            KeySpec(id: "kuten_period", action: .text("。"), label: "。", widthWeight: 0.95),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.85),
        ])
        appendDismissIfNeeded(&bottom, include: includeDismissKey)

        return KeyboardLayoutSpec(id: .romaji, rows: [
            romajiLetters("qwertyuiop", row: 0),
            romajiLetters("asdfghjkl", row: 1) + [
                KeySpec(id: "prolonged", action: .romaji("-"), label: "ー", accessibilityLabel: "長音"),
            ],
            [KeySpec(id: "shift", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 1.5)]
                + romajiLetters("zxcvbnm", row: 2)
                + [KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.5)],
            bottom,
        ])
    }

    public static func qwerty(needsGlobeKey: Bool, enterLabel: String = "return", includeDismissKey: Bool = false) -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "sym", action: .switchLayout(.symbols), label: "?123", accessibilityLabel: "数字と記号", widthWeight: 1.35),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.05))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "lang", action: .toggleLanguage, label: "あa", accessibilityLabel: "かな・英字切り替え", widthWeight: 1.15),
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "comma", action: .text(","), label: ",", widthWeight: 0.95),
            KeySpec(id: "space", action: .space, label: "space", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 2.65 : 3.7),
            KeySpec(id: "period", action: .text("."), label: ".", widthWeight: 0.95),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.85),
        ])
        appendDismissIfNeeded(&bottom, include: includeDismissKey)

        return KeyboardLayoutSpec(id: .qwerty, rows: [
            textKeys("qwertyuiop", row: 0),
            textKeys("asdfghjkl", row: 1),
            [KeySpec(id: "shift", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 1.5)]
                + textKeys("zxcvbnm", row: 2)
                + [KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.5)],
            bottom,
        ])
    }

    public static func symbols(needsGlobeKey: Bool, origin: LayoutId, enterLabel: String = "改行", includeDismissKey: Bool = false) -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "back", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: 1.8),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.1))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "space", action: .space, label: "空白", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 4.9 : 6.0),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 2.2),
        ])
        appendDismissIfNeeded(&bottom, include: includeDismissKey)

        return KeyboardLayoutSpec(id: .symbols, rows: [
            textKeys("1234567890", row: 0),
            textKeys("-/:@()「」¥&", row: 1),
            [
                KeySpec(id: "sym2", action: .switchLayout(.symbols2), label: "#+=", accessibilityLabel: "記号2ページ", widthWeight: 1.5),
                KeySpec(id: "s_period", action: .text("。"), label: "。", widthWeight: 1.3),
                KeySpec(id: "s_comma", action: .text("、"), label: "、", widthWeight: 1.3),
                KeySpec(id: "s_q", action: .text("?"), label: "?", widthWeight: 1.3),
                KeySpec(id: "s_ex", action: .text("!"), label: "!", widthWeight: 1.3),
                KeySpec(id: "s_kaomoji", action: .text("^^"), label: "^^", widthWeight: 1.5),
                KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.8),
            ],
            bottom,
        ])
    }

    public static func symbols2(needsGlobeKey: Bool, origin: LayoutId, enterLabel: String = "改行", includeDismissKey: Bool = false) -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "back", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: 1.8),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.1))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "space", action: .space, label: "空白", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 4.9 : 6.0),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 2.2),
        ])
        appendDismissIfNeeded(&bottom, include: includeDismissKey)

        return KeyboardLayoutSpec(id: .symbols2, rows: [
            textKeys("[]{}#%^*+=", row: 0),
            textKeys("_\\;|<>\"'$€", row: 1),
            [
                KeySpec(id: "sym1", action: .switchLayout(.symbols), label: "123", accessibilityLabel: "記号1ページ", widthWeight: 1.5),
                KeySpec(id: "s2_period", action: .text("."), label: ".", widthWeight: 1.3),
                KeySpec(id: "s2_comma", action: .text(","), label: ",", widthWeight: 1.3),
                KeySpec(id: "s2_q", action: .text("?"), label: "?", widthWeight: 1.3),
                KeySpec(id: "s2_ex", action: .text("!"), label: "!", widthWeight: 1.3),
                KeySpec(id: "s2_dot", action: .text("•"), label: "•", widthWeight: 1.5),
                KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.8),
            ],
            bottom,
        ])
    }
}
