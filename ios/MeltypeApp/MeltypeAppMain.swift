// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import MeltypeCoreKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct MeltypeAppMain: App {
    var body: some Scene {
        WindowGroup {
            MainSettingsView()
        }
    }
}

struct UserDictDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let content = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = content
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var liveConversion: Bool
    @Published var fullWidthSpace: Bool
    @Published var hapticsEnabled: Bool
    @Published var keyboardHeightScale: Double
    @Published var sampleText: String = ""
    @Published var words: [UserWordEntry] = []
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    private let dataDir: URL
    private let config: CoreConfig
    private let dictionaryClient: UserDictionaryClient

    init() {
        let dir = CoreConfig.resolveDataDirectory(hasFullAccess: true)
        self.dataDir = dir
        self.config = CoreConfig(directoryURL: dir)
        _ = MeltypeCoreSession.initializeProcessIfNeeded(dataDirectoryURL: dir)
        self.dictionaryClient = UserDictionaryClient(dataDirectoryURL: dir)
        self.liveConversion = config.liveConversion
        self.fullWidthSpace = config.fullWidthSpace
        self.hapticsEnabled = CoreConfig.hapticsEnabled
        self.keyboardHeightScale = CoreConfig.keyboardHeightScale
        reloadDictionary()
    }

    func updateLiveConversion(_ enabled: Bool) {
        liveConversion = enabled
        config.liveConversion = enabled
    }

    func updateFullWidthSpace(_ enabled: Bool) {
        fullWidthSpace = enabled
        config.fullWidthSpace = enabled
    }

    func updateHaptics(_ enabled: Bool) {
        hapticsEnabled = enabled
        CoreConfig.hapticsEnabled = enabled
    }

    func updateKeyboardHeightScale(_ scale: Double) {
        let clamped = CoreConfig.clampKeyboardHeightScale((scale * 20).rounded() / 20)
        keyboardHeightScale = clamped
        CoreConfig.keyboardHeightScale = clamped
    }

    func previewHiragana(_ input: String) -> String {
        dictionaryClient.toHiragana(input)
    }

    func reloadDictionary() {
        let res = dictionaryClient.list()
        if let list = res.words {
            words = list
            errorMessage = res.error
        } else {
            words = []
            errorMessage = res.error
        }
    }

    func addWord(reading: String, word: String) -> Bool {
        statusMessage = nil
        let res = dictionaryClient.add(reading: reading, word: word)
        if let list = res.words {
            words = list
        }
        errorMessage = res.error
        return res.error == nil
    }

    func editWord(target: UserWordEntry, reading: String, word: String) -> Bool {
        statusMessage = nil
        let res = dictionaryClient.edit(target: target, reading: reading, word: word)
        if let list = res.words {
            words = list
        }
        errorMessage = res.error
        return res.error == nil
    }

    func removeWords(at offsets: IndexSet) {
        statusMessage = nil
        for idx in offsets {
            guard idx < words.count else { continue }
            let res = dictionaryClient.remove(target: words[idx])
            if let list = res.words {
                words = list
            }
            errorMessage = res.error
        }
    }

    func exportDocument() -> UserDictDocument {
        let header = "# Meltype ユーザー辞書: 1 行に「読み<Tab>単語」"
        let lines = words.map { w in
            if !w.category.isEmpty {
                return "\(w.reading)\t\(w.word)\t\(w.pos)\t\(w.category)"
            }
            return w.pos == "名詞" ? "\(w.reading)\t\(w.word)" : "\(w.reading)\t\(w.word)\t\(w.pos)"
        }
        return UserDictDocument(text: ([header] + lines).joined(separator: "\n") + "\n")
    }

    func importUserDict(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            errorMessage = "UTF-8 のテキストファイルを読み込めませんでした。"
            return
        }
        var added = 0
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("!") { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2 else { continue }
            let res = dictionaryClient.add(reading: fields[0], word: fields[1])
            if let list = res.words { words = list }
            if res.error == nil { added += 1 }
        }
        errorMessage = nil
        statusMessage = "\(added) 語を取り込みました。"
    }
}

struct MainSettingsView: View {
    private struct HeightPreset: Identifiable {
        let id: String
        let scale: Double
    }

    private static let heightPresets: [HeightPreset] = [
        HeightPreset(id: "小", scale: 0.85),
        HeightPreset(id: "標準", scale: 1.0),
        HeightPreset(id: "大", scale: 1.15),
        HeightPreset(id: "特大", scale: 1.30),
    ]

    @StateObject private var model = SettingsViewModel()

    var body: some View {
        NavigationStack {
            Form {
                Section("セットアップ") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. 「設定」→「一般」→「キーボード」→「キーボード」を開く")
                        Text("2. 「新しいキーボードを追加...」から「Meltype」を選ぶ")
                        Text("3. 設定やユーザー辞書を共有する場合は「フルアクセスを許可」をオンにする")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    Button("iOS の設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }

                Section("試し打ち") {
                    TextField("ここをタップして Meltype に切り替え", text: $model.sampleText)
                }

                Section("入力と変換") {
                    Toggle("ライブ変換", isOn: Binding(
                        get: { model.liveConversion },
                        set: { model.updateLiveConversion($0) }
                    ))
                    Toggle("全角スペースを入力", isOn: Binding(
                        get: { model.fullWidthSpace },
                        set: { model.updateFullWidthSpace($0) }
                    ))
                    Toggle("キー操作の触覚フィードバック", isOn: Binding(
                        get: { model.hapticsEnabled },
                        set: { model.updateHaptics($0) }
                    ))
                }

                Section("キーボードの高さ") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("サイズ倍率")
                            Spacer()
                            Text("\(Int((model.keyboardHeightScale * 100).rounded()))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { model.keyboardHeightScale },
                                set: { model.updateKeyboardHeightScale($0) }
                            ),
                            in: CoreConfig.minKeyboardHeightScale...CoreConfig.maxKeyboardHeightScale,
                            step: 0.05
                        )
                        HStack(spacing: 8) {
                            ForEach(Self.heightPresets) { preset in
                                let isSelected = abs(model.keyboardHeightScale - preset.scale) < 0.01
                                if isSelected {
                                    Button(preset.id) { model.updateKeyboardHeightScale(preset.scale) }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                } else {
                                    Button(preset.id) { model.updateKeyboardHeightScale(preset.scale) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                        Text("変更は次にキーボードを表示したとき（上の「試し打ち」欄など）から反映されます。キーボードと設定を共有するには「フルアクセスを許可」をオンにしてください。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("辞書") {
                    NavigationLink("ユーザー辞書 (\(model.words.count) 語)") {
                        UserDictionaryView(model: model)
                    }
                }

                Section("プライバシー") {
                    Text("Meltype はネットワーク通信を行いません。入力した内容・学習データ・ユーザー辞書はすべて端末内にのみ保存されます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Meltype")
        }
    }
}

struct UserDictionaryView: View {
    @ObservedObject var model: SettingsViewModel
    @State private var readingInput: String = ""
    @State private var wordInput: String = ""
    @State private var editingTarget: UserWordEntry?
    @State private var editReading: String = ""
    @State private var editWord: String = ""
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDoc = UserDictDocument()

    var body: some View {
        List {
            Section("単語を登録") {
                TextField("読み (ローマ字可・例: nihongo)", text: $readingInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !readingInput.isEmpty {
                    Text("ひらがな: \(model.previewHiragana(readingInput))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TextField("単語 (例: 日本語)", text: $wordInput)
                    .autocorrectionDisabled()
                Button("追加") {
                    if model.addWord(reading: readingInput, word: wordInput) {
                        readingInput = ""
                        wordInput = ""
                    }
                }
                .disabled(readingInput.trimmingCharacters(in: .whitespaces).isEmpty
                    || wordInput.trimmingCharacters(in: .whitespaces).isEmpty)

                if let error = model.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if let status = model.statusMessage {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("ファイル連携 (userdict.txt)") {
                Button("userdict.txt を取り込む") {
                    showingImporter = true
                }
                Button("userdict.txt を書き出す") {
                    exportDoc = model.exportDocument()
                    showingExporter = true
                }
            }

            Section("登録済みの単語 (タップで編集)") {
                if model.words.isEmpty {
                    Text("登録されている単語はありません")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.words) { item in
                        Button {
                            editingTarget = item
                            editReading = item.reading
                            editWord = item.word
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.word)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(item.reading)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete(perform: model.removeWords)
                }
            }
        }
        .navigationTitle("ユーザー辞書")
        .onAppear {
            model.reloadDictionary()
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.plainText]
        ) { result in
            if case .success(let url) = result {
                model.importUserDict(from: url)
            }
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDoc,
            contentType: .plainText,
            defaultFilename: "userdict.txt"
        ) { result in
            if case .failure(let error) = result {
                model.errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $editingTarget) { target in
            NavigationStack {
                Form {
                    TextField("読み (ローマ字可)", text: $editReading)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !editReading.isEmpty {
                        Text("ひらがな: \(model.previewHiragana(editReading))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TextField("単語", text: $editWord)
                        .autocorrectionDisabled()
                }
                .navigationTitle("単語を編集")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("キャンセル") { editingTarget = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            if model.editWord(target: target, reading: editReading, word: editWord) {
                                editingTarget = nil
                            }
                        }
                        .disabled(editReading.trimmingCharacters(in: .whitespaces).isEmpty
                            || editWord.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }
}
