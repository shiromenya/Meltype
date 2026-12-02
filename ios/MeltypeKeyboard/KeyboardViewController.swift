// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Darwin
import MeltypeCoreKit
import SwiftUI
import UIKit

#if MELTYPE_HAS_MOZC
@_silgen_name("meltype_mozc_ios_init")
private func c_meltype_mozc_ios_init(_ mozcDataPath: UnsafePointer<CChar>?, _ userProfileDir: UnsafePointer<CChar>?) -> Int32

@_silgen_name("meltype_mozc_ios_request")
private func c_meltype_mozc_ios_request(_ requestUTF8: UnsafePointer<UInt8>?) -> UnsafeMutablePointer<UInt8>?

@_silgen_name("meltype_mozc_ios_last_error")
private func c_meltype_mozc_ios_last_error() -> UnsafePointer<CChar>?

private let linkedMozcCallback: MozcRequestCallback = { req in
    c_meltype_mozc_ios_request(req)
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
            hostController?.advanceToNextInputMode()

        case .dismissKeyboard:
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
                c_meltype_mozc_ios_init(dataPtr, profilePtr)
            }
        }
        if rc != 0 {
            return (linkedMozcCallback, nil)
        }
        let err = c_meltype_mozc_ios_last_error().map { String(cString: $0) } ?? "init失敗"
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

    override public func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { [weak self] _ in
            guard let self else { return }
            self.heightConstraint?.constant = Self.preferredHeight(for: size)
            self.updatePadLayoutFlags(for: size)
            self.view.layoutIfNeeded()
        }
    }

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        let targetHeight = Self.preferredHeight(for: size)
        if heightConstraint?.constant != targetHeight {
            heightConstraint?.constant = targetHeight
        }
        updatePadLayoutFlags(for: size)
    }

    override public func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        heightConstraint?.constant = Self.preferredHeight(for: view.bounds.size)
        updatePadLayoutFlags(for: view.bounds.size)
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
        if isPadFullWidth(for: size) {
            return 300
        }
        if size.width > 0 && size.height > 0 && size.width > size.height {
            return 196
        }
        return 256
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
            VStack(spacing: 4) {
                CandidateBarView(
                    state: candidateBar,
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
                            includeDismissKey: model.showDismissKey
                        ),
                        shiftMode: model.shiftMode,
                        onAction: { model.performAction($0) },
                        onSpaceSlide: { model.handleSpaceHorizontalSteps($0) },
                        onSpaceVerticalSwipe: { model.toggleLanguageMode() }
                    )
                }
            }
            .padding(.horizontal, 3)
            .padding(.top, 4)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct CandidateBarView: View {
    @ObservedObject var state: CandidateBarState
    let onSelect: (CandidateChoice) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if state.candidates.isEmpty {
                    let base = state.isJapaneseMode ? "あ Meltype" : "A Meltype"
                    let label = state.mozcDiagnostic.map { "\(base) (\($0))" } ?? base
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                } else {
                    ForEach(Array(state.candidates.enumerated()), id: \.element.id) { idx, choice in
                        Button {
                            onSelect(choice)
                        } label: {
                            Text(choice.label)
                                .font(.system(size: 16))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(idx == state.selectedIndex ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(height: 38)
    }
}

private struct KeyWeightKey: LayoutValueKey {
    static let defaultValue: Double = 1.0
}

/// GeometryReader を使わず 1 パスでキー幅を配分する軽量 Layout (iOS 16+)。
private struct WeightedKeyRowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 44)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let totalWeight = subviews.reduce(0.0) { $0 + $1[KeyWeightKey.self] }
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let usableWidth = max(0, bounds.width - totalSpacing)
        var x = bounds.minX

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
    let onSpaceSlide: (Int) -> Void
    let onSpaceVerticalSwipe: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(spec.rows.enumerated()), id: \.offset) { _, row in
                WeightedKeyRowLayout(spacing: 5) {
                    ForEach(row) { key in
                        keyView(for: key)
                            .layoutValue(key: KeyWeightKey.self, value: key.widthWeight)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func keyView(for key: KeySpec) -> some View {
        switch key.action {
        case .space:
            SpaceKeyView(
                key: key,
                onTap: { onAction(.space) },
                onSlide: onSpaceSlide,
                onVerticalSwipe: onSpaceVerticalSwipe
            )
        case .delete:
            RepeatableDeleteKeyView(
                key: key,
                onDelete: { onAction(.delete) }
            )
        default:
            StandardKeyView(
                key: key,
                shiftMode: shiftMode,
                onTap: { onAction(key.action) }
            )
        }
    }
}

/// 通常キー用のステートレスな軽量 View (不要な @State を持たない)。
private struct StandardKeyView: View {
    let key: KeySpec
    let shiftMode: ShiftMode
    let onTap: () -> Void

    private var displayLabel: String {
        switch key.action {
        case .romaji, .text:
            if key.label.count == 1, shiftMode.isUppercase {
                return key.label.uppercased()
            }
            return key.label
        case .shift:
            return shiftMode == .capsLock ? "⇪" : "⇧"
        default:
            return key.label
        }
    }

    private var isSpecial: Bool {
        switch key.action {
        case .romaji, .text:
            return false
        default:
            return true
        }
    }

    var body: some View {
        Button(action: onTap) {
            Text(displayLabel)
                .font(.system(size: displayLabel.count > 2 ? 14 : 18, weight: .regular))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(KeyCapButtonStyle(
            isSpecial: isSpecial,
            isActive: key.action == .shift && shiftMode != .off
        ))
        .accessibilityLabel(key.accessibilityLabel)
    }
}

/// ライト・ダークモード両方で iOS 純正キーボードに近い視認性を保つ動的カラー。
private enum KeyCapColors {
    static let regularBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.34, alpha: 1.0)
            : UIColor.white
    })

    static let specialBackground = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.22, alpha: 1.0)
            : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1.0)
    })
}

/// 追加の @State を持たず configuration.isPressed だけで押下ハイライトを出す軽量 ButtonStyle。
private struct KeyCapButtonStyle: ButtonStyle {
    let isSpecial: Bool
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill((configuration.isPressed || isActive)
                        ? Color.accentColor.opacity(0.28)
                        : (isSpecial ? KeyCapColors.specialBackground : KeyCapColors.regularBackground))
                    .shadow(color: .black.opacity(0.18), radius: 0.5, x: 0, y: 1)
            )
    }
}

private struct SpaceKeyView: View {
    let key: KeySpec
    let onTap: () -> Void
    let onSlide: (Int) -> Void
    let onVerticalSwipe: () -> Void

    @State private var tracker = SpaceGestureTracker()
    @State private var longPressTask: Task<Void, Never>?
    @State private var isPressed = false

    var body: some View {
        KeyCapSurface(label: key.label, isSpecial: false, highlighted: isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isPressed {
                            isPressed = true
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
                        isPressed = false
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
                    }
            )
            .accessibilityLabel(key.accessibilityLabel)
    }
}

private struct RepeatableDeleteKeyView: View {
    let key: KeySpec
    let onDelete: () -> Void

    @State private var repeatTask: Task<Void, Never>?
    @State private var isPressed = false

    var body: some View {
        KeyCapSurface(label: key.label, isSpecial: true, highlighted: isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        onDelete()
                        repeatTask?.cancel()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(400))
                            while !Task.isCancelled && isPressed {
                                onDelete()
                                try? await Task.sleep(for: .milliseconds(75))
                            }
                        }
                    }
                    .onEnded { _ in
                        isPressed = false
                        repeatTask?.cancel()
                        repeatTask = nil
                    }
            )
            .accessibilityLabel(key.accessibilityLabel)
    }
}

private struct KeyCapSurface: View {
    let label: String
    let isSpecial: Bool
    let highlighted: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(highlighted
                    ? Color.accentColor.opacity(0.28)
                    : (isSpecial ? KeyCapColors.specialBackground : KeyCapColors.regularBackground))
                .shadow(color: .black.opacity(0.18), radius: 0.5, x: 0, y: 1)
            Text(label)
                .font(.system(size: label.count > 2 ? 14 : 18, weight: .regular))
                .foregroundStyle(.primary)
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
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(UIColor.systemGray3)))
                Spacer()
                Button("⌫", action: onDelete)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(UIColor.systemGray3)))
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
