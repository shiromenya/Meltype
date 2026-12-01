// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors
//
// macOS 上の自前ビルド実行ファイルから NativeAOT の MeltypeNative.dylib を dlopen し、
// Swift <-> C ABI <-> Meltype.Core の結合動作を検証するスモークランナー。
// (Apple 署名の swiftpm-testing-helper プロセスは Library Validation により未公証 dylib の dlopen を拒否するため独立バイナリで実行する)

import Foundation
import MeltypeCoreKit

@MainActor
private final class SmokeTextProxy: TextDocumentProxyControlling {
    var before: String = ""
    var after: String = ""
    var marked: String?
    var markedSelectedRange: NSRange = NSRange(location: 0, length: 0)
    var selection: String?

    var documentContextBeforeInput: String? {
        if let marked { return before + marked }
        return before
    }
    var documentContextAfterInput: String? { after }
    var selectedText: String? { selection }

    func insertText(_ text: String) { before += text }
    func deleteBackward() { if !before.isEmpty { before.removeLast() } }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {
        marked = markedText.isEmpty ? nil : markedText
        markedSelectedRange = selectedRange
    }
    func unmarkText() {
        if let marked {
            before += marked
            self.marked = nil
        }
        markedSelectedRange = NSRange(location: 0, length: 0)
    }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
}

@main
struct MeltypeCoreSmokeRunner {
    @MainActor
    static func main() throws {
        guard let libPath = ProcessInfo.processInfo.environment["MELTYPE_NATIVE_LIB"],
              !libPath.isEmpty else {
            fputs("MELTYPE_NATIVE_LIB is not set\n", stderr)
            Foundation.exit(1)
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meltype-ios-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        guard MeltypeCoreSession.initializeProcessIfNeeded(
            dataDirectoryURL: tempDir,
            explicitLibraryPath: libPath
        ) else {
            fputs("Failed to initialize MeltypeCoreSession: \(MeltypeCoreSession.lastLoadError)\n", stderr)
            Foundation.exit(1)
        }

        let session = MeltypeCoreSession()
        guard session.isAvailable else {
            fputs("MeltypeCoreSession handle is unavailable\n", stderr)
            Foundation.exit(1)
        }

        let proxy = SmokeTextProxy()
        let adapter = CoreInputAdapter()
        // nn -> ん, ni -> に なので「こんにちは」は konnnichiha
        for scalar in "konnnichiha".unicodeScalars {
            let facts = adapter.fieldFacts(from: proxy)
            let event = ImeEventFactory.characterKey(scalar, shift: false, field: facts)
            guard let reply = session.handle(eventJSON: event) else {
                fputs("handle() returned nil\n", stderr)
                Foundation.exit(1)
            }
            try adapter.apply(json: reply, to: proxy)
        }

        guard proxy.marked == "こんにちは" else {
            fputs("Unexpected marked text: \(String(describing: proxy.marked))\n", stderr)
            Foundation.exit(1)
        }

        let dict = UserDictionaryClient(dataDirectoryURL: tempDir)
        let hiragana = dict.toHiragana("nihongo")
        guard hiragana == "にほんご" else {
            fputs("Unexpected typed reading: \(hiragana)\n", stderr)
            Foundation.exit(1)
        }

        let addRes = dict.add(reading: "nihongo", word: "日本語")
        guard addRes.error == nil,
              addRes.words?.contains(where: { $0.reading == "にほんご" && $0.word == "日本語" }) == true else {
            fputs("User dictionary add failed: \(String(describing: addRes.error))\n", stderr)
            Foundation.exit(1)
        }

        print("MeltypeCoreSmokeRunner passed (marked='\(proxy.marked ?? "")', userdict=\(addRes.words?.count ?? 0) words)")
    }
}
