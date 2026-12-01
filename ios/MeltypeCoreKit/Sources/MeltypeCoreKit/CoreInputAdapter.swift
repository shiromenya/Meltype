// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation

/// UITextDocumentProxy を抽象化し、macOS 上の swift test でも検証できるようにするプロトコル。
@MainActor
public protocol TextDocumentProxyControlling: AnyObject {
    var documentContextBeforeInput: String? { get }
    var documentContextAfterInput: String? { get }
    var selectedText: String? { get }
    func insertText(_ text: String)
    func deleteBackward()
    func setMarkedText(_ markedText: String, selectedRange: NSRange)
    func unmarkText()
    func adjustTextPosition(byCharacterOffset offset: Int)
}

/// 候補バーに並べる 1 件。nativeIndex は Core の CandidateClicked にそのまま渡す番号。
public struct CandidateChoice: Sendable, Equatable, Identifiable {
    public var id: Int { nativeIndex }
    public let label: String
    public let nativeIndex: Int

    public init(label: String, nativeIndex: Int) {
        self.label = label
        self.nativeIndex = nativeIndex
    }
}

/// Core の応答 (ImeOutput) を UITextDocumentProxy に反映するアダプタ。
@MainActor
public final class CoreInputAdapter {
    private static let beforeMaxLength = 64
    private static let afterMaxLength = 64

    /// 現在 Marked Text として表示している未確定文字列。
    public private(set) var shownComposing: String = ""
    public var isComposing: Bool { !shownComposing.isEmpty }

    /// 直近の応答の言語モード (true = 日本語、false = 英数)。
    public private(set) var isJapanese: Bool = true

    /// 直近の変換ビュー。
    public private(set) var latestView: ImeView?

    /// 候補バーに表示する候補一覧。
    public private(set) var candidates: [CandidateChoice] = []

    /// 候補バー内の選択位置。
    public private(set) var selectedCandidateIndex: Int?

    public init() {}

    public func clear() {
        shownComposing = ""
        latestView = nil
        candidates = []
        selectedCandidateIndex = nil
    }

    /// 次のイベントで Core に渡す入力欄の事実 (ImeFieldFacts) を組み立てる。
    public func fieldFacts(
        from proxy: TextDocumentProxyControlling?,
        traits: [String] = [],
        app: String? = nil,
        readable: Bool = true
    ) -> ImeFieldFacts {
        guard readable, let proxy else {
            return ImeFieldFacts(
                before: nil,
                after: nil,
                composing: isComposing,
                traits: traits,
                canRemove: false,
                selection: nil,
                app: app
            )
        }

        let rawBefore = proxy.documentContextBeforeInput
        let before: String?
        if let rawBefore {
            if isComposing && rawBefore.hasSuffix(shownComposing) {
                let stripped = String(rawBefore.dropLast(shownComposing.count))
                before = String(stripped.suffix(Self.beforeMaxLength))
            } else {
                before = String(rawBefore.suffix(Self.beforeMaxLength))
            }
        } else {
            before = nil
        }

        let after = proxy.documentContextAfterInput.map { String($0.prefix(Self.afterMaxLength)) }
        let selection: String?
        if !isComposing, let sel = proxy.selectedText, !sel.isEmpty {
            selection = sel
        } else {
            selection = nil
        }

        return ImeFieldFacts(
            before: before,
            after: after,
            composing: isComposing,
            traits: traits,
            canRemove: true,
            selection: selection,
            app: app
        )
    }

    /// Core からの JSON 応答を完全にパースしてから proxy に適用する。壊れた JSON では入力欄を触らない。
    @discardableResult
    public func apply(json: String?, to proxy: TextDocumentProxyControlling?) throws -> Bool {
        guard let json else { return false }
        let output = try ImeEventFactory.parse(json)
        return apply(output: output, to: proxy)
    }

    @discardableResult
    public func apply(output: ImeOutput, to proxy: TextDocumentProxyControlling?) -> Bool {
        let result = output.result
        if let proxy {
            for commit in result.commits {
                if let removeBefore = commit.removeBefore, !removeBefore.isEmpty {
                    if isComposing {
                        proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
                        proxy.unmarkText()
                        shownComposing = ""
                    }
                    // Swift の Character 数分 deleteBackward を呼ぶ
                    for _ in removeBefore {
                        proxy.deleteBackward()
                    }
                }

                if isComposing {
                    proxy.setMarkedText(commit.text, selectedRange: NSRange(location: commit.text.utf16.count, length: 0))
                    proxy.unmarkText()
                    shownComposing = ""
                } else if !commit.text.isEmpty {
                    proxy.insertText(commit.text)
                }

                if commit.moveCaretBack > 0 {
                    proxy.adjustTextPosition(byCharacterOffset: -commit.moveCaretBack)
                }
            }

            if let view = result.view, !view.text.isEmpty {
                let selectedRange = Self.markedSelectedRange(for: view)
                proxy.setMarkedText(view.text, selectedRange: selectedRange)
                shownComposing = view.text
            } else if isComposing {
                proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
                proxy.unmarkText()
                shownComposing = ""
            }
        } else {
            shownComposing = result.view?.text ?? ""
        }

        latestView = (result.view?.text.isEmpty == false) ? result.view : nil
        isJapanese = (output.state.languageMode == .japanese)
        refreshCandidates()
        return result.consumed
    }

    /// Marked Text 内で選択文節またはキャレット位置を示す UTF-16 NSRange を計算する。
    public static func markedSelectedRange(for view: ImeView) -> NSRange {
        let totalUTF16 = view.text.utf16.count
        if view.converting, !view.clauses.isEmpty,
           view.selectedClause >= 0, view.selectedClause < view.clauses.count {
            var offset = 0
            for i in 0..<view.selectedClause {
                offset += view.clauses[i].utf16.count
            }
            let length = view.clauses[view.selectedClause].utf16.count
            if offset + length <= totalUTF16 {
                return NSRange(location: offset, length: length)
            }
        }
        let caretLocation = max(0, totalUTF16 - max(0, view.caretBack))
        return NSRange(location: caretLocation, length: 0)
    }

    private func refreshCandidates() {
        guard let view = latestView, !view.text.isEmpty, let list = view.candidates else {
            candidates = []
            selectedCandidateIndex = nil
            return
        }
        var built: [CandidateChoice] = []
        built.reserveCapacity(list.items.count)
        for (index, item) in list.items.enumerated() {
            if !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                built.append(CandidateChoice(label: item, nativeIndex: index))
            }
        }
        candidates = built
        selectedCandidateIndex = built.firstIndex(where: { $0.nativeIndex == list.selected })
    }
}
