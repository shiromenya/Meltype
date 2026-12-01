# Meltype for iOS（実験版）

PC 版（Windows / Mac / Linux）および Android 版と同じ C# の本体（`Meltype.Core`）を NativeAOT で組み込み、ローマ字入力での日英自動判別・ライブ変換を行う iOS カスタムキーボード（Keyboard Extension）です。

## できること（本家準拠）

- **配列**：日本語 QWERTY（日英自動判別 + `ー` `、` `。` 専用キー）、英字 QWERTY、数字・記号（2 ページ）
- **モード切替・文節調整**：
  - `あa` キーまたは空白キーの上下スワイプで日本語 ⇔ 英数を切替
  - 空白キーの長押し ＋ 左右ドラッグでカーソル移動／変換中の文節区切りを伸縮
- **変換・候補バー**：候補バーからの予測・変換候補タップ確定、非同期変換通知（`meltype_set_conversion_ready`）対応
- **入力欄の保護**：パスワード欄・メール欄・数値欄の自動判別（`ImeTrait`）とパススルー入力（パスワード欄では学習・絵文字履歴の記録を行いません）
- **設定・ユーザー辞書**：コンテナアプリからライブ変換・全角スペース・触覚フィードバックの設定変更、および PC 版・Android 版と共通形式の `userdict.txt` 編集（ローマ字読み自動ひらがな変換対応）
- **通信なし**：ネットワーク通信は一切行わず、すべてのデータ（`config.json`・`userdict.txt`・学習データ）を端末内（App Groups コンテナまたは Extension 領域）にのみ保存します

> 12 キー（フリック）配列および Zenzai（LLM 変換）は対象外です。

## ディレクトリ構成

- `MeltypeCoreKit/`：Core C ABI ブリッジ・JSON プロトコル（`FrontProtocolTests` 検査対象）・`UITextDocumentProxy` アダプタ・キー配列・単体/結合テスト
- `MeltypeApp/`：セットアップ案内・設定・ユーザー辞書編集を行うコンテナアプリ（SwiftUI）
- `MeltypeKeyboard/`：`UIInputViewController` ベースのカスタムキーボード拡張
- `mozc/`：`mozc.data` を `mmap` で読み込むインプロセス Mozc C ブリッジ（`meltype_mozc_ios.cc`）
- `tools/`：NativeAOT XCFramework（`build-meltype-native.sh`）および Mozc（`build-mozc-ios.sh`）のビルドスクリプト

## ビルドとテスト（macOS + Xcode 16+ + .NET 10 SDK）

### 1. Swift 単体テスト ＋ 実 NativeAOT Core 結合テスト

```bash
bash ios/tools/build-meltype-native.sh --host
MELTYPE_NATIVE_LIB="$(pwd)/ios/build/host-osx-arm64/MeltypeNative.dylib" \
  swift test --package-path ios/MeltypeCoreKit
```

### 2. iOS シミュレータ / 実機向けビルド

```bash
# 1. Meltype.Core.CApi を ios-arm64 / iossimulator-arm64 向けにビルドして XCFramework 化
bash ios/tools/build-meltype-native.sh --ios

# 2. Xcode プロジェクトを生成 (brew install xcodegen)
cd ios && xcodegen generate

# 3. シミュレータ向けにビルド検証
xcodebuild -project Meltype.xcodeproj \
  -scheme MeltypeApp \
  -sdk iphonesimulator \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO \
  build
```

### 3. ローカル Mozc（漢字変換）同梱ビルド

```bash
# 1. mozc.data と libMeltypeMozc.a を ios/MozcResources/ に生成
BAZEL=/path/to/bazelisk bash ios/tools/build-mozc-ios.sh

# 2. Mozc 同梱用の XcodeGen 定義でプロジェクトを生成
cd ios && xcodegen generate --spec project.mozc.yml
```

### 4. 実機テスト（未署名 `.ipa`）

GitHub Actions（`iOS build & test preview`）の Artifact `meltype-ios-preview` には、実機向け未署名 `.ipa`（`Meltype-ios-unsigned.ipa`、手動実行で `include_mozc: true` 指定時は `Meltype-ios-mozc-unsigned.ipa`）が含まれます。Xcode または Sideloadly / AltStore 等で自分の開発用証明書（Apple ID）で再署名すると iPhone 実機へインストールして動作確認できます。

