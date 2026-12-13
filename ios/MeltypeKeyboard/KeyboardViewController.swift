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
    @Published var showingExpandedCandidates: Bool = false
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
    private var cachedHapticsEnabled: Bool = true
    private var cachedHasFullAccess: Bool = false
    private var cachedReturnKeyLabel: String = ReturnKeyLabel.newline.rawValue

    private static let recentEmojiDefaultsKey = "ios.recentEmojis"

    func attach(to controller: KeyboardViewController) {
        self.hostController = controller
        self.proxyWrapper = UITextDocumentProxyWrapper(controller: controller)
        self.needsGlobeKey = controller.needsInputModeSwitchKey
        adapter.clear()
        candidateBar.candidates = []
        candidateBar.selectedIndex = nil

        let hasFullAccess = controller.hasFullAccess
        self.cachedHasFullAccess = hasFullAccess
        self.cachedHapticsEnabled = CoreConfig.hapticsEnabled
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

        if entered {
            cachedHasFullAccess = controller.hasFullAccess
            cachedHapticsEnabled = CoreConfig.hapticsEnabled
            adapter.invalidateContextCache()
        }

        let nextGlobe = controller.needsInputModeSwitchKey
        if needsGlobeKey != nextGlobe {
            needsGlobeKey = nextGlobe
        }
        let proxy = controller.textDocumentProxy
        let kind = Self.mapKeyboardType(proxy.keyboardType ?? .default)
        let mappedReturn = Self.mapReturnKeyType(proxy.returnKeyType ?? .default)
        cachedReturnKeyLabel = mappedReturn.rawValue
        let nextEnterLabel = adapter.isComposing ? "確定" : cachedReturnKeyLabel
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
        } else if entered && newPolicy.startsInAlphanumeric {
            if currentLayout != .qwerty { currentLayout = .qwerty }
            originLetterLayout = .qwerty
        } else if entered && (currentLayout == .symbols || currentLayout == .symbols2) {
            currentLayout = originLetterLayout
        }

        guard let session else {
            applyAutoCapitalizationIfNeeded()
            return
        }
        let facts = currentFacts()
        let event = entered
            ? ImeEventFactory.focusEntered(field: facts)
            : ImeEventFactory.caretMoved(field: facts)
        sendToCore(session: session, eventJSON: event)
        if entered && newPolicy.startsInAlphanumeric && !newPolicy.isPassthrough && adapter.isJapanese {
            let alphaEvent = ImeEventFactory.alphanumericModeSelected(field: currentFacts())
            sendToCore(session: session, eventJSON: alphaEvent)
        }
        applyAutoCapitalizationIfNeeded()
    }

    func handleDisappear() {
        if let session, adapter.isComposing {
            let event = ImeEventFactory.committedByApp(field: currentFacts(), focusLeft: true)
            _ = session.handle(eventJSON: event)
        }
        showingEmoji = false
        showingExpandedCandidates = false
        feedbackGenerator = nil
        adapter.clear()
        candidateBar.candidates = []
        candidateBar.selectedIndex = nil
    }

    func handleMemoryWarning() {
        feedbackGenerator = nil
        KeyCapUIView.clearSymbolCache()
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
            showingExpandedCandidates = false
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
        showingExpandedCandidates = false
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
        applyAutoCapitalizationIfNeeded()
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
        applyAutoCapitalizationIfNeeded()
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
                if adapter.candidates.isEmpty && showingExpandedCandidates {
                    showingExpandedCandidates = false
                }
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
            let nextEnter = adapter.isComposing ? "確定" : cachedReturnKeyLabel
            if enterLabel != nextEnter {
                enterLabel = nextEnter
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
        // フルアクセス不要で iOS の消音スイッチ・キーボードクリック音設定に自動連動する純正クリック音
        UIDevice.current.playInputClick()
        guard cachedHasFullAccess, cachedHapticsEnabled else { return }
        let generator = feedbackGenerator ?? {
            let created = UIImpactFeedbackGenerator(style: .light)
            feedbackGenerator = created
            return created
        }()
        generator.impactOccurred()
        generator.prepare()
    }

    /// QWERTY 英語入力中、アプリの autocapitalizationType に合わせて文頭等を自動で 1 文字大文字にする。
    private func applyAutoCapitalizationIfNeeded() {
        guard currentLayout == .qwerty,
              !adapter.isComposing,
              shiftMode == .off,
              !fieldPolicy.isPassword,
              !fieldPolicy.startsInAlphanumeric,
              !fieldPolicy.traits.contains(FieldPolicy.emailTrait),
              let proxy = hostController?.textDocumentProxy else { return }
        let capType = proxy.autocapitalizationType ?? .none
        guard capType != .none else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        let shouldCapitalize: Bool
        switch capType {
        case .allCharacters:
            shouldCapitalize = true
        case .words:
            shouldCapitalize = before.isEmpty || before.last?.isWhitespace == true || before.last?.isNewline == true
        case .sentences:
            if before.isEmpty || before.last?.isNewline == true {
                shouldCapitalize = true
            } else {
                let trimmed = before.trimmingCharacters(in: .whitespaces)
                shouldCapitalize = trimmed.count < before.count
                    && (trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?"))
            }
        default:
            shouldCapitalize = false
        }
        if shouldCapitalize {
            shiftMode = .oneShot
        }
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
                        isExpanded: model.showingExpandedCandidates,
                        onSelect: { model.selectCandidate($0) },
                        onToggleExpand: {
                            model.showingEmoji = false
                            model.showingExpandedCandidates.toggle()
                        }
                    )

                    if model.showingEmoji {
                        EmojiKeyboardPanel(
                            recents: model.recentEmojis,
                            onSelectEmoji: { model.insertEmoji($0) },
                            onClose: { model.performAction(.emoji) },
                            onDelete: { model.performAction(.delete) }
                        )
                    } else if model.showingExpandedCandidates {
                        ExpandedCandidatesPanel(
                            state: candidateBar,
                            isPadStyle: isPad,
                            onSelect: { model.selectCandidate($0) },
                            onClose: { model.showingExpandedCandidates = false }
                        )
                    } else {
                        FastKeyGridRepresentable(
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
    let isExpanded: Bool
    let onSelect: (CandidateChoice) -> Void
    let onToggleExpand: () -> Void

    var body: some View {
        HStack(spacing: 2) {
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
                .onChange(of: state.candidates.first?.label) { _ in
                    guard let firstId = state.candidates.first?.id,
                          state.selectedIndex == nil || state.selectedIndex == 0 else { return }
                    scrollProxy.scrollTo(firstId, anchor: .leading)
                }
            }

            if state.candidates.count > 3 || isExpanded {
                Button(action: onToggleExpand) {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: isPadStyle ? 15 : 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: isPadStyle ? 36 : 32, height: isPadStyle ? 36 : 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "候補一覧を閉じる" : "すべての候補を表示")
            }
        }
        .frame(height: isPadStyle ? 46 : 40)
    }
}

/// 候補が多いときに盤面エリアへ複数行グリッドで全候補を展開するパネル。
private struct ExpandedCandidatesPanel: View {
    @ObservedObject var state: CandidateBarState
    let isPadStyle: Bool
    let onSelect: (CandidateChoice) -> Void
    let onClose: () -> Void

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: isPadStyle ? 96 : 78), spacing: 6)]
    }

    var body: some View {
        VStack(spacing: 6) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(Array(state.candidates.enumerated()), id: \.element.id) { idx, choice in
                        Button {
                            onSelect(choice)
                        } label: {
                            Text(choice.label)
                                .font(.system(size: isPadStyle ? 18 : 16, weight: idx == state.selectedIndex ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(idx == state.selectedIndex ? KeyCapColors.regularBackground : KeyCapColors.specialBackground)
                                        .shadow(color: KeyCapColors.keyShadow, radius: 0, x: 0, y: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
            }

            HStack {
                Spacer()
                Button("キーボードに戻る", action: onClose)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(KeyCapColors.specialBackground)
                            .shadow(color: KeyCapColors.keyShadow, radius: 0, x: 0, y: 1)
                    )
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
        }
    }
}

/// 最新 iOS / iPadOS (Liquid Glass) に合わせた半透明ガラスカラーパレット (UIKit 用)。
private enum KeyCapUIColors {
    static let keyboardGlassTint = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.08, alpha: 0.30)
            : UIColor(white: 1.0, alpha: 0.24)
    }

    static let regularBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.20)
            : UIColor(white: 1.0, alpha: 0.88)
    }

    static let pressedRegularBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.38)
            : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 0.92)
    }

    static let specialBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.16)
            : UIColor(white: 1.0, alpha: 0.84)
    }

    static let enterBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.26)
            : UIColor(red: 0.70, green: 0.72, blue: 0.76, alpha: 0.72)
    }

    static let secondaryLabel = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.76, alpha: 1.0)
            : UIColor(white: 0.54, alpha: 1.0)
    }

    static let keyBorder = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.15)
            : UIColor(white: 1.0, alpha: 0.75)
    }

    static let keyShadow = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.0, alpha: 0.30)
            : UIColor(white: 0.0, alpha: 0.12)
    }
}

/// SwiftUI コンポーネント (背景・候補バー・絵文字パネル) 向けのカラーと定数。
private enum KeyCapColors {
    /// 素早いタップでも押下時のハイライトが視認できるよう、離した直後に維持する時間 (ms)。
    static let pressHighlightHoldMs = 65
    /// iPadOS 26 / iOS 26 準拠の柔らかくモダンな角丸半径。
    static let padCornerRadius: CGFloat = 11
    static let phoneCornerRadius: CGFloat = 8

    static let keyboardGlassTint = Color(KeyCapUIColors.keyboardGlassTint)
    static let regularBackground = Color(KeyCapUIColors.regularBackground)
    static let specialBackground = Color(KeyCapUIColors.specialBackground)
    static let keyShadow = Color(KeyCapUIColors.keyShadow)
}

/// UIKit ベースの高速マルチタッチキー盤面を SwiftUI へブリッジする View。
private struct FastKeyGridRepresentable: UIViewRepresentable {
    let spec: KeyboardLayoutSpec
    let shiftMode: ShiftMode
    let onAction: (KeyAction) -> Void
    let onSecondaryText: (String) -> Void
    let onSpaceSlide: (Int) -> Void
    let onSpaceVerticalSwipe: () -> Void

    func makeUIView(context: Context) -> FastKeyGridUIView {
        let view = FastKeyGridUIView()
        view.onAction = onAction
        view.onSecondaryText = onSecondaryText
        view.onSpaceSlide = onSpaceSlide
        view.onSpaceVerticalSwipe = onSpaceVerticalSwipe
        view.apply(spec: spec, shiftMode: shiftMode)
        return view
    }

    func updateUIView(_ uiView: FastKeyGridUIView, context: Context) {
        uiView.onAction = onAction
        uiView.onSecondaryText = onSecondaryText
        uiView.onSpaceSlide = onSpaceSlide
        uiView.onSpaceVerticalSwipe = onSpaceVerticalSwipe
        uiView.apply(spec: spec, shiftMode: shiftMode)
    }
}

/// 1 キー分の描画を担う軽量 UIView。
/// ぼかしなしシャドウ + 明示的 shadowPath + CATransaction 無効化により、低負荷かつ 0 フレーム遅延でハイライトする。
private final class KeyCapUIView: UIView {
    private enum ContentAlignment {
        case center
        case bottomLeading
        case bottomTrailing
    }

    private static var symbolCache: [String: UIImage] = [:]

    static func clearSymbolCache() {
        symbolCache.removeAll(keepingCapacity: false)
    }

    private static func cachedSymbol(named name: String, pointSize: CGFloat) -> UIImage? {
        let cacheKey = "\(name)_\(Int(pointSize))"
        if let cached = symbolCache[cacheKey] {
            return cached
        }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let image = UIImage(systemName: name, withConfiguration: config) else { return nil }
        symbolCache[cacheKey] = image
        return image
    }

    private let mainLabelView = UILabel()
    private let secondaryLabelView = UILabel()
    private let iconView = UIImageView()

    private(set) var key: KeySpec
    private var shiftMode: ShiftMode = .off
    private var isPadStyle: Bool = false
    private var isHighlighted: Bool = false
    private var isFlickingDown: Bool = false

    private var highlightGeneration: UInt64 = 0
    private var releaseTimer: Timer?
    private var lastShadowBounds: CGRect = .zero
    private var lastShadowRadius: CGFloat = -1

    init(key: KeySpec, shiftMode: ShiftMode, isPadStyle: Bool) {
        self.key = key
        self.shiftMode = shiftMode
        self.isPadStyle = isPadStyle
        super.init(frame: .zero)

        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .button

        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowOpacity = 1

        mainLabelView.numberOfLines = 1
        mainLabelView.adjustsFontSizeToFitWidth = true
        mainLabelView.minimumScaleFactor = 0.7
        mainLabelView.baselineAdjustment = .alignCenters
        addSubview(mainLabelView)

        secondaryLabelView.numberOfLines = 1
        secondaryLabelView.textAlignment = .center
        addSubview(secondaryLabelView)

        iconView.contentMode = .center
        addSubview(iconView)

        configure(key: key, shiftMode: shiftMode, isPadStyle: isPadStyle, force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(key: KeySpec, shiftMode: ShiftMode, isPadStyle: Bool, force: Bool = false) {
        let changed = force
            || self.key.id != key.id
            || self.key.label != key.label
            || self.key.secondaryLabel != key.secondaryLabel
            || self.key.action != key.action
            || self.key.accessibilityLabel != key.accessibilityLabel
            || self.shiftMode != shiftMode
            || self.isPadStyle != isPadStyle
        guard changed else { return }

        self.key = key
        self.shiftMode = shiftMode
        self.isPadStyle = isPadStyle
        accessibilityLabel = key.accessibilityLabel

        let corner = isPadStyle ? KeyCapColors.padCornerRadius : KeyCapColors.phoneCornerRadius
        if layer.cornerRadius != corner {
            layer.cornerRadius = corner
            lastShadowBounds = .zero
        }

        updateContent()
        updateAppearance()
        setNeedsLayout()
    }

    func setHighlighted(_ highlighted: Bool, delayedRelease: Bool) {
        releaseTimer?.invalidate()
        releaseTimer = nil
        highlightGeneration &+= 1

        if highlighted {
            guard !isHighlighted else { return }
            isHighlighted = true
            updateAppearance()
        } else if delayedRelease && isHighlighted {
            let gen = highlightGeneration
            let timer = Timer(
                timeInterval: Double(KeyCapColors.pressHighlightHoldMs) / 1000.0,
                repeats: false
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.highlightGeneration == gen else { return }
                    self.releaseTimer = nil
                    if self.isHighlighted {
                        self.isHighlighted = false
                        self.updateAppearance()
                    }
                }
            }
            releaseTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            guard isHighlighted else { return }
            isHighlighted = false
            updateAppearance()
        }
    }

    func setFlickingDown(_ flicking: Bool) {
        guard isFlickingDown != flicking else { return }
        isFlickingDown = flicking
        updateContent()
        setNeedsLayout()
    }

    func cancelHighlightImmediately() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        highlightGeneration &+= 1
        let needsUpdate = isHighlighted || isFlickingDown
        isHighlighted = false
        isFlickingDown = false
        if needsUpdate {
            updateContent()
            updateAppearance()
            setNeedsLayout()
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            cancelHighlightImmediately()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateAppearance()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        guard b.width > 0, b.height > 0 else { return }

        let corner = layer.cornerRadius
        if lastShadowBounds != b || lastShadowRadius != corner {
            lastShadowBounds = b
            lastShadowRadius = corner
            layer.shadowPath = UIBezierPath(roundedRect: b, cornerRadius: corner).cgPath
        }

        if isFlickablePad {
            let topPad = min(6, b.height * 0.10)
            let bottomPad = min(8, b.height * 0.12)
            let secHeight = min(isFlickingDown ? 20 : 16, b.height * 0.36)
            let mainHeight = max(14, min(28, b.height - topPad - bottomPad - secHeight))
            secondaryLabelView.frame = CGRect(x: 2, y: topPad, width: b.width - 4, height: secHeight)
            mainLabelView.frame = CGRect(x: 2, y: b.height - bottomPad - mainHeight, width: b.width - 4, height: mainHeight)
            return
        }

        let alignment = contentAlignment
        if !iconView.isHidden {
            switch alignment {
            case .center:
                iconView.frame = b
            case .bottomLeading:
                let size = iconView.sizeThatFits(b.size)
                let x = min(14, max(4, b.width - size.width - 4))
                let y = max(2, b.height - 11 - size.height)
                iconView.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            case .bottomTrailing:
                let size = iconView.sizeThatFits(b.size)
                let x = max(4, b.width - 14 - size.width)
                let y = max(2, b.height - 11 - size.height)
                iconView.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            }
        } else if !mainLabelView.isHidden {
            switch alignment {
            case .center:
                mainLabelView.frame = b.insetBy(dx: 3, dy: 2)
            case .bottomLeading:
                let maxWidth = max(0, b.width - 18)
                let size = mainLabelView.sizeThatFits(CGSize(width: maxWidth, height: b.height))
                let w = min(size.width, maxWidth)
                let h = min(size.height, b.height - 4)
                let y = max(2, b.height - 10 - h)
                mainLabelView.frame = CGRect(x: 14, y: y, width: w, height: h)
            case .bottomTrailing:
                let trailingPad: CGFloat = (isPadStyle && key.action == .space) ? 12 : 14
                let bottomPad: CGFloat = (isPadStyle && key.action == .space) ? 7 : 10
                let maxWidth = max(0, b.width - trailingPad - 4)
                let size = mainLabelView.sizeThatFits(CGSize(width: maxWidth, height: b.height))
                let w = min(size.width, maxWidth)
                let h = min(size.height, b.height - 4)
                let y = max(2, b.height - bottomPad - h)
                mainLabelView.frame = CGRect(x: b.width - trailingPad - w, y: y, width: w, height: h)
            }
        }
    }

    private var isFlickablePad: Bool {
        isPadStyle && key.secondaryLabel != nil && key.action != .space && key.action != .delete
    }

    private var isSpecial: Bool {
        switch key.action {
        case .romaji, .text:
            return key.action == .text("\t")
        case .space:
            return false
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

    private var isActiveShift: Bool {
        key.action == .shift && shiftMode != .off
    }

    private var contentAlignment: ContentAlignment {
        guard isPadStyle else { return .center }
        if key.action == .space || key.action == .delete {
            return .bottomTrailing
        }
        switch key.id {
        case "tab", "lang", "shift", "back_l", "sym2", "sym1", "globe":
            return .bottomLeading
        case "enter", "dismiss":
            return .bottomTrailing
        default:
            return .center
        }
    }

    var popupLabel: String? {
        switch key.action {
        case .romaji, .text:
            let text = displayLabel
            return text.count == 1 && text != "\t" ? text : nil
        default:
            return nil
        }
    }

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
        case .delete:
            return "delete.left"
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

    private func updateContent() {
        if isFlickablePad, let secondary = key.secondaryLabel {
            iconView.isHidden = true
            secondaryLabelView.isHidden = false
            mainLabelView.isHidden = false

            secondaryLabelView.text = secondary
            secondaryLabelView.font = .systemFont(
                ofSize: isFlickingDown ? 16 : 12,
                weight: isFlickingDown ? .medium : .regular
            )
            secondaryLabelView.textColor = isFlickingDown ? .label : KeyCapUIColors.secondaryLabel

            mainLabelView.text = displayLabel
            mainLabelView.font = .systemFont(ofSize: 24, weight: .regular)
            mainLabelView.textAlignment = .center
            mainLabelView.textColor = isFlickingDown
                ? UIColor.secondaryLabel.withAlphaComponent(0.4)
                : .label
            return
        }

        secondaryLabelView.isHidden = true
        let fg: UIColor = isCommitAction ? .white : .label

        if let symbol = sfSymbolName {
            iconView.isHidden = false
            mainLabelView.isHidden = true
            let pointSize: CGFloat = isPadStyle ? 20 : 17
            iconView.image = Self.cachedSymbol(named: symbol, pointSize: pointSize)
            iconView.tintColor = fg
        } else {
            iconView.isHidden = true
            mainLabelView.isHidden = false
            let text = displayLabel
            mainLabelView.text = text
            if key.action == .space {
                if isPadStyle {
                    mainLabelView.font = .systemFont(ofSize: 13, weight: .regular)
                    mainLabelView.textColor = KeyCapUIColors.secondaryLabel
                    mainLabelView.textAlignment = .right
                } else {
                    mainLabelView.font = .systemFont(ofSize: 15, weight: .regular)
                    mainLabelView.textColor = fg
                    mainLabelView.textAlignment = .center
                }
            } else {
                let fontSize: CGFloat = isPadStyle
                    ? (text.count > 2 ? 16 : 22)
                    : (text.count > 2 ? 14 : 20)
                mainLabelView.font = .systemFont(ofSize: fontSize, weight: .regular)
                mainLabelView.textColor = fg
                switch contentAlignment {
                case .center:
                    mainLabelView.textAlignment = .center
                case .bottomLeading:
                    mainLabelView.textAlignment = .left
                case .bottomTrailing:
                    mainLabelView.textAlignment = .right
                }
            }
        }
    }

    private func updateAppearance() {
        let fill: UIColor
        if isCommitAction {
            fill = UIColor.tintColor.withAlphaComponent(isHighlighted ? 0.65 : 0.88)
        } else if isActiveShift || isHighlighted {
            fill = KeyCapUIColors.pressedRegularBackground
        } else if isEnterKey {
            fill = KeyCapUIColors.enterBackground
        } else {
            fill = isSpecial ? KeyCapUIColors.specialBackground : KeyCapUIColors.regularBackground
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = fill
        layer.borderColor = KeyCapUIColors.keyBorder.resolvedColor(with: traitCollection).cgColor
        layer.shadowColor = KeyCapUIColors.keyShadow.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

/// iPhone コンパクト盤面で押下中の文字キーを親指の上に拡大表示する軽量ポップアップ。
private final class KeyPopupUIView: UIView {
    private let labelView = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.shadowOpacity = 0.25

        labelView.font = .systemFont(ofSize: 30, weight: .regular)
        labelView.textAlignment = .center
        addSubview(labelView)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(text: String, above keyFrame: CGRect, in containerBounds: CGRect) {
        labelView.text = text
        let width = max(keyFrame.width + 14, 44)
        let height: CGFloat = 50
        let x = max(2, min(containerBounds.width - width - 2, keyFrame.midX - width / 2))
        // 上段キーでもキーボード上端 (候補バーの高さ分) で切れないようにクランプする
        let y = max(-38, keyFrame.minY - height - 4)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = CGRect(x: x, y: y, width: width, height: height)
        labelView.frame = bounds
        updateColors()
        isHidden = false
        CATransaction.commit()
    }

    func hide() {
        guard !isHidden else { return }
        isHidden = true
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateColors()
        }
    }

    private func updateColors() {
        backgroundColor = KeyCapUIColors.regularBackground.resolvedColor(with: traitCollection)
        labelView.textColor = .label
        layer.borderColor = KeyCapUIColors.keyBorder.resolvedColor(with: traitCollection).cgColor
        layer.shadowColor = UIColor.black.cgColor
    }
}

/// マルチタッチ同時打鍵・即時ハイライト・スライド追従・Space ジェスチャ・Delete 加速リピートを 1 つの UIView で直接処理する高速キー盤面。
private final class FastKeyGridUIView: UIView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
    private struct LayoutStructureSignature: Equatable {
        let isPadStyle: Bool
        let rowKeyIds: [[String]]
        let leadingIndents: [Double]
        let trailingIndents: [Double]
    }

    private struct RowLayoutEntry {
        let leadingIndentWeight: Double
        let trailingIndentWeight: Double
        let weights: [Double]
        let keyIndices: [Int]
    }

    @MainActor
    private final class ActiveTouch {
        var keyIndex: Int
        var startPoint: CGPoint
        var isFlickingDown: Bool = false
        var isEnded: Bool = false
        var spaceTracker: SpaceGestureTracker?
        var spaceLongPressTimer: Timer?
        var deleteDelayTimer: Timer?
        var deleteRepeatTimer: Timer?
        var deleteRepeatCount: Int = 0

        init(keyIndex: Int, startPoint: CGPoint) {
            self.keyIndex = keyIndex
            self.startPoint = startPoint
        }

        func invalidateTimers() {
            spaceLongPressTimer?.invalidate()
            spaceLongPressTimer = nil
            deleteDelayTimer?.invalidate()
            deleteDelayTimer = nil
            deleteRepeatTimer?.invalidate()
            deleteRepeatTimer = nil
        }
    }

    var onAction: ((KeyAction) -> Void)?
    var onSecondaryText: ((String) -> Void)?
    var onSpaceSlide: ((Int) -> Void)?
    var onSpaceVerticalSwipe: (() -> Void)?

    private var isPadStyle: Bool = false
    private var structureSignature: LayoutStructureSignature?
    private var rowEntries: [RowLayoutEntry] = []
    private var keyViews: [KeyCapUIView] = []
    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]
    private let popupView = KeyPopupUIView()

    private static let flickThreshold: CGFloat = 18

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        addSubview(popupView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(spec: KeyboardLayoutSpec, shiftMode: ShiftMode) {
        let sig = LayoutStructureSignature(
            isPadStyle: spec.isPadStyle,
            rowKeyIds: spec.rowSpecs.map { $0.keys.map(\.id) },
            leadingIndents: spec.rowSpecs.map(\.leadingIndentWeight),
            trailingIndents: spec.rowSpecs.map(\.trailingIndentWeight)
        )

        if sig == structureSignature {
            // 構造が同一 (Shift 切替や Enter の「改行」↔「確定」など) なら
            // 既存 KeyCapUIView を in-place 更新し、進行中のマルチタッチを一切途切れさせない。
            var flatIndex = 0
            for rowSpec in spec.rowSpecs {
                for key in rowSpec.keys {
                    if flatIndex < keyViews.count {
                        keyViews[flatIndex].configure(
                            key: key,
                            shiftMode: shiftMode,
                            isPadStyle: spec.isPadStyle
                        )
                    }
                    flatIndex += 1
                }
            }
            return
        }

        // レイアウト構造が変わった場合のみ再構築
        cancelAllTouches()
        for view in keyViews {
            view.removeFromSuperview()
        }
        keyViews.removeAll(keepingCapacity: true)
        rowEntries.removeAll(keepingCapacity: true)

        self.isPadStyle = spec.isPadStyle
        self.structureSignature = sig

        for rowSpec in spec.rowSpecs {
            var indices: [Int] = []
            var weights: [Double] = []
            indices.reserveCapacity(rowSpec.keys.count)
            weights.reserveCapacity(rowSpec.keys.count)
            for key in rowSpec.keys {
                let cap = KeyCapUIView(key: key, shiftMode: shiftMode, isPadStyle: spec.isPadStyle)
                addSubview(cap)
                indices.append(keyViews.count)
                weights.append(key.widthWeight)
                keyViews.append(cap)
            }
            rowEntries.append(RowLayoutEntry(
                leadingIndentWeight: rowSpec.leadingIndentWeight,
                trailingIndentWeight: rowSpec.trailingIndentWeight,
                weights: weights,
                keyIndices: indices
            ))
        }
        bringSubviewToFront(popupView)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        guard b.width > 0, b.height > 0, !rowEntries.isEmpty else { return }

        let rowSpacing: CGFloat = isPadStyle ? 10 : 9
        let keySpacing: CGFloat = isPadStyle ? 8 : 6
        let rowCount = rowEntries.count
        let totalRowSpacing = rowSpacing * CGFloat(max(0, rowCount - 1))
        let rowHeight = max(0, (b.height - totalRowSpacing) / CGFloat(rowCount))

        for (rowIdx, row) in rowEntries.enumerated() {
            guard !row.keyIndices.isEmpty else { continue }
            let y = CGFloat(rowIdx) * (rowHeight + rowSpacing)
            let keysWeight = row.weights.reduce(0.0, +)
            let totalWeight = keysWeight + row.leadingIndentWeight + row.trailingIndentWeight
            let totalKeySpacing = keySpacing * CGFloat(max(0, row.keyIndices.count - 1))
            let usableWidth = max(0, b.width - totalKeySpacing)
            let indentWidth = totalWeight > 0 ? usableWidth * CGFloat(row.leadingIndentWeight / totalWeight) : 0
            var x = indentWidth

            for (pos, keyIdx) in row.keyIndices.enumerated() {
                let weight = row.weights[pos]
                let w = totalWeight > 0 ? usableWidth * CGFloat(weight / totalWeight) : 0
                keyViews[keyIdx].frame = CGRect(x: x, y: y, width: w, height: rowHeight)
                x += w + keySpacing
            }
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            cancelAllTouches()
        }
    }

    // MARK: - Multi-Touch Handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let pt = touch.location(in: self)
            guard let idx = keyIndex(at: pt) else { continue }
            let id = ObjectIdentifier(touch)
            let active = ActiveTouch(keyIndex: idx, startPoint: pt)
            activeTouches[id] = active

            let cap = keyViews[idx]
            cap.setHighlighted(true, delayedRelease: false)
            showPopupIfNeeded(for: cap)

            switch cap.key.action {
            case .delete:
                onAction?(.delete)
                scheduleDeleteRepeat(for: active)
            case .space:
                var tracker = SpaceGestureTracker()
                let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                tracker.begin(x: Double(pt.x), y: Double(pt.y), timeMs: nowMs)
                active.spaceTracker = tracker
                let timer = Timer(
                    timeInterval: Double(SpaceGestureTracker.longPressMs) / 1000.0,
                    repeats: false
                ) { [weak active] _ in
                    MainActor.assumeIsolated {
                        guard let active, !active.isEnded else { return }
                        let t = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                        _ = active.spaceTracker?.activateLongPress(timeMs: t)
                    }
                }
                active.spaceLongPressTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            default:
                break
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let active = activeTouches[id],
                  active.keyIndex < keyViews.count else { continue }
            let pt = touch.location(in: self)
            let cap = keyViews[active.keyIndex]

            switch cap.key.action {
            case .space:
                if let steps = active.spaceTracker?.move(x: Double(pt.x), y: Double(pt.y)), steps != 0 {
                    onSpaceSlide?(steps)
                }
            case .delete:
                break
            default:
                if isPadStyle && cap.key.secondaryLabel != nil {
                    let dx = pt.x - active.startPoint.x
                    let dy = pt.y - active.startPoint.y
                    let flick = Self.isDownwardFlick(dx: dx, dy: dy)
                    if active.isFlickingDown != flick {
                        active.isFlickingDown = flick
                        cap.setFlickingDown(flick)
                    }
                } else if Self.isSlideTrackable(cap.key.action),
                          let nextIdx = keyIndex(at: pt),
                          nextIdx != active.keyIndex,
                          Self.isSlideTrackable(keyViews[nextIdx].key.action) {
                    let prevIdx = active.keyIndex
                    active.keyIndex = nextIdx
                    active.startPoint = pt
                    let hasOtherTouchOnPrev = activeTouches.values.contains { $0 !== active && $0.keyIndex == prevIdx }
                    if !hasOtherTouchOnPrev {
                        keyViews[prevIdx].setHighlighted(false, delayedRelease: false)
                    }
                    let nextCap = keyViews[nextIdx]
                    nextCap.setHighlighted(true, delayedRelease: false)
                    showPopupIfNeeded(for: nextCap)
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        // コールバック内でレイアウト再構築 (cancelAllTouches) が走っても安全なよう、
        // 先に対象タッチの状態を回収・終了してからコールバックを実行する。
        enum PendingCallback {
            case action(KeyAction)
            case secondary(String)
            case spaceVerticalSwipe
        }
        var callbacks: [PendingCallback] = []

        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let active = activeTouches.removeValue(forKey: id) else { continue }
            active.isEnded = true
            active.invalidateTimers()

            guard active.keyIndex < keyViews.count else { continue }
            let cap = keyViews[active.keyIndex]
            let key = cap.key
            let pt = touch.location(in: self)
            let hasOtherTouchOnSameKey = activeTouches.values.contains { $0.keyIndex == active.keyIndex }

            switch key.action {
            case .delete:
                if !hasOtherTouchOnSameKey {
                    cap.setHighlighted(false, delayedRelease: true)
                }
            case .space:
                let outcome = active.spaceTracker?.end() ?? .normalTap
                if !hasOtherTouchOnSameKey {
                    cap.setHighlighted(false, delayedRelease: true)
                }
                switch outcome {
                case .normalTap:
                    callbacks.append(.action(.space))
                case .verticalLanguageSwipe:
                    callbacks.append(.spaceVerticalSwipe)
                case .consumedHorizontalSlide:
                    break
                }
            default:
                let dx = pt.x - active.startPoint.x
                let dy = pt.y - active.startPoint.y
                if isPadStyle, let secondary = key.secondaryLabel {
                    let didFlick = Self.isDownwardFlick(dx: dx, dy: dy)
                    let cancelled = !didFlick && (abs(dx) > 65 || dy < -50)
                    cap.setFlickingDown(false)
                    if !hasOtherTouchOnSameKey {
                        cap.setHighlighted(false, delayedRelease: !cancelled)
                    }
                    if didFlick {
                        callbacks.append(.secondary(secondary))
                    } else if !cancelled {
                        callbacks.append(.action(key.action))
                    }
                } else {
                    let cancelled = abs(dx) > 65 || abs(dy) > 65
                    if !hasOtherTouchOnSameKey {
                        cap.setHighlighted(false, delayedRelease: !cancelled)
                    }
                    if !cancelled {
                        callbacks.append(.action(key.action))
                    }
                }
            }
        }

        if activeTouches.isEmpty {
            popupView.hide()
        }

        for callback in callbacks {
            switch callback {
            case .action(let action):
                onAction?(action)
            case .secondary(let text):
                onSecondaryText?(text)
            case .spaceVerticalSwipe:
                onSpaceVerticalSwipe?()
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let active = activeTouches.removeValue(forKey: id) else { continue }
            active.isEnded = true
            active.invalidateTimers()
            active.spaceTracker?.cancel()

            guard active.keyIndex < keyViews.count else { continue }
            let cap = keyViews[active.keyIndex]
            let hasOtherTouchOnSameKey = activeTouches.values.contains { $0.keyIndex == active.keyIndex }
            if !hasOtherTouchOnSameKey {
                cap.setFlickingDown(false)
                cap.setHighlighted(false, delayedRelease: false)
            }
        }
        if activeTouches.isEmpty {
            popupView.hide()
        }
    }

    private func scheduleDeleteRepeat(for active: ActiveTouch) {
        let delayTimer = Timer(timeInterval: 0.40, repeats: false) { [weak self, weak active] _ in
            MainActor.assumeIsolated {
                guard let self, let active, !active.isEnded else { return }
                active.deleteDelayTimer = nil
                active.deleteRepeatCount = 0
                self.onAction?(.delete)
                self.startDeleteRepeatTimer(for: active, interval: 0.075, accelerateAfter: 20)
            }
        }
        active.deleteDelayTimer = delayTimer
        RunLoop.main.add(delayTimer, forMode: .common)
    }

    private func startDeleteRepeatTimer(for active: ActiveTouch, interval: TimeInterval, accelerateAfter: Int?) {
        active.deleteRepeatTimer?.invalidate()
        let repeatTimer = Timer(timeInterval: interval, repeats: true) { [weak self, weak active] timer in
            let shouldStop = MainActor.assumeIsolated { () -> Bool in
                guard let self, let active, !active.isEnded else {
                    return true
                }
                self.onAction?(.delete)
                active.deleteRepeatCount += 1
                if let threshold = accelerateAfter, active.deleteRepeatCount >= threshold {
                    self.startDeleteRepeatTimer(for: active, interval: 0.035, accelerateAfter: nil)
                    return true
                }
                return false
            }
            if shouldStop {
                timer.invalidate()
            }
        }
        active.deleteRepeatTimer = repeatTimer
        RunLoop.main.add(repeatTimer, forMode: .common)
    }

    private func cancelAllTouches() {
        for active in activeTouches.values {
            active.isEnded = true
            active.invalidateTimers()
            active.spaceTracker?.cancel()
        }
        activeTouches.removeAll()
        popupView.hide()
        for cap in keyViews {
            cap.cancelHighlightImmediately()
        }
    }

    private func showPopupIfNeeded(for cap: KeyCapUIView) {
        guard !isPadStyle, let text = cap.popupLabel else {
            popupView.hide()
            return
        }
        popupView.show(text: text, above: cap.frame, in: bounds)
    }

    private static func isSlideTrackable(_ action: KeyAction) -> Bool {
        switch action {
        case .romaji, .text:
            return action != .text("\t")
        default:
            return false
        }
    }

    private func keyIndex(at point: CGPoint) -> Int? {
        for i in 0..<keyViews.count {
            if keyViews[i].frame.contains(point) {
                return i
            }
        }
        // キー間のわずかな隙間 (6〜8pt) に指が落ちた場合は最寄りのキーへフォールバックする
        var bestIdx: Int?
        var bestDistSq: CGFloat = .greatestFiniteMagnitude
        for i in 0..<keyViews.count {
            let frame = keyViews[i].frame
            guard frame.insetBy(dx: -8, dy: -8).contains(point) else { continue }
            let dx = point.x - frame.midX
            let dy = point.y - frame.midY
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestIdx = i
            }
        }
        return bestIdx
    }

    private static func isDownwardFlick(dx: CGFloat, dy: CGFloat) -> Bool {
        dy >= flickThreshold && dy > abs(dx) * 0.9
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
