// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Darwin
import MeltypeCoreKit
import SwiftUI
import UIKit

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

@MainActor
final class KeyboardPresentationModel: ObservableObject {
    @Published var currentLayout: LayoutId = .romaji
    @Published var originLetterLayout: LayoutId = .romaji
    @Published var shiftMode: ShiftMode = .off
    @Published var showingEmoji: Bool = false
    @Published var candidates: [CandidateChoice] = []
    @Published var selectedCandidateIndex: Int?
    @Published var isJapaneseMode: Bool = true
    @Published var needsGlobeKey: Bool = true
    @Published var coreError: Bool = false
    @Published var recentEmojis: [String] = []

    weak var hostController: KeyboardViewController?
    private let adapter = CoreInputAdapter()
    private var session: MeltypeCoreSession?
    private var proxyWrapper: UITextDocumentProxyWrapper?
    private var fieldPolicy = FieldPolicy(traits: [], startsOnSymbols: false)
    private var lastShiftTapTime: TimeInterval = 0
    private var isApplyingInternalEdit = false
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    private static let recentEmojiDefaultsKey = "ios.recentEmojis"

    func attach(to controller: KeyboardViewController) {
        self.hostController = controller
        self.proxyWrapper = UITextDocumentProxyWrapper(controller: controller)
        self.needsGlobeKey = controller.needsInputModeSwitchKey

        let hasFullAccess = controller.hasFullAccess
        let dataDir = CoreConfig.resolveDataDirectory(hasFullAccess: hasFullAccess)

        Self.initializeBundledMozcIfPresent(userProfileDir: dataDir.path)
        let ok = MeltypeCoreSession.initializeProcessIfNeeded(dataDirectoryURL: dataDir)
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
        needsGlobeKey = controller.needsInputModeSwitchKey
        let proxy = controller.textDocumentProxy
        let kind = Self.mapKeyboardType(proxy.keyboardType ?? .default)
        let newPolicy = FieldPolicy.evaluate(
            isSecureTextEntry: proxy.isSecureTextEntry ?? false,
            keyboardKind: kind
        )
        fieldPolicy = newPolicy

        if newPolicy.startsOnSymbols {
            currentLayout = .symbols
        } else if newPolicy.isPassthrough {
            currentLayout = .qwerty
            originLetterLayout = .qwerty
        } else if entered && (currentLayout == .symbols || currentLayout == .symbols2) {
            currentLayout = originLetterLayout
        }

        guard let session, !isApplyingInternalEdit else { return }
        let facts = currentFacts()
        let event = entered
            ? ImeEventFactory.focusEntered(field: facts)
            : ImeEventFactory.caretMoved(field: facts)
        sendToCore(session: session, eventJSON: event)
    }

    func performAction(_ action: KeyAction) {
        triggerHapticIfEnabled()
        switch action {
        case .nextInputMode:
            hostController?.advanceToNextInputMode()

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
            handleCharacterInput(String(ch), viaCoreIfPossible: true)

        case .text(let str):
            handleCharacterInput(str, viaCoreIfPossible: currentLayout == .romaji)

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
        }
    }

    func toggleLanguageMode() {
        showingEmoji = false
        if fieldPolicy.isPassthrough {
            currentLayout = .qwerty
            originLetterLayout = .qwerty
            isJapaneseMode = false
            return
        }
        if let session {
            let event = ImeEventFactory.modeToggleRequested(field: currentFacts())
            sendToCore(session: session, eventJSON: event)
        } else {
            isJapaneseMode.toggle()
        }
        let target: LayoutId = isJapaneseMode ? .romaji : .qwerty
        currentLayout = target
        originLetterLayout = target
    }

    private func handleCharacterInput(_ raw: String, viaCoreIfPossible: Bool) {
        let text = shiftMode.isUppercase ? raw.uppercased() : raw
        let wasUppercase = shiftMode.isUppercase
        shiftMode.consumeAfterCharacter()

        if !fieldPolicy.isPassthrough, viaCoreIfPossible, let session,
           text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first {
            let event = ImeEventFactory.characterKey(scalar, shift: wasUppercase, field: currentFacts())
            sendToCore(session: session, eventJSON: event)
            return
        }

        commitPendingCompositionIfNeeded()
        isApplyingInternalEdit = true
        proxyWrapper?.insertText(text)
        isApplyingInternalEdit = false
    }

    private func handleSpaceTap() {
        if !fieldPolicy.isPassthrough, let session {
            let event = ImeEventFactory.virtualKey(ImeEventFactory.vkSpace, field: currentFacts())
            if sendToCore(session: session, eventJSON: event) {
                return
            }
        }
        isApplyingInternalEdit = true
        proxyWrapper?.insertText(" ")
        isApplyingInternalEdit = false
    }

    private func handleDeleteTap() {
        if adapter.isComposing, let session {
            let event = ImeEventFactory.virtualKey(ImeEventFactory.vkBack, field: currentFacts())
            if sendToCore(session: session, eventJSON: event) {
                return
            }
        }
        isApplyingInternalEdit = true
        proxyWrapper?.deleteBackward()
        isApplyingInternalEdit = false
    }

    private func handleEnterTap() {
        if adapter.isComposing, let session {
            let event = ImeEventFactory.virtualKey(ImeEventFactory.vkReturn, field: currentFacts())
            if sendToCore(session: session, eventJSON: event) {
                return
            }
        }
        isApplyingInternalEdit = true
        proxyWrapper?.insertText("\n")
        isApplyingInternalEdit = false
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
        isApplyingInternalEdit = true
        defer { isApplyingInternalEdit = false }
        do {
            let consumed = try adapter.apply(json: reply, to: proxyWrapper)
            candidates = adapter.candidates
            selectedCandidateIndex = adapter.selectedCandidateIndex
            isJapaneseMode = adapter.isJapanese
            if currentLayout == .romaji || currentLayout == .qwerty {
                let desired: LayoutId = isJapaneseMode ? .romaji : .qwerty
                currentLayout = desired
                originLetterLayout = desired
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
        feedback.impactOccurred()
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

    /// バンドル内に mozc.data があり、C++ 側 meltype_mozc_ios_init がリンクされている場合に初期化する。
    private static func initializeBundledMozcIfPresent(userProfileDir: String) {
        typealias MozcInitFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
        guard let mozcDataPath = Bundle.main.path(forResource: "mozc", ofType: "data"),
              let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2),
              let sym = dlsym(rtldDefault, "meltype_mozc_ios_init") else {
            return
        }
        let initFn = unsafeBitCast(sym, to: MozcInitFn.self)
        _ = mozcDataPath.withCString { dataPtr in
            userProfileDir.withCString { profilePtr in
                initFn(dataPtr, profilePtr)
            }
        }
    }
}

public final class KeyboardViewController: UIInputViewController {
    private let model = KeyboardPresentationModel()
    private var hostingController: UIHostingController<KeyboardRootView>?

    override public func viewDidLoad() {
        super.viewDidLoad()
        model.attach(to: self)

        let rootView = KeyboardRootView(model: model)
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
            .frame(height: 220)
        } else {
            VStack(spacing: 4) {
                CandidateBarView(
                    candidates: model.candidates,
                    selectedIndex: model.selectedCandidateIndex,
                    isJapaneseMode: model.isJapaneseMode,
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
                    KeyGridView(model: model)
                }
            }
            .padding(.horizontal, 3)
            .padding(.top, 4)
            .padding(.bottom, 4)
            .frame(height: 256)
        }
    }
}

private struct CandidateBarView: View {
    let candidates: [CandidateChoice]
    let selectedIndex: Int?
    let isJapaneseMode: Bool
    let onSelect: (CandidateChoice) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if candidates.isEmpty {
                    Text(isJapaneseMode ? "あ Meltype" : "A Meltype")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                } else {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, choice in
                        Button {
                            onSelect(choice)
                        } label: {
                            Text(choice.label)
                                .font(.system(size: 16))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(idx == selectedIndex ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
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

private struct KeyGridView: View {
    @ObservedObject var model: KeyboardPresentationModel

    var body: some View {
        let spec = KeyLayouts.layout(
            for: model.currentLayout,
            needsGlobeKey: model.needsGlobeKey,
            originLetterLayout: model.originLetterLayout
        )
        VStack(spacing: 6) {
            ForEach(Array(spec.rows.enumerated()), id: \.offset) { _, row in
                GeometryReader { geo in
                    let totalWeight = row.reduce(0.0) { $0 + $1.widthWeight }
                    let spacing: CGFloat = 5
                    let availableWidth = max(0, geo.size.width - spacing * CGFloat(max(0, row.count - 1)))
                    HStack(spacing: spacing) {
                        ForEach(row) { key in
                            let w = availableWidth * CGFloat(key.widthWeight / totalWeight)
                            KeyCapView(key: key, model: model)
                                .frame(width: w, height: geo.size.height)
                        }
                    }
                }
            }
        }
    }
}

private struct KeyCapView: View {
    let key: KeySpec
    @ObservedObject var model: KeyboardPresentationModel

    @State private var spaceTracker = SpaceGestureTracker()
    @State private var longPressTask: Task<Void, Never>?
    @State private var isPressed = false

    private var displayLabel: String {
        switch key.action {
        case .romaji, .text:
            if key.label.count == 1, model.shiftMode.isUppercase {
                return key.label.uppercased()
            }
            return key.label
        case .shift:
            return model.shiftMode == .capsLock ? "⇪" : "⇧"
        default:
            return key.label
        }
    }

    private var isSpecialKey: Bool {
        switch key.action {
        case .romaji, .text, .space:
            return false
        default:
            return true
        }
    }

    var body: some View {
        Group {
            if key.action == .space {
                spaceKeyBody
            } else if key.action == .delete {
                repeatableDeleteBody
            } else {
                Button {
                    model.performAction(key.action)
                } label: {
                    keyBackground(highlighted: isSpecialKey && key.action == .shift && model.shiftMode != .off)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityLabel(key.accessibilityLabel)
    }

    private var spaceKeyBody: some View {
        keyBackground(highlighted: isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isPressed {
                            isPressed = true
                            let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                            spaceTracker.begin(
                                x: value.startLocation.x,
                                y: value.startLocation.y,
                                timeMs: nowMs
                            )
                            longPressTask?.cancel()
                            longPressTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(SpaceGestureTracker.longPressMs))
                                guard !Task.isCancelled else { return }
                                let t = Int64(ProcessInfo.processInfo.systemUptime * 1000)
                                _ = spaceTracker.activateLongPress(timeMs: t)
                            }
                        } else {
                            let steps = spaceTracker.move(x: value.location.x, y: value.location.y)
                            if steps != 0 {
                                model.handleSpaceHorizontalSteps(steps)
                            }
                        }
                    }
                    .onEnded { _ in
                        isPressed = false
                        longPressTask?.cancel()
                        longPressTask = nil
                        switch spaceTracker.end() {
                        case .normalTap:
                            model.performAction(.space)
                        case .verticalLanguageSwipe:
                            model.toggleLanguageMode()
                        case .consumedHorizontalSlide:
                            break
                        }
                    }
            )
    }

    private var repeatableDeleteBody: some View {
        keyBackground(highlighted: isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        model.performAction(.delete)
                        longPressTask?.cancel()
                        longPressTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(400))
                            while !Task.isCancelled && isPressed {
                                model.performAction(.delete)
                                try? await Task.sleep(for: .milliseconds(75))
                            }
                        }
                    }
                    .onEnded { _ in
                        isPressed = false
                        longPressTask?.cancel()
                        longPressTask = nil
                    }
            )
    }

    private func keyBackground(highlighted: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(highlighted
                    ? Color.accentColor.opacity(0.28)
                    : (isSpecialKey ? Color(UIColor.systemGray3) : Color(UIColor.systemBackground)))
                .shadow(color: .black.opacity(0.18), radius: 0.5, x: 0, y: 1)
            Text(displayLabel)
                .font(.system(size: key.label.count > 2 ? 14 : 18, weight: .regular))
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

    var body: some View {
        VStack(spacing: 6) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(Array((recents + Self.presetEmojis).enumerated()), id: \.offset) { _, emoji in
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
