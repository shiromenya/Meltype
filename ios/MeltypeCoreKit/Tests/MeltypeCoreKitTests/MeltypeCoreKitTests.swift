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
    var beforeReadCount: Int = 0
    var afterReadCount: Int = 0
    var selectionReadCount: Int = 0

    var documentContextBeforeInput: String? {
        beforeReadCount += 1
        if let marked {
            return before + marked
        }
        return before
    }

    var documentContextAfterInput: String? {
        afterReadCount += 1
        return after
    }

    var selectedText: String? {
        selectionReadCount += 1
        return selection
    }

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
        #expect(!normal.startsInAlphanumeric)

        let url = FieldPolicy.evaluate(isSecureTextEntry: false, keyboardKind: .url)
        #expect(url.traits.isEmpty)
        #expect(!url.isPassthrough)
        #expect(url.startsInAlphanumeric)

        let ascii = FieldPolicy.evaluate(isSecureTextEntry: false, keyboardKind: .asciiCapable)
        #expect(!ascii.isPassthrough)
        #expect(ascii.startsInAlphanumeric)

        let webSearch = FieldPolicy.evaluate(isSecureTextEntry: false, keyboardKind: .webSearch)
        #expect(!webSearch.startsInAlphanumeric)
    }

    @Test("ImeEventFactory builds AlphanumericModeSelected and CoreInputAdapter preserves up to 256 before chars")
    @MainActor
    func alphanumericEventAndExtendedBeforeContext() throws {
        let json = ImeEventFactory.alphanumericModeSelected(field: nil)
        let data = try #require(json.data(using: .utf8))
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["type"] as? String == "AlphanumericModeSelected")

        let proxy = MockTextProxy()
        proxy.before = String(repeating: "a", count: 300)
        let adapter = CoreInputAdapter()
        let facts = adapter.fieldFacts(from: proxy)
        #expect(facts.before?.count == 256)
    }

    @Test("KeyLayouts defines Romaji, QWERTY, and two symbol pages with punctuation")
    func keyLayoutsCompleteness() {
        let romaji = KeyLayouts.romaji(needsGlobeKey: true)
        #expect(romaji.rows.count == 4)
        #expect(romaji.rows[1].last?.label == "ー")
        #expect(romaji.rows[3].contains(where: { $0.action == .nextInputMode }))
        #expect(romaji.rows[3].contains(where: { $0.label == "abc" }))
        #expect(romaji.rows[3].contains(where: { $0.label == "、" }))
        #expect(romaji.rows[3].contains(where: { $0.label == "。" }))

        let qwerty = KeyLayouts.qwerty(needsGlobeKey: false)
        #expect(qwerty.rowSpecs[1].leadingIndentWeight == 0.5)
        #expect(qwerty.rowSpecs[1].trailingIndentWeight == 0.5)

        let sym1 = KeyLayouts.symbols(needsGlobeKey: false, origin: .romaji)
        #expect(sym1.rows[2].contains(where: { $0.action == .switchLayout(.symbols2) }))
        #expect(sym1.rows[3].first?.label == "あa")
        #expect(sym1.rows[3].contains(where: { $0.action == .emoji }))

        let sym2 = KeyLayouts.symbols2(needsGlobeKey: false, origin: .qwerty)
        #expect(sym2.rows[2].contains(where: { $0.action == .switchLayout(.symbols) }))
        #expect(sym2.rows[3].first?.label == "abc")

        let searchRomaji = KeyLayouts.layout(for: .romaji, needsGlobeKey: false, enterLabel: ReturnKeyLabel.search.rawValue)
        #expect(searchRomaji.rows[3].last?.label == "検索")

        let ipadRomaji = KeyLayouts.layout(for: .romaji, needsGlobeKey: true, includeDismissKey: true)
        #expect(ipadRomaji.isPadStyle)
        #expect(ipadRomaji.rows[0].contains(where: { $0.label == "q" && $0.secondaryLabel == "1" }))
        #expect(ipadRomaji.rows[0].last?.action == .delete)
        #expect(ipadRomaji.rows[1].first?.action == .toggleLanguage)
        #expect(ipadRomaji.rows[1].last?.action == .enter)
        #expect(ipadRomaji.rows[2].last?.label == "ー")
        #expect(ipadRomaji.rows[3].last?.action == .dismissKeyboard)
    }

    @Test("SpaceGestureTracker handles tap, long-press horizontal slide, and vertical swipe")
    func spaceGestureBehavior() {
        var tracker = SpaceGestureTracker(stepPoints: 10.0)
        tracker.begin(x: 100, y: 50, timeMs: 0)
        let activated = tracker.activateLongPress(timeMs: 300)
        let stepRight = tracker.move(x: 125, y: 52)
        // anchorX advances from 100 to 120 (+2 * 10pt); moving back to 108 (-12pt) yields -1 step.
        let stepLeft = tracker.move(x: 108, y: 52)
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

    @MainActor
    @Test("CoreInputAdapter caches surrounding context during composition to avoid redundant XPC reads")
    func coreInputAdapterCachesContextDuringComposition() throws {
        let proxy = MockTextProxy()
        proxy.before = "前文"
        proxy.after = "後文"
        let adapter = CoreInputAdapter()

        // 1 打鍵目 (非変換中): proxy から前後文脈を読み出してキャッシュする
        let firstFacts = adapter.fieldFacts(from: proxy)
        #expect(firstFacts.before == "前文")
        #expect(firstFacts.after == "後文")
        #expect(proxy.beforeReadCount == 1)
        #expect(proxy.afterReadCount == 1)

        let composing1 = """
        {
          "version": 1,
          "state": { "languageMode": "Japanese" },
          "result": {
            "consumed": true,
            "commits": [],
            "view": { "text": "か", "converting": false, "clauses": [], "selectedClause": 0, "caretBack": 0, "candidates": null }
          }
        }
        """
        try adapter.apply(json: composing1, to: proxy)
        // 純粋な未確定更新では proxy を再読込せずローカルでスナップショットを組み立てる
        #expect(proxy.beforeReadCount == 1)
        #expect(proxy.afterReadCount == 1)

        // 2 打鍵目 (変換中): キャッシュされた前後文脈を返し、proxy 読み出しは増えない
        let secondFacts = adapter.fieldFacts(from: proxy)
        #expect(secondFacts.before == "前文")
        #expect(secondFacts.after == "後文")
        #expect(secondFacts.composing)
        #expect(proxy.beforeReadCount == 1)
        #expect(proxy.afterReadCount == 1)

        // 自分の setMarkedText による非同期 textDidChange はローカル生成スナップショットで吸収される
        #expect(adapter.consumeOwnTextChange(from: proxy))

        // 確定後はキャッシュが無効化され、次の fieldFacts で最新の前後文脈が再読込される
        let commit = """
        {
          "version": 1,
          "state": { "languageMode": "Japanese" },
          "result": {
            "consumed": true,
            "commits": [{ "text": "蚊", "removeBefore": null, "moveCaretBack": 0 }],
            "view": null
          }
        }
        """
        try adapter.apply(json: commit, to: proxy)
        let afterCommitFacts = adapter.fieldFacts(from: proxy)
        #expect(afterCommitFacts.before == "前文蚊")
        #expect(afterCommitFacts.after == "後文")
        #expect(!afterCommitFacts.composing)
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

    @Test("CoreConfig clamps keyboard height scale and computes preferred height")
    func keyboardHeightScaleAndPreferredHeight() {
        #expect(CoreConfig.clampKeyboardHeightScale(.nan) == 1.0)
        #expect(CoreConfig.clampKeyboardHeightScale(0.2) == CoreConfig.minKeyboardHeightScale)
        #expect(CoreConfig.clampKeyboardHeightScale(3.0) == CoreConfig.maxKeyboardHeightScale)
        #expect(CoreConfig.clampKeyboardHeightScale(1.15) == 1.15)

        // iPhone 縦向き (base 278)
        #expect(CoreConfig.preferredKeyboardHeight(width: 390, isPadFullWidth: false, scale: 1.0) == 278)
        #expect(CoreConfig.preferredKeyboardHeight(width: 390, isPadFullWidth: false, scale: 0.85) == 236)
        #expect(CoreConfig.preferredKeyboardHeight(width: 390, isPadFullWidth: false, scale: 1.20) == 334)

        // iPhone 横向き / ワイド表示 (base 216)
        #expect(CoreConfig.preferredKeyboardHeight(width: 844, isPadFullWidth: false, scale: 1.0) == 216)
        #expect(CoreConfig.preferredKeyboardHeight(width: 844, isPadFullWidth: false, scale: 1.25) == 270)

        // iPad フル幅 縦向き (base 368) / 横向き (base 420)
        #expect(CoreConfig.preferredKeyboardHeight(width: 768, isPadFullWidth: true, scale: 1.0) == 368)
        #expect(CoreConfig.preferredKeyboardHeight(width: 1024, isPadFullWidth: true, scale: 1.0) == 420)
        #expect(CoreConfig.preferredKeyboardHeight(width: 1024, isPadFullWidth: true, scale: 0.80) == 336)
    }
}
