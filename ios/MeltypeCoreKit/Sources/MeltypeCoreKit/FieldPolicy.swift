// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation

/// iOS の UIKeyboardType をプラットフォーム非依存で表す列挙型。
public enum InputKeyboardKind: Sendable, Equatable {
    case standard
    case asciiCapable
    case emailAddress
    case url
    case numberPad
    case phonePad
    case decimalPad
    case asciiCapableNumberPad
    case webSearch
}

/// 確定キーの表示種別。
public enum ReturnKeyLabel: String, Sendable, Equatable {
    case newline = "改行"
    case search = "検索"
    case send = "送信"
    case go = "開く"
    case next = "次へ"
    case done = "完了"
    case execute = "実行"
}

/// 入力欄の種類から Core に伝える ImeTrait と初期レイアウト方針を決める (Android 版 FieldPolicy と同等)。
public struct FieldPolicy: Sendable, Equatable {
    public static let passwordTrait = "Password"
    public static let emailTrait = "Email"
    public static let numericTrait = "Numeric"
    public static let privateTrait = "Private"

    public let traits: [String]
    public let startsOnSymbols: Bool
    /// URL・ASCII 指定欄のように、受け持ちは維持したまま初期状態を英数 (QWERTY) にする入力欄か。
    public let startsInAlphanumeric: Bool

    public init(traits: [String], startsOnSymbols: Bool, startsInAlphanumeric: Bool = false) {
        self.traits = traits
        self.startsOnSymbols = startsOnSymbols
        self.startsInAlphanumeric = startsInAlphanumeric
    }

    public var isPassword: Bool { traits.contains(Self.passwordTrait) }
    public var isPassthrough: Bool {
        traits.contains(Self.passwordTrait)
            || traits.contains(Self.emailTrait)
            || traits.contains(Self.numericTrait)
    }
    public var recordsEmoji: Bool { !isPassword && !traits.contains(Self.privateTrait) }
    public var showsRecentEmoji: Bool { !isPassword }

    public static func evaluate(
        isSecureTextEntry: Bool,
        keyboardKind: InputKeyboardKind
    ) -> FieldPolicy {
        var traits: [String] = []
        if isSecureTextEntry {
            traits.append(passwordTrait)
        }
        if keyboardKind == .emailAddress {
            traits.append(emailTrait)
        }
        let isNumeric: Bool
        switch keyboardKind {
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            isNumeric = true
            traits.append(numericTrait)
        default:
            isNumeric = false
        }
        let startsInAlphanumeric = keyboardKind == .url || keyboardKind == .asciiCapable
        return FieldPolicy(traits: traits, startsOnSymbols: isNumeric, startsInAlphanumeric: startsInAlphanumeric)
    }
}
