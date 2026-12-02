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
    /// iPad 純正キーボード風のキー上部サブラベル (下フリックで入力)。
    public let secondaryLabel: String?
    public let accessibilityLabel: String
    public let widthWeight: Double

    public init(
        id: String,
        action: KeyAction,
        label: String,
        secondaryLabel: String? = nil,
        accessibilityLabel: String? = nil,
        widthWeight: Double = 1.0
    ) {
        self.id = id
        self.action = action
        self.label = label
        self.secondaryLabel = secondaryLabel
        self.accessibilityLabel = accessibilityLabel ?? label
        self.widthWeight = widthWeight
    }
}

public struct KeyRowSpec: Sendable, Equatable {
    public let leadingIndentWeight: Double
    public let trailingIndentWeight: Double
    public let keys: [KeySpec]

    public init(leadingIndentWeight: Double = 0.0, trailingIndentWeight: Double = 0.0, keys: [KeySpec]) {
        self.leadingIndentWeight = leadingIndentWeight
        self.trailingIndentWeight = trailingIndentWeight
        self.keys = keys
    }
}

public struct KeyboardLayoutSpec: Sendable, Equatable {
    public let id: LayoutId
    public let rowSpecs: [KeyRowSpec]
    public let isPadStyle: Bool

    public var rows: [[KeySpec]] { rowSpecs.map(\.keys) }

    public init(id: LayoutId, rows: [[KeySpec]], isPadStyle: Bool = false) {
        self.id = id
        self.rowSpecs = rows.map { KeyRowSpec(keys: $0) }
        self.isPadStyle = isPadStyle
    }

    public init(id: LayoutId, rowSpecs: [KeyRowSpec], isPadStyle: Bool = false) {
        self.id = id
        self.rowSpecs = rowSpecs
        self.isPadStyle = isPadStyle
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

/// キーボード配列定義 (iPhone コンパクト配列 / iPad 純正準拠配列)。
public enum KeyLayouts {
    public static func layout(
        for id: LayoutId,
        needsGlobeKey: Bool,
        originLetterLayout: LayoutId = .romaji,
        enterLabel: String? = nil,
        includeDismissKey: Bool = false
    ) -> KeyboardLayoutSpec {
        if includeDismissKey {
            return padLayout(
                for: id,
                needsGlobeKey: needsGlobeKey,
                originLetterLayout: originLetterLayout,
                enterLabel: enterLabel
            )
        }
        switch id {
        case .romaji:
            return romaji(needsGlobeKey: needsGlobeKey, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue)
        case .qwerty:
            return qwerty(needsGlobeKey: needsGlobeKey, enterLabel: enterLabel ?? "return")
        case .symbols:
            return symbols(needsGlobeKey: needsGlobeKey, origin: originLetterLayout, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue)
        case .symbols2:
            return symbols2(needsGlobeKey: needsGlobeKey, origin: originLetterLayout, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue)
        }
    }

    public static func backLabel(for target: LayoutId) -> String {
        target.isEnglish ? "abc" : "あa"
    }

    // MARK: - iPad 純正準拠レイアウト

    private static func padLayout(
        for id: LayoutId,
        needsGlobeKey: Bool,
        originLetterLayout: LayoutId,
        enterLabel: String?
    ) -> KeyboardLayoutSpec {
        switch id {
        case .romaji:
            return romajiPad(needsGlobeKey: needsGlobeKey, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue)
        case .qwerty:
            return qwertyPad(needsGlobeKey: needsGlobeKey, enterLabel: enterLabel ?? "return")
        case .symbols:
            return symbolsPad(needsGlobeKey: needsGlobeKey, origin: originLetterLayout, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue)
        case .symbols2:
            return symbols2Pad(needsGlobeKey: needsGlobeKey, origin: originLetterLayout, enterLabel: enterLabel ?? ReturnKeyLabel.newline.rawValue)
        }
    }

    private static func padRomajiKeys(_ pairs: [(Character, String?)], row: Int) -> [KeySpec] {
        pairs.enumerated().map { idx, pair in
            let s = String(pair.0)
            return KeySpec(id: "pr\(row)_\(idx)_\(s)", action: .romaji(pair.0), label: s, secondaryLabel: pair.1)
        }
    }

    private static func padTextKeys(_ pairs: [(String, String?)], row: Int) -> [KeySpec] {
        pairs.enumerated().map { idx, pair in
            KeySpec(id: "pt\(row)_\(idx)_\(pair.0)", action: .text(pair.0), label: pair.0, secondaryLabel: pair.1)
        }
    }

    public static func romajiPad(needsGlobeKey: Bool, enterLabel: String = "改行") -> KeyboardLayoutSpec {
        let row0 = [
            KeySpec(id: "tab", action: .text("\t"), label: "⇥", accessibilityLabel: "タブ", widthWeight: 1.2),
        ] + padRomajiKeys([
            ("q", "1"), ("w", "2"), ("e", "3"), ("r", "4"), ("t", "5"),
            ("y", "6"), ("u", "7"), ("i", "8"), ("o", "9"), ("p", "0"),
        ], row: 0) + [
            KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.3),
        ]

        let row1 = [
            KeySpec(id: "lang", action: .toggleLanguage, label: "abc", accessibilityLabel: "かな・英字切り替え", widthWeight: 1.55),
        ] + padRomajiKeys([
            ("a", "@"), ("s", "#"), ("d", "¥"), ("f", "-"), ("g", "*"),
            ("h", "("), ("j", ")"), ("k", "「"), ("l", "」"),
        ], row: 1) + [
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.95),
        ]

        let row2 = [
            KeySpec(id: "shift", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 2.1),
        ] + padRomajiKeys([
            ("z", "^^"), ("x", "%"), ("c", "~"), ("v", "…"), ("b", "/"), ("n", ";"), ("m", ":"),
        ], row: 2) + [
            KeySpec(id: "kuten_comma", action: .text("、"), label: "、", secondaryLabel: "!", widthWeight: 1.0),
            KeySpec(id: "kuten_period", action: .text("。"), label: "。", secondaryLabel: "?", widthWeight: 1.0),
            KeySpec(id: "prolonged", action: .romaji("-"), label: "ー", accessibilityLabel: "長音", widthWeight: 1.4),
        ]

        var bottom: [KeySpec] = []
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "sym", action: .switchLayout(.symbols), label: ".?123", accessibilityLabel: "数字と記号", widthWeight: needsGlobeKey ? 1.0 : 1.2),
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "space", action: .space, label: "あ", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 6.7 : 7.5),
            KeySpec(id: "sym_r", action: .switchLayout(.symbols), label: ".?123", accessibilityLabel: "数字と記号", widthWeight: 1.45),
            KeySpec(id: "dismiss", action: .dismissKeyboard, label: "⌨", accessibilityLabel: "キーボードを閉じる", widthWeight: 1.35),
        ])

        return KeyboardLayoutSpec(
            id: .romaji,
            rowSpecs: [
                KeyRowSpec(keys: row0),
                KeyRowSpec(keys: row1),
                KeyRowSpec(keys: row2),
                KeyRowSpec(keys: bottom),
            ],
            isPadStyle: true
        )
    }

    public static func qwertyPad(needsGlobeKey: Bool, enterLabel: String = "return") -> KeyboardLayoutSpec {
        let row0 = [
            KeySpec(id: "tab", action: .text("\t"), label: "⇥", accessibilityLabel: "タブ", widthWeight: 1.2),
        ] + padTextKeys([
            ("q", "1"), ("w", "2"), ("e", "3"), ("r", "4"), ("t", "5"),
            ("y", "6"), ("u", "7"), ("i", "8"), ("o", "9"), ("p", "0"),
        ], row: 0) + [
            KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.3),
        ]

        let row1 = [
            KeySpec(id: "lang", action: .toggleLanguage, label: "あa", accessibilityLabel: "かな・英字切り替え", widthWeight: 1.55),
        ] + padTextKeys([
            ("a", "@"), ("s", "#"), ("d", "$"), ("f", "&"), ("g", "*"),
            ("h", "("), ("j", ")"), ("k", "'"), ("l", "\""),
        ], row: 1) + [
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.95),
        ]

        let row2 = [
            KeySpec(id: "shift", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 2.1),
        ] + padTextKeys([
            ("z", "%"), ("x", "-"), ("c", "+"), ("v", "="), ("b", "/"), ("n", ";"), ("m", ":"),
        ], row: 2) + [
            KeySpec(id: "comma", action: .text(","), label: ",", secondaryLabel: "!", widthWeight: 1.0),
            KeySpec(id: "period", action: .text("."), label: ".", secondaryLabel: "?", widthWeight: 1.0),
            KeySpec(id: "shift_r", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 1.4),
        ]

        var bottom: [KeySpec] = []
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "sym", action: .switchLayout(.symbols), label: ".?123", accessibilityLabel: "数字と記号", widthWeight: needsGlobeKey ? 1.0 : 1.2),
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "space", action: .space, label: "A", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 6.7 : 7.5),
            KeySpec(id: "sym_r", action: .switchLayout(.symbols), label: ".?123", accessibilityLabel: "数字と記号", widthWeight: 1.45),
            KeySpec(id: "dismiss", action: .dismissKeyboard, label: "⌨", accessibilityLabel: "キーボードを閉じる", widthWeight: 1.35),
        ])

        return KeyboardLayoutSpec(
            id: .qwerty,
            rowSpecs: [
                KeyRowSpec(keys: row0),
                KeyRowSpec(keys: row1),
                KeyRowSpec(keys: row2),
                KeyRowSpec(keys: bottom),
            ],
            isPadStyle: true
        )
    }

    public static func symbolsPad(needsGlobeKey: Bool, origin: LayoutId, enterLabel: String = "改行") -> KeyboardLayoutSpec {
        let row0 = [
            KeySpec(id: "tab", action: .text("\t"), label: "⇥", accessibilityLabel: "タブ", widthWeight: 1.2),
        ] + textKeys("1234567890", row: 0) + [
            KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.3),
        ]
        let row1 = [
            KeySpec(id: "back_l", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: 1.55),
        ] + textKeys("-/:@()「」¥", row: 1) + [
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.95),
        ]
        let row2 = [
            KeySpec(id: "sym2", action: .switchLayout(.symbols2), label: "#+=", accessibilityLabel: "記号2ページ", widthWeight: 2.1),
        ] + textKeys("。、?!&_'\"~", row: 2) + [
            KeySpec(id: "s_kaomoji", action: .text("^^"), label: "^^", widthWeight: 1.4),
        ]
        var bottom: [KeySpec] = []
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "back", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: needsGlobeKey ? 1.0 : 1.2),
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "space", action: .space, label: origin.isEnglish ? "A" : "あ", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 6.7 : 7.5),
            KeySpec(id: "sym2_r", action: .switchLayout(.symbols2), label: "#+=", accessibilityLabel: "記号2ページ", widthWeight: 1.45),
            KeySpec(id: "dismiss", action: .dismissKeyboard, label: "⌨", accessibilityLabel: "キーボードを閉じる", widthWeight: 1.35),
        ])

        return KeyboardLayoutSpec(
            id: .symbols,
            rowSpecs: [
                KeyRowSpec(keys: row0),
                KeyRowSpec(keys: row1),
                KeyRowSpec(keys: row2),
                KeyRowSpec(keys: bottom),
            ],
            isPadStyle: true
        )
    }

    public static func symbols2Pad(needsGlobeKey: Bool, origin: LayoutId, enterLabel: String = "改行") -> KeyboardLayoutSpec {
        let row0 = [
            KeySpec(id: "tab", action: .text("\t"), label: "⇥", accessibilityLabel: "タブ", widthWeight: 1.2),
        ] + textKeys("[]{}#%^*+=", row: 0) + [
            KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.3),
        ]
        let row1 = [
            KeySpec(id: "back_l", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: 1.55),
        ] + textKeys("_\\;|<>~•€", row: 1) + [
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.95),
        ]
        let row2 = [
            KeySpec(id: "sym1", action: .switchLayout(.symbols), label: "123", accessibilityLabel: "記号1ページ", widthWeight: 2.1),
        ] + textKeys(".,?!$£§`^", row: 2) + [
            KeySpec(id: "s2_wave", action: .text("〜"), label: "〜", widthWeight: 1.4),
        ]
        var bottom: [KeySpec] = []
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "back", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: needsGlobeKey ? 1.0 : 1.2),
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "space", action: .space, label: origin.isEnglish ? "A" : "あ", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 6.7 : 7.5),
            KeySpec(id: "sym1_r", action: .switchLayout(.symbols), label: "123", accessibilityLabel: "記号1ページ", widthWeight: 1.45),
            KeySpec(id: "dismiss", action: .dismissKeyboard, label: "⌨", accessibilityLabel: "キーボードを閉じる", widthWeight: 1.35),
        ])

        return KeyboardLayoutSpec(
            id: .symbols2,
            rowSpecs: [
                KeyRowSpec(keys: row0),
                KeyRowSpec(keys: row1),
                KeyRowSpec(keys: row2),
                KeyRowSpec(keys: bottom),
            ],
            isPadStyle: true
        )
    }

    // MARK: - iPhone / フローティング用コンパクトレイアウト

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

    public static func romaji(needsGlobeKey: Bool, enterLabel: String = "改行") -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "sym", action: .switchLayout(.symbols), label: "123", accessibilityLabel: "数字と記号", widthWeight: 1.25),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "lang", action: .toggleLanguage, label: "abc", accessibilityLabel: "かな・英字切り替え", widthWeight: 1.15),
            KeySpec(id: "kuten_comma", action: .text("、"), label: "、", widthWeight: 0.9),
            KeySpec(id: "space", action: .space, label: "空白", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 2.85 : 3.85),
            KeySpec(id: "kuten_period", action: .text("。"), label: "。", widthWeight: 0.9),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.95),
        ])

        return KeyboardLayoutSpec(id: .romaji, rows: [
            romajiLetters("qwertyuiop", row: 0),
            romajiLetters("asdfghjkl", row: 1) + [
                KeySpec(id: "prolonged", action: .romaji("-"), label: "ー", accessibilityLabel: "長音"),
            ],
            [KeySpec(id: "shift", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 1.35)]
                + romajiLetters("zxcvbnm", row: 2)
                + [KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.65)],
            bottom,
        ])
    }

    public static func qwerty(needsGlobeKey: Bool, enterLabel: String = "return") -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "sym", action: .switchLayout(.symbols), label: "123", accessibilityLabel: "数字と記号", widthWeight: 1.25),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "lang", action: .toggleLanguage, label: "あa", accessibilityLabel: "かな・英字切り替え", widthWeight: 1.15),
            KeySpec(id: "comma", action: .text(","), label: ",", widthWeight: 0.9),
            KeySpec(id: "space", action: .space, label: "space", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 2.85 : 3.85),
            KeySpec(id: "period", action: .text("."), label: ".", widthWeight: 0.9),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 1.95),
        ])

        return KeyboardLayoutSpec(id: .qwerty, rowSpecs: [
            KeyRowSpec(keys: textKeys("qwertyuiop", row: 0)),
            KeyRowSpec(leadingIndentWeight: 0.5, trailingIndentWeight: 0.5, keys: textKeys("asdfghjkl", row: 1)),
            KeyRowSpec(keys:
                [KeySpec(id: "shift", action: .shift, label: "⇧", accessibilityLabel: "シフト", widthWeight: 1.35)]
                    + textKeys("zxcvbnm", row: 2)
                    + [KeySpec(id: "del", action: .delete, label: "⌫", accessibilityLabel: "削除", widthWeight: 1.65)]
            ),
            KeyRowSpec(keys: bottom),
        ])
    }

    public static func symbols(needsGlobeKey: Bool, origin: LayoutId, enterLabel: String = "改行") -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "back", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: 1.5),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "space", action: .space, label: "空白", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 4.3 : 5.3),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 2.2),
        ])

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

    public static func symbols2(needsGlobeKey: Bool, origin: LayoutId, enterLabel: String = "改行") -> KeyboardLayoutSpec {
        var bottom: [KeySpec] = [
            KeySpec(id: "back", action: .backToLetters, label: backLabel(for: origin), accessibilityLabel: "文字配列に戻る", widthWeight: 1.5),
        ]
        if needsGlobeKey {
            bottom.append(KeySpec(id: "globe", action: .nextInputMode, label: "🌐", accessibilityLabel: "次のキーボード", widthWeight: 1.0))
        }
        bottom.append(contentsOf: [
            KeySpec(id: "emoji", action: .emoji, label: "😊", accessibilityLabel: "絵文字", widthWeight: 1.0),
            KeySpec(id: "space", action: .space, label: "空白", accessibilityLabel: "空白", widthWeight: needsGlobeKey ? 4.3 : 5.3),
            KeySpec(id: "enter", action: .enter, label: enterLabel, accessibilityLabel: enterLabel, widthWeight: 2.2),
        ])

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
