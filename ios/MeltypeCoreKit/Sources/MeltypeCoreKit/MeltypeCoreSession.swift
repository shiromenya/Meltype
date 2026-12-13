// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import CMeltypeBridge
import Darwin
import Foundation

/// Core の変換スレッドから呼ばれるインプロセス Mozc コールバック型。
public typealias MozcRequestCallback = @convention(c) (UnsafePointer<UInt8>?) -> UnsafeMutablePointer<UInt8>?

/// C のワーカーから通知を受け取るためのグローバル登録口。
private final class ConversionReadyHub: @unchecked Sendable {
    static let shared = ConversionReadyHub()
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    func setHandler(_ next: (@Sendable () -> Void)?) {
        lock.lock()
        handler = next
        lock.unlock()
    }

    func notify() {
        lock.lock()
        let current = handler
        lock.unlock()
        current?()
    }
}

private let cConversionReadyCallback: meltype_ready_callback_t = {
    ConversionReadyHub.shared.notify()
}

/// Mozc がリンクされていない環境 (軽量単体テストやフォールバック確認) 用の最小コールバック。
/// Mozc が無い場合は空応答を返し、Core はかな・英字判定のまま安全に動作する。
private let fallbackMozcCallback: meltype_mozc_callback_t = { requestPtr in
    guard let requestPtr else { return nil }
    let line = String(cString: requestPtr)
    if line.hasPrefix("D\t") {
        return cmeltype_strdup_utf8("OK")
    }
    return cmeltype_strdup_utf8("")
}

/// Swift 6 厳密並行性チェックに適合させるためのプロセス全体初期化状態ホルダー。
private final class ProcessRuntimeState: @unchecked Sendable {
    private let lock = NSLock()
    private var runtimeInitialized = false
    private var configuredDataDirectory: String?

    var isInitialized: Bool {
        lock.lock()
        defer { lock.unlock() }
        return runtimeInitialized
    }

    func initializeIfNeeded(
        dataDirectoryURL: URL,
        explicitLibraryPath: String?,
        mozcCallback: meltype_mozc_callback_t?,
        resolveLinkedMozc: () -> meltype_mozc_callback_t?
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if runtimeInitialized {
            return true
        }

        try? FileManager.default.createDirectory(at: dataDirectoryURL, withIntermediateDirectories: true)
        if configuredDataDirectory == nil {
            setenv("MELTYPE_DATA_DIR", dataDirectoryURL.path, 1)
            // Keyboard Extension のメモリ上限 (60〜70MB) に収めるため、Workstation GC・省メモリ優先 (9)・40MB ヒープ上限を既定にする
            setenv("DOTNET_GCServer", "0", 0)
            setenv("DOTNET_GCConserveMemory", "9", 0)
            setenv("DOTNET_GCHeapHardLimit", "0x2800000", 0)
            configuredDataDirectory = dataDirectoryURL.path
        }

        let resolvedPath = explicitLibraryPath ?? Self.resolveBundledFrameworkPath()
        let loaded: Bool
        if let resolvedPath {
            loaded = resolvedPath.withCString { cmeltype_load($0) }
        } else {
            loaded = cmeltype_load(nil)
        }
        guard loaded else { return false }

        let cb = mozcCallback ?? resolveLinkedMozc() ?? fallbackMozcCallback
        guard cmeltype_inprocess_init(cb) != 0 else {
            return false
        }
        cmeltype_set_conversion_ready(cConversionReadyCallback)
        runtimeInitialized = true
        return true
    }

    /// LC_RPATH の有無に左右されないよう、コンテナアプリ / App Extension のバンドル構造から
    /// MeltypeNative.framework の実ファイルパスを直接解決する。
    private static func resolveBundledFrameworkPath() -> String? {
        var candidates: [URL] = []
        if let frameworksURL = Bundle.main.privateFrameworksURL {
            candidates.append(frameworksURL.appendingPathComponent("MeltypeNative.framework/MeltypeNative"))
        }
        // App Extension (MeltypeApp.app/PlugIns/MeltypeKeyboard.appex) から親アプリの Frameworks を辿る
        let hostAppURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(hostAppURL.appendingPathComponent("Frameworks/MeltypeNative.framework/MeltypeNative"))

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        return nil
    }
}

/// Meltype.Core (NativeAOT) のプロセス初期化と ImeHost セッションを管理する。
public final class MeltypeCoreSession {
    private static let processState = ProcessRuntimeState()

    private var handle: UnsafeMutableRawPointer?

    public var isAvailable: Bool { handle != nil }

    /// プロセス内で一度だけ MELTYPE_DATA_DIR と Core ランタイムを初期化する。
    public static func initializeProcessIfNeeded(
        dataDirectoryURL: URL,
        explicitLibraryPath: String? = nil,
        mozcCallback: MozcRequestCallback? = nil
    ) -> Bool {
        processState.initializeIfNeeded(
            dataDirectoryURL: dataDirectoryURL,
            explicitLibraryPath: explicitLibraryPath,
            mozcCallback: mozcCallback,
            resolveLinkedMozc: resolveLinkedMozcCallback
        )
    }

    public static func setConversionReadyHandler(_ handler: (@Sendable () -> Void)?) {
        ConversionReadyHub.shared.setHandler(handler)
    }

    public static var lastLoadError: String {
        guard let ptr = cmeltype_last_error() else { return "" }
        return String(cString: ptr)
    }

    public init() {
        if Self.processState.isInitialized {
            self.handle = cmeltype_ime_create()
        }
    }

    deinit {
        if let handle {
            cmeltype_ime_destroy(handle)
        }
    }

    public func handle(eventJSON: String) -> String? {
        guard let handle else { return nil }
        return eventJSON.withCString { cStr in
            let u8Ptr = UnsafeRawPointer(cStr).assumingMemoryBound(to: UInt8.self)
            guard let outPtr = cmeltype_ime_handle(handle, u8Ptr) else { return nil }
            defer { cmeltype_free(outPtr) }
            return String(cString: outPtr)
        }
    }

    /// バイナリ内に Mozc の iOS ブリッジ関数 (meltype_mozc_ios_request) がリンクされていれば解決する。
    private static func resolveLinkedMozcCallback() -> meltype_mozc_callback_t? {
        guard let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2),
              let sym = dlsym(rtldDefault, "meltype_mozc_ios_request") else {
            return nil
        }
        return unsafeBitCast(sym, to: meltype_mozc_callback_t.self)
    }
}
