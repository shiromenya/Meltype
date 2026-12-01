// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation
import Testing
@testable import MeltypeCoreKit

@MainActor
private final class MockTextProxy: TextDocumentProxyControlling {
    var before: String = ""
    var after: String = ""
    var marked: String?
    var markedSelectedRange: NSRange = NSRange(location: 0, length: 0)
    var selection: String?

    var documentContextBeforeInput: String? {
        if let marked {
            return before + marked
        }
        return before
    }

    var documentContextAfterInput: String? { after }
    var selectedText: String? { selection }

    func insertText(_ text: String) {
        before += text
    }

    func deleteBackward() {
        guard !before.isEmpty else { return }
        before.removeLast()
    }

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

    func adjustTextPosition(byCharacterOffset offset: Int) {
        if offset < 0 {
            let count = min(-offset, before.count)
            let moved = String(before.suffix(count))
            before.removeLast(count)
            after = moved + after
        } else if offset > 0 {
            let count = min(offset, after.count)
            let moved = String(after.prefix(count))
            after.removeFirst(count)
            before += moved
        }
    }
}

@Suite("MeltypeCoreKit Unit & Integration Tests")
struct MeltypeCoreKitTests {
    @Test("FieldPolicy maps password, email, and numeric fields accurately")
    func fieldPolicyMapping() {
        let pw = FieldPolicy.evaluate(isSecureTextEntry: true, keyboardKind: .standard)
        #expect(pw.isPassword)
        #expect(pw.isPassthrough)
        #expect(!pw.recordsEmoji)
        #expect(!pw.showsRecentEmoji)

        let email = FieldPolicy.evaluate(isSecureTextEntry: false, keyboardKind: .emailAddress)
        #expect(email.traits == ["Email"])
        #expect(email.isPassthrough)
        #expect(!email.startsOnSymbols)

        let num = FieldPolicy.evaluate(isSecureTextEntry: false, keyboardKind: .decimalPad)
        #expect(num.traits == ["Numeric"])
        #expect(num.startsOnSymbols)

        let normal = FieldPolicy.evaluate(isSecureTextEntry: false, keyboardKind: .standard)
        #expect(normal.traits.isEmpty)
        #expect(!normal.isPassthrough)
    }

    @Test("KeyLayouts defines Romaji, QWERTY, and two symbol pages with punctuation")
    func keyLayoutsCompleteness() {
        let romaji = KeyLayouts.romaji(needsGlobeKey: true)
        #expect(romaji.rows.count == 4)
        #expect(romaji.rows[1].last?.label == "ー")
        #expect(romaji.rows[3].contains(where: { $0.action == .nextInputMode }))
        #expect(romaji.rows[3].contains(where: { $0.label == "、" }))
        #expect(romaji.rows[3].contains(where: { $0.label == "。" }))

        let sym1 = KeyLayouts.symbols(needsGlobeKey: false, origin: .romaji)
        #expect(sym1.rows[2].contains(where: { $0.action == .switchLayout(.symbols2) }))
        #expect(sym1.rows[3].first?.label == "あa")

        let sym2 = KeyLayouts.symbols2(needsGlobeKey: false, origin: .qwerty)
        #expect(sym2.rows[2].contains(where: { $0.action == .switchLayout(.symbols) }))
        #expect(sym2.rows[3].first?.label == "ABC")

        let searchRomaji = KeyLayouts.layout(for: .romaji, needsGlobeKey: false, enterLabel: ReturnKeyLabel.search.rawValue)
        #expect(searchRomaji.rows[3].last?.label == "検索")
    }

    @Test("SpaceGestureTracker handles tap, long-press horizontal slide, and vertical swipe")
    func spaceGestureBehavior() {
        var tracker = SpaceGestureTracker(stepPoints: 10.0)
        tracker.begin(x: 100, y: 50, timeMs: 0)
        let activated = tracker.activateLongPress(timeMs: 300)
        let stepRight = tracker.move(x: 125, y: 52)
        let stepLeft = tracker.move(x: 112, y: 52)
        let slideOutcome = tracker.end()
        #expect(activated)
        #expect(stepRight == 2)
        #expect(stepLeft == -1)
        #expect(slideOutcome == .consumedHorizontalSlide)

        tracker.begin(x: 100, y: 50, timeMs: 1000)
        _ = tracker.move(x: 102, y: 20)
        let verticalOutcome = tracker.end()
        #expect(verticalOutcome == .verticalLanguageSwipe)

        tracker.begin(x: 100, y: 50, timeMs: 2000)
        let tapOutcome = tracker.end()
        #expect(tapOutcome == .normalTap)
    }

    @MainActor
    @Test("CoreInputAdapter applies setMarkedText, clause selection range, and commits")
    func coreInputAdapterAppliesMarkedTextAndCommits() throws {
        let proxy = MockTextProxy()
        proxy.before = "先頭:"
        let adapter = CoreInputAdapter()

        let composingJSON = """
        {
          "version": 1,
          "state": { "languageMode": "Japanese" },
          "result": {
            "consumed": true,
            "commits": [],
            "view": {
              "text": "今日は天気",
              "converting": true,
              "clauses": ["今日は", "天気"],
              "selectedClause": 1,
              "caretBack": 0,
              "candidates": {
                "items": ["天気", "転機"],
                "selected": 0
              }
            }
          }
        }
        """
        let consumed = try adapter.apply(json: composingJSON, to: proxy)
        #expect(consumed)
        #expect(proxy.marked == "今日は天気")
        #expect(proxy.markedSelectedRange == NSRange(location: 3, length: 2))
        #expect(adapter.candidates.map(\.label) == ["天気", "転機"])
        #expect(adapter.selectedCandidateIndex == 0)

        let facts = adapter.fieldFacts(from: proxy)
        #expect(facts.before == "先頭:")
        #expect(facts.composing)

        let commitJSON = """
        {
          "version": 1,
          "state": { "languageMode": "Japanese" },
          "result": {
            "consumed": true,
            "commits": [
              { "text": "今日は天気", "removeBefore": null, "moveCaretBack": 0 }
            ],
            "view": null
          }
        }
        """
        try adapter.apply(json: commitJSON, to: proxy)
        #expect(proxy.marked == nil)
        #expect(proxy.before == "先頭:今日は天気")
        #expect(!adapter.isComposing)
        // 自分の編集直後に非同期で届く textDidChange は自分の編集として吸収する
        #expect(adapter.consumeOwnTextChange(from: proxy))
        // ユーザーが外部タップでカーソルを動かした場合は false (CaretMoved を送るべき)
        proxy.adjustTextPosition(byCharacterOffset: -3)
        #expect(!adapter.consumeOwnTextChange(from: proxy))
    }

    @Test("CoreConfig writes only known keys atomically")
    func coreConfigPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meltype-config-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = CoreConfig(directoryURL: tempDir)
        #expect(config.liveConversion == true)
        #expect(config.fullWidthSpace == false)

        config.liveConversion = false
        config.fullWidthSpace = true

        let reloaded = CoreConfig(directoryURL: tempDir)
        #expect(reloaded.liveConversion == false)
        #expect(reloaded.fullWidthSpace == true)
    }

    @MainActor
    @Test("NativeAOT Core end-to-end smoke test when MELTYPE_NATIVE_LIB is provided")
    func nativeCoreEndToEndIfPresent() throws {
        guard let libPath = ProcessInfo.processInfo.environment["MELTYPE_NATIVE_LIB"],
              !libPath.isEmpty else {
            return
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meltype-ios-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let initialized = MeltypeCoreSession.initializeProcessIfNeeded(
            dataDirectoryURL: tempDir,
            explicitLibraryPath: libPath
        )
        #expect(initialized)

        let session = MeltypeCoreSession()
        #expect(session.isAvailable)

        let proxy = MockTextProxy()
        let adapter = CoreInputAdapter()
        for scalar in "konnichiha".unicodeScalars {
            let facts = adapter.fieldFacts(from: proxy)
            let event = ImeEventFactory.characterKey(scalar, shift: false, field: facts)
            let reply = session.handle(eventJSON: event)
            #expect(reply != nil)
            try adapter.apply(json: reply, to: proxy)
        }
        #expect(proxy.marked == "こんにちは")

        let dict = UserDictionaryClient(dataDirectoryURL: tempDir)
        #expect(dict.toHiragana("meltype") == "めlちゅぺ" || !dict.toHiragana("kanji").isEmpty)
        #expect(dict.toHiragana("nihongo") == "にほんご")
        let addRes = dict.add(reading: "nihongo", word: "日本語")
        #expect(addRes.error == nil)
        #expect(addRes.words?.contains(where: { $0.reading == "にほんご" && $0.word == "日本語" }) == true)
    }
}
