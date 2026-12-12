// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Darwin
import MeltypeCoreKit
import SwiftUI
import UIKit

#if MELTYPE_HAS_MOZC
private let linkedMozcCallback: MozcRequestCallback = { req in
    meltype_mozc_ios_request(req)
}
#endif

@MainActor
private final class UITextDocumentProxyWrapper: TextDocumentProxyControlling {
    weak var controller: UIInputViewController?

    init(controller: UIInputViewController) {
        self.controller = controller
    }

    var documentContextBeforeInput: String? {
        controller?.textDocumentProxy.documentContextBeforeInput
    }

    var documentContextAfterInput: String? {
        controller?.textDocumentProxy.documentContextAfterInput
    }

    var selectedText: String? {
        controller?.textDocumentProxy.selectedText
    }

    func insertText(_ text: String) {
        controller?.textDocumentProxy.insertText(text)
    }

    func deleteBackward() {
        controller?.textDocumentProxy.deleteBackward()
    }

    func setMarkedText(_ markedText: String, selectedRange: NSRange) {
        controller?.textDocumentProxy.setMarkedText(markedText, selectedRange: selectedRange)
    }

    func unmarkText() {
        controller?.textDocumentProxy.unmarkText()
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        controller?.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }
}

/// 候補バー専用の状態。候補更新時にキーボード本体の 35 キーを再描画させないために分離する。
@MainActor
final class CandidateBarState: ObservableObject {
    @Published var candidates: [CandidateChoice] = []
    @Published var selectedIndex: Int?
    @Published var isJapaneseMode: Bool = true
    @Published var mozcDiagnostic: String?
}

/// キーボード配列・表示モードの状態。レイアウトや Shift が変わったときだけ更新する。
@MainActor
final class KeyboardPresentationModel: ObservableObject {
    @Published var currentLayout: LayoutId = .romaji
    @Published var originLetterLayout: LayoutId = .romaji
    @Published var shiftMode: ShiftMode = .off
    @Published var showingEmoji: Bool = false
    @Published var needsGlobeKey: Bool = true
    @Published var showDismissKey: Bool = false
    @Published var coreError: Bool = false
    @Published var recentEmojis: [String] = []
    @Published var enterLabel: String = ReturnKeyLabel.newline.rawValue

    let candidateBar = CandidateBarState()

    weak var hostController: KeyboardViewController?
    private let adapter = CoreInputAdapter()
    private var session: MeltypeCoreSession?
    private var proxyWrapper: UITextDocumentProxyWrapper?
    private var fieldPolicy = FieldPolicy(traits: [], startsOnSymbols: false)
    private var lastShiftTapTime: TimeInterval = 0
    private var feedbackGenerator: UIImpactFeedbackGenerator?

    private static let recentEmojiDefaultsKey = "ios.recentEmojis"

    func attach(to controller: KeyboardViewController) {
        self.hostController = controller
        self.proxyWrapper = UITextDocumentProxyWrapper(controller: controller)
        self.needsGlobeKey = controller.needsInputModeSwitchKey
        adapter.clear()
        candidateBar.candidates = []
        candidateBar.selectedIndex = nil

        let hasFullAccess = controller.hasFullAccess
        let dataDir = CoreConfig.resolveDataDirectory(hasFullAccess: hasFullAccess)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let (mozcCallback, mozcDiag) = Self.initializeBundledMozcIfPresent(userProfileDir: dataDir.path)
        candidateBar.mozcDiagnostic = mozcDiag
        let ok = MeltypeCoreSession.initializeProcessIfNeeded(
            dataDirectoryURL: dataDir,
            mozcCallback: mozcCallback
        )
        if ok {
            let created = MeltypeCoreSession()
            if created.isAvailable {
                self.session = created
                self.coreError = false
                MeltypeCoreSession.setConversionReadyHandler { [weak self] in
                    Task { @MainActor in
                        self?.handleConversionReady()
                    }
                }
            } else {
                self.coreError = true
            }
        } else {
            self.coreError = true
        }
        loadRecentEmojis()
        refreshFieldTraitsAndFocus(entered: true)
    }

    func refreshFieldTraitsAndFocus(entered: Bool) {
        guard let controller = hostController else { return }

        // 自分の setMarkedText / insertText / deleteBackward 直後に非同期で飛ぶ textDidChange を無視する
        if !entered && adapter.consumeOwnTextChange(from: proxyWrapper) {
            return
        }

        let nextGlobe = controller.needsInputModeSwitchKey
        if needsGlobeKey != nextGlobe {
            needsGlobeKey = nextGlobe
        }
        let proxy = controller.textDocumentProxy
        let kind = Self.mapKeyboardType(proxy.keyboardType ?? .default)
        let mappedReturn = Self.mapReturnKeyType(proxy.returnKeyType ?? .default)
        let nextEnterLabel = adapter.isComposing ? "確定" : mappedReturn.rawValue
        if enterLabel != nextEnterLabel {
            enterLabel = nextEnterLabel
        }
        let newPolicy = FieldPolicy.evaluate(
            isSecureTextEntry: proxy.isSecureTextEntry ?? false,
            keyboardKind: kind
        )
        fieldPolicy = newPolicy

        if newPolicy.startsOnSymbols {
            if currentLayout != .symbols { currentLayout = .symbols }
        } else if newPolicy.isPassthrough {
            if currentLayout != .qwerty { currentLayout = .qwerty }
            originLetterLayout = .qwerty
        } else if entered && (currentLayout == .symbols || currentLayout == .symbols2) {
            currentLayout = originLetterLayout
        }

        guard let session else { return }
        let facts = currentFacts()
        let event = entered
            ? ImeEventFactory.focusEntered(field: facts)
            : ImeEventFactory.caretMoved(field: facts)
        sendToCore(session: session, eventJSON: event)
    }

    func handleDisappear() {
        if let session, adapter.isComposing {
            let event = ImeEventFactory.committedByApp(field: currentFacts(), focusLeft: true)
            _ = session.handle(eventJSON: event)
        }
        showingEmoji = false
        adapter.clear()
        candidateBar.candidates = []
        candidateBar.selectedIndex = nil
    }

    func handleMemoryWarning() {
        feedbackGenerator = nil
    }

    func performAction(_ action: KeyAction) {
        triggerHapticIfEnabled()
        switch action {
        case .nextInputMode:
            commitPendingCompositionIfNeeded()
            hostController?.advanceToNextInputMode()

        case .dismissKeyboard:
            commitPendingCompositionIfNeeded()
            hostController?.dismissKeyboard()

        case .switchLayout(let target):
            if currentLayout == .romaji || currentLayout == .qwerty {
                originLetterLayout = currentLayout
            }
            showingEmoji = false
            currentLayout = target

        case .backToLetters:
            showingEmoji = false
            currentLayout = originLetterLayout

        case .emoji:
            showingEmoji.toggle()

        case .shift:
            let now = ProcessInfo.processInfo.systemUptime
            let isDouble = (now - lastShiftTapTime) < 0.30
            lastShiftTapTime = now
            shiftMode.tap(isDoubleTap: isDouble)

        case .toggleLanguage:
            toggleLanguageMode()

        case .romaji(let ch):
            handleCharacterInput(String(ch), applyShift: true)

        case .text(let str):
            handleCharacterInput(str, applyShift: currentLayout == .qwerty)

        case .space:
            handleSpaceTap()

        case .delete:
            handleDeleteTap()

        case .enter:
            handleEnterTap()
        }
    }

    func selectCandidate(_ choice: CandidateChoice) {
        triggerHapticIfEnabled()
        guard let session else { return }
        let event = ImeEventFactory.candidateClicked(index: choice.nativeIndex, field: currentFacts())
        sendToCore(session: session, eventJSON: event)
    }

    func insertEmoji(_ emoji: String) {
        triggerHapticIfEnabled()
        commitPendingCompositionIfNeeded()
        proxyWrapper?.insertText(emoji)
        adapter.recordOwnEdit(from: proxyWrapper)
        if fieldPolicy.recordsEmoji {
            recordRecentEmoji(emoji)
        }
    }

    func handleSpaceHorizontalSteps(_ steps: Int) {
        guard steps != 0 else { return }
        triggerHapticIfEnabled()
        if adapter.isComposing, let session {
            let vk = steps > 0 ? ImeEventFactory.vkRight : ImeEventFactory.vkLeft
            let shift = adapter.latestView?.converting == true
            for _ in 0..<abs(steps) {
                let event = ImeEventFactory.virtualKey(vk, shift: shift, field: currentFacts())
                sendToCore(session: session, eventJSON: event)
            }
        } else {
            proxyWrapper?.adjustTextPosition(byCharacterOffset: steps)
            adapter.recordOwnEdit(from: proxyWrapper)
        }
    }

    func toggleLanguageMode() {
        showingEmoji = false
        if fieldPolicy.isPassthrough {
            currentLayout = .qwerty
            originLetterLayout = .qwerty
            candidateBar.isJapaneseMode = false
            return
        }
        if let session {
            let event = ImeEventFactory.modeToggleRequested(field: currentFacts())
            sendToCore(session: session, eventJSON: event)
        } else {
            candidateBar.isJapaneseMode.toggle()
        }
        let target: LayoutId = candidateBar.isJapaneseMode ? .romaji : .qwerty
        currentLayout = target
        originLetterLayout = target
    }

    /// 本家 Android 版 (KeyboardService.kt) と同様に、通常入力欄は英字・記号・2 文字キーも含めて 1 スカラーずつ Core に渡す。
    private func handleCharacterInput(_ raw: String, applyShift: Bool) {
        let wasUppercase = applyShift && shiftMode.isUppercase
        let text = wasUppercase ? raw.uppercased() : raw
        if applyShift {
            shiftMode.consumeAfterCharacter()
        }

        if !fieldPolicy.isPassthrough, let session {
            for scalar in text.unicodeScalars {
                let event = ImeEventFactory.characterKey(scalar, shift: wasUppercase, field: currentFacts())
                let consumed = sendToCore(session: session, eventJSON: event)
                if coreError { return }
                if !consumed {
                    proxyWrapper?.insertText(String(scalar))
                    adapter.recordOwnEdit(from: proxyWrapper)
                }
            }
            return
        }

        commitPendingCompositionIfNeeded()
        proxyWrapper?.insertText(text)
        adapter.recordOwnEdit(from: proxyWrapper)
    }

    /// 本家 Android 版と同じく、空白は characterKey(' ') として Core に送る (全角スペース設定・変換開始に対応)。
    private func handleSpaceTap() {
        if !fieldPolicy.isPassthrough, let session {
            let event = ImeEventFactory.characterKey(" ", shift: false, field: currentFacts())
            if sendToCore(session: session, eventJSON: event) {
                return
            }
        }
        proxyWrapper?.insertText(" ")
        adapter.recordOwnEdit(from: proxyWrapper)
    }

    /// 未確定がなくてもまず Core に vkBack を送り (直前確定の取り消し等)、consumed == false のときだけ直接削除する。
    private func handleDeleteTap() {
        if !fieldPolicy.isPassthrough, let session {
            let event = ImeEventFactory.virtualKey(ImeEventFactory.vkBack, field: currentFacts())
            if sendToCore(session: session, eventJSON: event) {
                return
            }
        }
        proxyWrapper?.deleteBackward()
        adapter.recordOwnEdit(from: proxyWrapper)
    }

    private func handleEnterTap() {
        if !fieldPolicy.isPassthrough, let session {
            let event = ImeEventFactory.virtualKey(ImeEventFactory.vkReturn, field: currentFacts())
            if sendToCore(session: session, eventJSON: event) {
                return
            }
        }
        proxyWrapper?.insertText("\n")
        adapter.recordOwnEdit(from: proxyWrapper)
    }

    private func commitPendingCompositionIfNeeded() {
        guard adapter.isComposing, let session else { return }
        let event = ImeEventFactory.commitRequested(field: currentFacts())
        _ = sendToCore(session: session, eventJSON: event)
    }

    private func handleConversionReady() {
        guard let session else { return }
        let event = ImeEventFactory.conversionFinished(field: currentFacts())
        _ = sendToCore(session: session, eventJSON: event)
    }

    @discardableResult
    private func sendToCore(session: MeltypeCoreSession, eventJSON: String) -> Bool {
        guard let reply = session.handle(eventJSON: eventJSON) else {
            coreError = true
            return false
        }
        do {
            let consumed = try adapter.apply(json: reply, to: proxyWrapper)
            if candidateBar.candidates != adapter.candidates {
                candidateBar.candidates = adapter.candidates
            }
            if candidateBar.selectedIndex != adapter.selectedCandidateIndex {
                candidateBar.selectedIndex = adapter.selectedCandidateIndex
            }
            if candidateBar.isJapaneseMode != adapter.isJapanese {
                candidateBar.isJapaneseMode = adapter.isJapanese
            }
            if currentLayout == .romaji || currentLayout == .qwerty {
                let desired: LayoutId = adapter.isJapanese ? .romaji : .qwerty
                if currentLayout != desired {
                    currentLayout = desired
                }
                originLetterLayout = desired
            }
            if let proxy = hostController?.textDocumentProxy {
                let nextEnter = adapter.isComposing ? "確定" : Self.mapReturnKeyType(proxy.returnKeyType ?? .default).rawValue
                if enterLabel != nextEnter {
                    enterLabel = nextEnter
                }
            }
            return consumed
        } catch {
            coreError = true
            return false
        }
    }

    private func currentFacts() -> ImeFieldFacts {
        adapter.fieldFacts(
            from: proxyWrapper,
            traits: fieldPolicy.traits,
            readable: !fieldPolicy.isPassword
        )
    }

    private func triggerHapticIfEnabled() {
        guard hostController?.hasFullAccess == true, CoreConfig.hapticsEnabled else { return }
        let generator = feedbackGenerator ?? {
            let created = UIImpactFeedbackGenerator(style: .light)
            feedbackGenerator = created
            return created
        }()
        generator.impactOccurred()
        generator.prepare()
    }

    private func loadRecentEmojis() {
        guard fieldPolicy.showsRecentEmoji else {
            recentEmojis = []
            return
        }
        let defaults = UserDefaults(suiteName: CoreConfig.appGroupIdentifier) ?? .standard
        recentEmojis = defaults.stringArray(forKey: Self.recentEmojiDefaultsKey) ?? ["😊", "👍", "🙏", "🎉", "✨", "😂"]
    }

    private func recordRecentEmoji(_ emoji: String) {
        var next = recentEmojis.filter { $0 != emoji }
        next.insert(emoji, at: 0)
        if next.count > 24 { next = Array(next.prefix(24)) }
        recentEmojis = next
        let defaults = UserDefaults(suiteName: CoreConfig.appGroupIdentifier) ?? .standard
        defaults.set(next, forKey: Self.recentEmojiDefaultsKey)
    }

    private static func mapReturnKeyType(_ uiType: UIReturnKeyType) -> ReturnKeyLabel {
        switch uiType {
        case .go:
            return .go
        case .search, .google, .yahoo:
            return .search
        case .send:
            return .send
        case .next:
            return .next
        case .done:
            return .done
        case .join, .route, .continue, .emergencyCall:
            return .execute
        default:
            return .newline
        }
    }

    private static func mapKeyboardType(_ uiType: UIKeyboardType) -> InputKeyboardKind {
        switch uiType {
        case .emailAddress:
            return .emailAddress
        case .URL:
            return .url
        case .numberPad:
            return .numberPad
        case .phonePad:
            return .phonePad
        case .decimalPad:
            return .decimalPad
        case .asciiCapableNumberPad:
            return .asciiCapableNumberPad
        case .webSearch:
            return .webSearch
        case .asciiCapable:
            return .asciiCapable
        default:
            return .standard
        }
    }

    private static func initializeBundledMozcIfPresent(userProfileDir: String) -> (MozcRequestCallback?, String?) {
        let extBundle = Bundle(for: KeyboardViewController.self)
        guard let mozcDataPath = extBundle.path(forResource: "mozc", ofType: "data")
                ?? Bundle.main.path(forResource: "mozc", ofType: "data") else {
            #if MELTYPE_HAS_MOZC
            return (nil, "mozc.dataなし")
            #else
            return (nil, nil)
            #endif
        }

        #if MELTYPE_HAS_MOZC
        let rc: Int32 = mozcDataPath.withCString { dataPtr in
            userProfileDir.withCString { profilePtr in
                meltype_mozc_ios_init(dataPtr, profilePtr)
            }
        }
        if rc != 0 {
            return (linkedMozcCallback, nil)
        }
        let err = meltype_mozc_ios_last_error().map { String(cString: $0) } ?? "init失敗"
        return (nil, err)
        #else
        typealias MozcInitFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
        guard let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2),
              let sym = dlsym(rtldDefault, "meltype_mozc_ios_init") else {
            return (nil, nil)
        }
        let initFn = unsafeBitCast(sym, to: MozcInitFn.self)
        let rc = mozcDataPath.withCString { dataPtr in
            userProfileDir.withCString { profilePtr in
                initFn(dataPtr, profilePtr)
            }
        }
        return rc != 0 ? (nil, nil) : (nil, "init失敗")
        #endif
    }
}

public final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardPresentationModel()
    private var hostingController: UIHostingController<KeyboardRootView>?
    private var heightConstraint: NSLayoutConstraint?

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        model.attach(to: self)

        let height = view.heightAnchor.constraint(equalToConstant: Self.preferredHeight(for: view.bounds.size))
        height.priority = .defaultHigh
        height.isActive = true
        self.heightConstraint = height
        updatePadLayoutFlags(for: view.bounds.size)

        let rootView = KeyboardRootView(model: model, candidateBar: model.candidateBar)
        let hc = UIHostingController(rootView: rootView)
        hc.view.translatesAutoresizingMaskIntoConstraints = false
        hc.view.backgroundColor = .clear

        addChild(hc)
        view.addSubview(hc.view)
        NSLayoutConstraint.activate([
            hc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hc.view.topAnchor.constraint(equalTo: view.topAnchor),
            hc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hc.didMove(toParent: self)
        self.hostingController = hc
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 設定アプリで変更したキーボードの高さや入力欄の属性を再表示時に即座に反映する
        updateHeightConstraint(for: view.bounds.size)
        updatePadLayoutFlags(for: view.bounds.size)
        model.refreshFieldTraitsAndFocus(entered: true)
    }

    override public func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { [weak self] _ in
            guard let self else { return }
            self.updateHeightConstraint(for: size)
            self.updatePadLayoutFlags(for: size)
            self.view.layoutIfNeeded()
        }
    }

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        updateHeightConstraint(for: size)
        updatePadLayoutFlags(for: size)
    }

    override public func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateHeightConstraint(for: view.bounds.size)
        updatePadLayoutFlags(for: view.bounds.size)
    }

    private func updateHeightConstraint(for size: CGSize) {
        let targetHeight = Self.preferredHeight(for: size)
        if let constraint = heightConstraint, abs(constraint.constant - targetHeight) > 0.5 {
            constraint.constant = targetHeight
        }
    }

    private func updatePadLayoutFlags(for size: CGSize) {
        let isPadFull = Self.isPadFullWidth(for: size)
        if model.showDismissKey != isPadFull {
            model.showDismissKey = isPadFull
        }
    }

    private static func isPadFullWidth(for size: CGSize) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return false }
        // iPad のフローティングキーボード (幅約 320pt) では iPhone 相当のコンパクト構成にする
        return size.width == 0 || size.width >= 500
    }

    private static func preferredHeight(for size: CGSize) -> CGFloat {
        CGFloat(CoreConfig.preferredKeyboardHeight(
            width: Double(size.width),
            isPadFullWidth: isPadFullWidth(for: size)
        ))
    }

    override public func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.handleDisappear()
    }

    override public func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        model.handleMemoryWarning()
    }

    override public func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
    }

    override public func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.refreshFieldTraitsAndFocus(entered: false)
    }
}

struct KeyboardRootView: View {
    @ObservedObject var model: KeyboardPresentationModel
    let candidateBar: CandidateBarState

    var body: some View {
        let isPad = model.showDismissKey
        Group {
            if model.coreError {
                FallbackKeyboardView(
                    needsGlobeKey: model.needsGlobeKey,
                    onSwitchKeyboard: { model.performAction(.nextInputMode) },
                    onRetry: {
                        if let vc = model.hostController {
                            model.attach(to: vc)
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: isPad ? 8 : 5) {
                    CandidateBarView(
                        state: candidateBar,
                        isPadStyle: isPad,
                        onSelect: { model.selectCandidate($0) }
                    )

                    if model.showingEmoji {
                        EmojiKeyboardPanel(
                            recents: model.recentEmojis,
                            onSelectEmoji: { model.insertEmoji($0) },
                            onClose: { model.performAction(.emoji) },
                            onDelete: { model.performAction(.delete) }
                        )
                    } else {
                        KeyGridView(
                            spec: KeyLayouts.layout(
                                for: model.currentLayout,
                                needsGlobeKey: model.needsGlobeKey,
                                originLetterLayout: model.originLetterLayout,
                                enterLabel: model.enterLabel,
                                includeDismissKey: isPad
                            ),
                            shiftMode: model.shiftMode,
                            onAction: { model.performAction($0) },
                            onSecondaryText: { model.performAction(.text($0)) },
                            onSpaceSlide: { model.handleSpaceHorizontalSteps($0) },
                            onSpaceVerticalSwipe: { model.toggleLanguageMode() }
                        )
                    }
                }
                .padding(.horizontal, isPad ? 9 : 4)
                .padding(.top, isPad ? 4 : 4)
                .padding(.bottom, isPad ? 10 : 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(KeyCapColors.keyboardGlassTint)
        .background(.ultraThinMaterial)
    }
}

private struct CandidateBarView: View {
    @ObservedObject var state: CandidateBarState
    let isPadStyle: Bool
    let onSelect: (CandidateChoice) -> Void

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isPadStyle ? 4 : 6) {
                    if state.candidates.isEmpty {
                        let base = state.isJapaneseMode ? "あ" : "A"
                        let title = state.mozcDiagnostic.map { "\(base)  Meltype (\($0))" } ?? "\(base)  Meltype"
                        Text(title)
                            .font(.system(size: isPadStyle ? 13 : 12, weight: .regular))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(Array(state.candidates.enumerated()), id: \.element.id) { idx, choice in
                            Button {
                                onSelect(choice)
                            } label: {
                                Text(choice.label)
                                    .font(.system(size: isPadStyle ? 18 : 16, weight: idx == state.selectedIndex ? .medium : .regular))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, isPadStyle ? 14 : 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(idx == state.selectedIndex ? KeyCapColors.regularBackground : Color.clear)
                                            .shadow(
                                                color: idx == state.selectedIndex ? KeyCapColors.keyShadow : Color.clear,
                                                radius: 0,
                                                x: 0,
                                                y: 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .id(choice.id)

                            if idx + 1 < state.candidates.count {
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.22))
                                    .frame(width: 1, height: 18)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .onChange(of: state.selectedIndex) { newIdx in
                guard let newIdx, newIdx >= 0, newIdx < state.candidates.count else { return }
                let targetId = state.candidates[newIdx].id
                withAnimation(.easeOut(duration: 0.12)) {
                    scrollProxy.scrollTo(targetId, anchor: .center)
                }
            }
        }
        .frame(height: isPadStyle ? 46 : 40)
    }
}

private struct KeyWeightKey: LayoutValueKey {
    static let defaultValue: Double = 1.0
}

/// GeometryReader を使わず 1 パスでキー幅・左右インデントを配分する軽量 Layout (iOS 16+)。
private struct WeightedKeyRowLayout: Layout {
    let spacing: CGFloat
    let leadingIndentWeight: Double
    let trailingIndentWeight: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 48)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let keysWeight = subviews.reduce(0.0) { $0 + $1[KeyWeightKey.self] }
        let totalWeight = keysWeight + leadingIndentWeight + trailingIndentWeight
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let usableWidth = max(0, bounds.width - totalSpacing)
        let indentWidth = totalWeight > 0 ? usableWidth * CGFloat(leadingIndentWeight / totalWeight) : 0
        var x = bounds.minX + indentWidth

        for subview in subviews {
            let weight = subview[KeyWeightKey.self]
            let w = totalWeight > 0 ? usableWidth * CGFloat(weight / totalWeight) : 0
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: w, height: bounds.height)
            )
            x += w + spacing
        }
    }
}

private struct KeyGridView: View {
    let spec: KeyboardLayoutSpec
    let shiftMode: ShiftMode
    let onAction: (KeyAction) -> Void
    let onSecondaryText: (String) -> Void
    let onSpaceSlide: (Int) -> Void
    let onSpaceVerticalSwipe: () -> Void

    var body: some View {
        let isPad = spec.isPadStyle
        VStack(spacing: isPad ? 10 : 9) {
            ForEach(Array(spec.rowSpecs.enumerated()), id: \.offset) { _, rowSpec in
                WeightedKeyRowLayout(
                    spacing: isPad ? 8 : 6,
                    leadingIndentWeight: rowSpec.leadingIndentWeight,
                    trailingIndentWeight: rowSpec.trailingIndentWeight
                ) {
                    ForEach(rowSpec.keys) { key in
                        keyView(for: key, isPadStyle: isPad)
                            .layoutValue(key: KeyWeightKey.self, value: key.widthWeight)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func keyView(for key: KeySpec, isPadStyle: Bool) -> some View {
        switch key.action {
        case .space:
            SpaceKeyView(
                key: key,
                isPadStyle: isPadStyle,
                onTap: { onAction(.space) },
                onSlide: onSpaceSlide,
                onVerticalSwipe: onSpaceVerticalSwipe
            )
        case .delete:
            RepeatableDeleteKeyView(
                key: key,
                isPadStyle: isPadStyle,
                onDelete: { onAction(.delete) }
            )
        default:
            if isPadStyle, let secondary = key.secondaryLabel {
                FlickablePadKeyView(
                    key: key,
                    secondaryLabel: secondary,
                    shiftMode: shiftMode,
                    onTap: { onAction(key.action) },
                    onFlickDown: { onSecondaryText(secondary) }
                )
            } else {
                StandardKeyView(
                    key: key,
                    shiftMode: shiftMode,
                    isPadStyle: isPadStyle,
                    onTap: { onAction(key.action) }
                )
            }
        }
    }
}

/// iPad 純正風のサブラベル表示＋下フリック入力対応キー。
private struct FlickablePadKeyView: View {
    let key: KeySpec
    let secondaryLabel: String
    let shiftMode: ShiftMode
    let onTap: () -> Void
    let onFlickDown: () -> Void

    @State private var isHighlighted = false
    @State private var isFlickingDown = false
    @State private var releaseTask: Task<Void, Never>?

    private static let flickThreshold: CGFloat = 18

    private var mainLabel: String {
        if key.label.count == 1, shiftMode.isUppercase {
            return key.label.uppercased()
        }
        return key.label
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: KeyCapColors.padCornerRadius, style: .continuous)
                .fill(isHighlighted ? KeyCapColors.pressedRegularBackground : KeyCapColors.regularBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: KeyCapColors.padCornerRadius, style: .continuous)
                        .strokeBorder(KeyCapColors.keyBorder, lineWidth: 0.5)
                )
                .shadow(color: KeyCapColors.keyShadow, radius: 1.5, x: 0, y: 1)

            VStack(spacing: 0) {
                Text(secondaryLabel)
                    .font(.system(size: isFlickingDown ? 16 : 12, weight: isFlickingDown ? .medium : .regular))
                    .foregroundStyle(isFlickingDown ? Color.primary : KeyCapColors.secondaryLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(mainLabel)
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(isFlickingDown ? Color.secondary.opacity(0.4) : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    releaseTask?.cancel()
                    releaseTask = nil
                    if !isHighlighted {
                        isHighlighted = true
                    }
                    isFlickingDown = Self.isDownwardFlick(value.translation)
                }
                .onEnded { value in
                    let didFlick = Self.isDownwardFlick(value.translation)
                    let cancelled = !didFlick && (abs(value.translation.width) > 65 || value.translation.height < -50)
                    isFlickingDown = false
                    if didFlick {
                        onFlickDown()
                    } else if !cancelled {
                        onTap()
                    }
                    releaseTask?.cancel()
                    if cancelled {
                        isHighlighted = false
                        releaseTask = nil
                    } else {
                        releaseTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(KeyCapColors.pressHighlightHoldMs))
                            guard !Task.isCancelled else { return }
                            isHighlighted = false
                        }
                    }
                }
        )
        .onDisappear {
            releaseTask?.cancel()
            releaseTask = nil
            isHighlighted = false
            isFlickingDown = false
        }
        .accessibilityLabel(key.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }

    private static func isDownwardFlick(_ translation: CGSize) -> Bool {
        translation.height >= flickThreshold && translation.height > abs(translation.width) * 0.9
    }
}

/// 通常キー / 機能キー用の即時ハイライト対応 View。
private struct StandardKeyView: View {
    let key: KeySpec
    let shiftMode: ShiftMode
    let isPadStyle: Bool
    let onTap: () -> Void

    @State private var isHighlighted = false
    @State private var releaseTask: Task<Void, Never>?

    private var displayLabel: String {
        switch key.action {
        case .romaji, .text:
            if key.label.count == 1, shiftMode.isUppercase {
                return key.label.uppercased()
            }
            return key.label
        default:
            return key.label
        }
    }

    private var sfSymbolName: String? {
        switch key.action {
        case .text("\t"):
            return "arrow.right.to.line"
        case .shift:
            switch shiftMode {
            case .off: return "shift"
            case .oneShot: return "shift.fill"
            case .capsLock: return "capslock.fill"
            }
        case .nextInputMode:
            return "globe"
        case .emoji:
            return "face.smiling"
        case .dismissKeyboard:
            return "keyboard.chevron.compact.down"
        case .enter:
            if isPadStyle {
                if key.label == "改行" || key.label == "return" {
                    return "return"
                }
                if key.label == "検索" {
                    return "magnifyingglass"
                }
            }
            return nil
        default:
            return nil
        }
    }

    private var isSpecial: Bool {
        switch key.action {
        case .romaji, .text:
            return key.action == .text("\t")
        default:
            return true
        }
    }

    private var isEnterKey: Bool {
        key.action == .enter
    }

    private var isCommitAction: Bool {
        isEnterKey && key.label == "確定"
    }

    private var isActive: Bool {
        key.action == .shift && shiftMode != .off
    }

    private var contentAlignment: Alignment {
        guard isPadStyle else { return .center }
        switch key.id {
        case "tab", "lang", "shift", "back_l", "sym2", "sym1", "globe":
            return .bottomLeading
        case "enter", "dismiss":
            return .bottomTrailing
        default:
            return .center
        }
    }

    private var fillColor: Color {
        if isCommitAction {
            return isHighlighted ? Color.accentColor.opacity(0.65) : Color.accentColor.opacity(0.88)
        }
        if isActive {
            return KeyCapColors.pressedRegularBackground
        }
        if isHighlighted {
            return KeyCapColors.pressedRegularBackground
        }
        if isEnterKey {
            return KeyCapColors.enterBackground
        }
        return isSpecial ? KeyCapColors.specialBackground : KeyCapColors.regularBackground
    }

    private var foregroundColor: Color {
        isCommitAction ? .white : .primary
    }

    var body: some View {
        ZStack(alignment: contentAlignment) {
            RoundedRectangle(cornerRadius: isPadStyle ? KeyCapColors.padCornerRadius : KeyCapColors.phoneCornerRadius, style: .continuous)
                .fill(fillColor)
                .overlay(
                    RoundedRectangle(cornerRadius: isPadStyle ? KeyCapColors.padCornerRadius : KeyCapColors.phoneCornerRadius, style: .continuous)
                        .strokeBorder(KeyCapColors.keyBorder, lineWidth: 0.5)
                )
                .shadow(color: KeyCapColors.keyShadow, radius: 1.5, x: 0, y: 1)

            if let symbol = sfSymbolName {
                Image(systemName: symbol)
                    .font(.system(size: isPadStyle ? 20 : 17, weight: .regular))
                    .foregroundStyle(foregroundColor)
                    .padding(.horizontal, contentAlignment == .center ? 0 : 14)
                    .padding(.bottom, contentAlignment == .center ? 0 : 11)
            } else {
                Text(displayLabel)
                    .font(.system(
                        size: isPadStyle
                            ? (displayLabel.count > 2 ? 16 : 22)
                            : (displayLabel.count > 2 ? 14 : 20),
                        weight: .regular
                    ))
                    .foregroundStyle(foregroundColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, contentAlignment == .center ? 0 : 14)
                    .padding(.bottom, contentAlignment == .center ? 0 : 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    releaseTask?.cancel()
                    releaseTask = nil
                    if !isHighlighted {
                        isHighlighted = true
                    }
                }
                .onEnded { value in
                    let cancelled = abs(value.translation.width) > 65 || abs(value.translation.height) > 65
                    if !cancelled {
                        onTap()
                    }
                    releaseTask?.cancel()
                    if cancelled {
                        isHighlighted = false
                        releaseTask = nil
                    } else {
                        releaseTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(KeyCapColors.pressHighlightHoldMs))
                            guard !Task.isCancelled else { return }
                            isHighlighted = false
                        }
                    }
                }
        )
        .onDisappear {
            releaseTask?.cancel()
            releaseTask = nil
            isHighlighted = false
        }
        .accessibilityLabel(key.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }
}

/// 最新 iOS / iPadOS (Liquid Glass) に合わせた半透明ガラスカラーパレット。
private enum KeyCapColors {
    /// 素早いタップでも押下時の灰色が視認できるよう、離した直後に維持する時間 (ms)。
    static let pressHighlightHoldMs = 75
    /// iPadOS 26 / iOS 26 準拠の柔らかくモダンな角丸半径。
    static let padCornerRadius: CGFloat = 11
    static let phoneCornerRadius: CGFloat = 8

    static let keyboardGlassTint = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.08, alpha: 0.30)
            : UIColor(white: 1.0, alpha: 0.24)
    })

    static let regularBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.20)
            : UIColor(white: 1.0, alpha: 0.88)
    })

    static let pressedRegularBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.38)
            : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 0.92)
    })

    static let specialBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.16)
            : UIColor(white: 1.0, alpha: 0.84)
    })

    static let enterBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.26)
            : UIColor(red: 0.70, green: 0.72, blue: 0.76, alpha: 0.72)
    })

    static let secondaryLabel = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.76, alpha: 1.0)
            : UIColor(white: 0.54, alpha: 1.0)
    })

    static let keyBorder = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.15)
            : UIColor(white: 1.0, alpha: 0.75)
    })

    static let keyShadow = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.0, alpha: 0.30)
            : UIColor(white: 0.0, alpha: 0.09)
    })
}

private struct SpaceKeyView: View {
    let key: KeySpec
    let isPadStyle: Bool
    let onTap: () -> Void
    let onSlide: (Int) -> Void
    let onVerticalSwipe: () -> Void

    @State private var tracker = SpaceGestureTracker()
    @State private var longPressTask: Task<Void, Never>?
    @State private var releaseTask: Task<Void, Never>?
    @State private var isTouching = false
    @State private var isHighlighted = false

    var body: some View {
        KeyCapSurface(label: key.label, symbolName: nil, isSpecial: false, highlighted: isHighlighted, isPadStyle: isPadStyle, isSpaceKey: true)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        releaseTask?.cancel()
                        releaseTask = nil
                        if !isHighlighted {
                            isHighlighted = true
                        }
                        if !isTouching {
                            isTouching = true
                            let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                            tracker.begin(
                                x: value.startLocation.x,
                                y: value.startLocation.y,
                                timeMs: nowMs
                            )
                            longPressTask?.cancel()
                            longPressTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(SpaceGestureTracker.longPressMs))
                                guard !Task.isCancelled else { return }
                                let t = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                                _ = tracker.activateLongPress(timeMs: t)
                            }
                        } else {
                            let steps = tracker.move(x: value.location.x, y: value.location.y)
                            if steps != 0 {
                                onSlide(steps)
                            }
                        }
                    }
                    .onEnded { _ in
                        isTouching = false
                        longPressTask?.cancel()
                        longPressTask = nil
                        switch tracker.end() {
                        case .normalTap:
                            onTap()
                        case .verticalLanguageSwipe:
                            onVerticalSwipe()
                        case .consumedHorizontalSlide:
                            break
                        }
                        releaseTask?.cancel()
                        releaseTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(KeyCapColors.pressHighlightHoldMs))
                            guard !Task.isCancelled else { return }
                            isHighlighted = false
                        }
                    }
            )
            .onDisappear {
                isTouching = false
                isHighlighted = false
                longPressTask?.cancel()
                longPressTask = nil
                releaseTask?.cancel()
                releaseTask = nil
                tracker.cancel()
            }
            .accessibilityLabel(key.accessibilityLabel)
            .accessibilityAddTraits(.isButton)
    }
}

private struct RepeatableDeleteKeyView: View {
    let key: KeySpec
    let isPadStyle: Bool
    let onDelete: () -> Void

    @State private var repeatTask: Task<Void, Never>?
    @State private var releaseTask: Task<Void, Never>?
    @State private var isTouching = false
    @State private var isHighlighted = false

    var body: some View {
        KeyCapSurface(label: key.label, symbolName: "delete.left", isSpecial: true, highlighted: isHighlighted, isPadStyle: isPadStyle)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        releaseTask?.cancel()
                        releaseTask = nil
                        if !isHighlighted {
                            isHighlighted = true
                        }
                        guard !isTouching else { return }
                        isTouching = true
                        onDelete()
                        repeatTask?.cancel()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(400))
                            while !Task.isCancelled && isTouching {
                                onDelete()
                                try? await Task.sleep(for: .milliseconds(75))
                            }
                        }
                    }
                    .onEnded { _ in
                        isTouching = false
                        repeatTask?.cancel()
                        repeatTask = nil
                        releaseTask?.cancel()
                        releaseTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(KeyCapColors.pressHighlightHoldMs))
                            guard !Task.isCancelled else { return }
                            isHighlighted = false
                        }
                    }
            )
            .onDisappear {
                isTouching = false
                isHighlighted = false
                repeatTask?.cancel()
                repeatTask = nil
                releaseTask?.cancel()
                releaseTask = nil
            }
            .accessibilityLabel(key.accessibilityLabel)
            .accessibilityAddTraits(.isButton)
    }
}

private struct KeyCapSurface: View {
    let label: String
    let symbolName: String?
    let isSpecial: Bool
    let highlighted: Bool
    let isPadStyle: Bool
    var isSpaceKey: Bool = false

    private var fillColor: Color {
        if highlighted {
            return KeyCapColors.pressedRegularBackground
        }
        return isSpecial ? KeyCapColors.specialBackground : KeyCapColors.regularBackground
    }

    private var contentAlignment: Alignment {
        if isPadStyle && isSpaceKey {
            return .bottomTrailing
        }
        if isPadStyle && symbolName == "delete.left" {
            return .bottomTrailing
        }
        return .center
    }

    var body: some View {
        ZStack(alignment: contentAlignment) {
            RoundedRectangle(cornerRadius: isPadStyle ? KeyCapColors.padCornerRadius : KeyCapColors.phoneCornerRadius, style: .continuous)
                .fill(fillColor)
                .overlay(
                    RoundedRectangle(cornerRadius: isPadStyle ? KeyCapColors.padCornerRadius : KeyCapColors.phoneCornerRadius, style: .continuous)
                        .strokeBorder(KeyCapColors.keyBorder, lineWidth: 0.5)
                )
                .shadow(color: KeyCapColors.keyShadow, radius: 1.5, x: 0, y: 1)
            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: isPadStyle ? 20 : 17, weight: .regular))
                    .foregroundStyle(.primary)
                    .padding(.trailing, contentAlignment == .bottomTrailing ? 14 : 0)
                    .padding(.bottom, contentAlignment == .bottomTrailing ? 11 : 0)
            } else if isPadStyle && isSpaceKey {
                Text(label)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(KeyCapColors.secondaryLabel)
                    .padding(.trailing, 12)
                    .padding(.bottom, 7)
            } else {
                Text(label)
                    .font(.system(size: isPadStyle ? 16 : 15, weight: .regular))
                    .foregroundStyle(.primary)
            }
        }
    }
}

private struct EmojiKeyboardPanel: View {
    let recents: [String]
    let onSelectEmoji: (String) -> Void
    let onClose: () -> Void
    let onDelete: () -> Void

    private static let presetEmojis: [String] = [
        "😀", "😃", "😄", "😁", "😆", "🥹", "😅", "😂", "🤣", "😊", "😇", "🙂", "😉", "😌", "😍", "🥰",
        "👍", "👎", "👏", "🙌", "🙏", "🤝", "✌️", "🤞", "🫶", "💪", "👀", "🎉", "✨", "🔥", "❤️", "💯",
        "✅", "☑️", "⚠️", "❓", "❗️", "💡", "📌", "📝", "📅", "⏰", "🚀", "🌸", "🍀", "☕️", "🍵", "🍙",
    ]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 8)

    private var deduplicatedEmojis: [String] {
        let recentSet = Set(recents)
        return recents + Self.presetEmojis.filter { !recentSet.contains($0) }
    }

    var body: some View {
        VStack(spacing: 6) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(deduplicatedEmojis, id: \.self) { emoji in
                        Button {
                            onSelectEmoji(emoji)
                        } label: {
                            Text(emoji)
                                .font(.system(size: 24))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }

            HStack {
                Button("あa / ABC", action: onClose)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(KeyCapColors.specialBackground)
                            .shadow(color: KeyCapColors.keyShadow, radius: 0, x: 0, y: 1)
                    )
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(KeyCapColors.specialBackground)
                                .shadow(color: KeyCapColors.keyShadow, radius: 0, x: 0, y: 1)
                        )
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
        }
    }
}

private struct FallbackKeyboardView: View {
    let needsGlobeKey: Bool
    let onSwitchKeyboard: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Meltype の変換エンジンを初期化できませんでした。")
                .font(.footnote)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                if needsGlobeKey {
                    Button("🌐 別のキーボードへ切替", action: onSwitchKeyboard)
                        .buttonStyle(.borderedProminent)
                }
                Button("再試行", action: onRetry)
                    .buttonStyle(.bordered)
            }
        }
        .padding()
    }
}
