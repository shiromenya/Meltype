// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import MeltypeCoreKit
import SwiftUI
import UIKit

@main
struct MeltypeAppMain: App {
    var body: some Scene {
        WindowGroup {
            MainSettingsView()
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var liveConversion: Bool
    @Published var fullWidthSpace: Bool
    @Published var hapticsEnabled: Bool
    @Published var sampleText: String = ""
    @Published var words: [UserWordEntry] = []
    @Published var errorMessage: String?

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
        let res = dictionaryClient.add(reading: reading, word: word)
        if let list = res.words {
            words = list
        }
        errorMessage = res.error
        return res.error == nil
    }

    func removeWords(at offsets: IndexSet) {
        for idx in offsets {
            guard idx < words.count else { continue }
            let res = dictionaryClient.remove(target: words[idx])
            if let list = res.words {
                words = list
            }
            errorMessage = res.error
        }
    }
}

struct MainSettingsView: View {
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
            }

            Section("登録済みの単語") {
                if model.words.isEmpty {
                    Text("登録されている単語はありません")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.words) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.word)
                                .font(.body)
                            Text(item.reading)
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
    }
}
