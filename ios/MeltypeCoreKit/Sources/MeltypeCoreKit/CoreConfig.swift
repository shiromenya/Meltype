// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation

/// Meltype.Core の config.json を安全に読み書きする (Android 版 CoreConfig と同じ設計)。
/// Core が知らないトップレベル項目を書くと config.json.broken に退避されて既定値へ戻るため、
/// Core が定義している項目 (LiveConversion / SpaceWidth) のみを書き換える。
public final class CoreConfig: @unchecked Sendable {
    public static let appGroupIdentifier = "group.app.meltype.keyboard"
    public static let schemaFileName = "config.schema.json"

    public static let liveConversionKey = "LiveConversion"
    public static let spaceWidthKey = "SpaceWidth"
    public static let spaceWidthStandard = "Standard"
    public static let spaceWidthFull = "FullWidth"

    public static let hapticsDefaultsKey = "ios.hapticsEnabled"
    public static let keyboardHeightScaleDefaultsKey = "ios.keyboardHeightScale"
    public static let minKeyboardHeightScale: Double = 0.80
    public static let maxKeyboardHeightScale: Double = 1.35
    public static let defaultKeyboardHeightScale: Double = 1.0

    public let directoryURL: URL
    public var fileURL: URL { directoryURL.appendingPathComponent("config.json") }
    private let lock = NSLock()

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    /// フルアクセス状態に応じて App Groups またはアプリの Application Support 内の Meltype データフォルダを返す。
    public static func resolveDataDirectory(hasFullAccess: Bool = true) -> URL {
        if hasFullAccess,
           let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return groupURL.appendingPathComponent("Meltype", isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("Meltype", isDirectory: true)
    }

    public var liveConversion: Bool {
        get { boolean(forKey: Self.liveConversionKey) ?? true }
        set { _ = set(newValue, forKey: Self.liveConversionKey) }
    }

    public var fullWidthSpace: Bool {
        get { string(forKey: Self.spaceWidthKey) == Self.spaceWidthFull }
        set { _ = set(newValue ? Self.spaceWidthFull : Self.spaceWidthStandard, forKey: Self.spaceWidthKey) }
    }

    public static var hapticsEnabled: Bool {
        get {
            let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
            if defaults.object(forKey: hapticsDefaultsKey) == nil { return true }
            return defaults.bool(forKey: hapticsDefaultsKey)
        }
        set {
            let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
            defaults.set(newValue, forKey: hapticsDefaultsKey)
        }
    }

    public static func clampKeyboardHeightScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return defaultKeyboardHeightScale }
        return min(maxKeyboardHeightScale, max(minKeyboardHeightScale, scale))
    }

    public static var keyboardHeightScale: Double {
        get {
            let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
            guard defaults.object(forKey: keyboardHeightScaleDefaultsKey) != nil else {
                return defaultKeyboardHeightScale
            }
            return clampKeyboardHeightScale(defaults.double(forKey: keyboardHeightScaleDefaultsKey))
        }
        set {
            let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
            defaults.set(clampKeyboardHeightScale(newValue), forKey: keyboardHeightScaleDefaultsKey)
        }
    }

    /// 画面幅・端末種別とユーザー設定の倍率から、キーボード全体の推奨高さ (pt、整数丸め) を計算する。
    public static func preferredKeyboardHeight(
        width: Double,
        isPadFullWidth: Bool,
        scale: Double = keyboardHeightScale
    ) -> Double {
        let base: Double
        if isPadFullWidth {
            // iPad 純正キーボード準拠: 横向き (>= 900pt) 420pt / 縦向き 368pt
            base = width >= 900 ? 420 : 368
        } else if width >= 500 {
            // iPhone 横向き・ワイド表示 (>= 500pt)
            base = 216
        } else {
            // iPhone 縦向き・iPad フローティング (< 500pt)
            base = 278
        }
        return (base * clampKeyboardHeightScale(scale)).rounded()
    }

    public func boolean(forKey key: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return readDictionary()?[key] as? Bool
    }

    public func string(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return readDictionary()?[key] as? String
    }

    @discardableResult
    public func set(_ value: Any, forKey key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        var dict: [String: Any]
        if FileManager.default.fileExists(atPath: fileURL.path) {
            guard let existing = readDictionary() else { return false }
            dict = existing
        } else {
            dict = makeInitialConfig()
        }
        dict[key] = value

        guard let data = try? JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys]
        ), var text = String(data: data, encoding: .utf8) else {
            return false
        }
        text.append("\n")
        return writeAtomically(text)
    }

    private func readDictionary() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private func makeInitialConfig() -> [String: Any] {
        var dict: [String: Any] = ["$schema": "./\(Self.schemaFileName)"]
        if let version = readSchemaDefaultVersion() {
            dict["SettingsVersion"] = version
        }
        return dict
    }

    private func readSchemaDefaultVersion() -> Int? {
        let schemaURL = directoryURL.appendingPathComponent(Self.schemaFileName)
        guard let data = try? Data(contentsOf: schemaURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["properties"] as? [String: Any],
              let ver = props["SettingsVersion"] as? [String: Any],
              let def = ver["default"] as? Int else {
            return nil
        }
        return def
    }

    private func writeAtomically(_ text: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let tempURL = directoryURL.appendingPathComponent("config.json.\(UUID().uuidString).tmp")
            try text.write(to: tempURL, atomically: false, encoding: .utf8)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: fileURL)
            }
            return true
        } catch {
            return false
        }
    }
}
