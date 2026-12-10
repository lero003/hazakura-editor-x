# 開発と GitHub 直接配布

SwiftPM のビルド対象は `HazakuraNext`。内部のモジュール名を保ち、配布アプリを `Hazakura Editor X.app`、Bundle ID を `dev.hazakura.editor-x` とする。開発用 ID は `dev.hazakura.editor-x.dev`。Xcode で開く場合はルートの `Package.swift` を使う。

通常開発は `bash scripts/run-dev.sh --build-only`。Swift テストは `swift test --no-parallel`、アドホック DMG と誤った ID・署名・権限の拒否検査は `bash scripts/test-direct-release-bundle.sh` をローカルで実行する。GitHub 上で検証するときは [Actions](../.github/workflows/native.yml) から手動で起動する。OKF の同梱 JS のみを再生成するときは `npm ci`、`npm run build:okf`、`npm run check:okf` を順に実行する。

## 配布候補の作成

配布責任者が当該版の VERSION、BUILD、CHANNEL（rc または stable）を選ぶ。新規の出力ディレクトリを作り、絶対パスを OUTPUT に指定する。署名には既存の Developer ID Application と Team を使い、ローカル環境に HAZAKURA_DIRECT_SIGNING_IDENTITY と HAZAKURA_DIRECT_TEAM_ID を設定する。公証は HAZAKURA_DIRECT_NOTARY_PROFILE の Keychain プロファイル、または既存の APPLE_API_KEY_PATH・APPLE_API_KEY・APPLE_API_ISSUER を使う。

```sh
REVISION="$(git rev-parse HEAD)"
SIGNED="$(bash scripts/build-direct-release.sh --channel "$CHANNEL" --developer-id "$VERSION" "$BUILD" "$OUTPUT")"
bash scripts/notarize-direct-release.sh "$CHANNEL" "$SIGNED/Hazakura Editor X.app" "$VERSION" "$BUILD" "$REVISION" "$OUTPUT"
```

クリーンなソースから署名したアプリと DMG を順に公証し、両方にチケットを staple する。配布検査は Team、Bundle ID、Hardened Runtime、権限、ソース SHA、版、同梱ファイルと Gatekeeper の判定を照合する。最終フォルダには `HazakuraEditorX-…-macos-arm64.dmg` と `SHA256SUMS.txt` が入る。Apple の応答記録と資格情報は非公開のローカル管理とする。

公開時はこのリポジトリのリリース下書きに DMG とチェックサムを添付し、再取得した同一バイトで以下を確認する。RC は prerelease とし、公開済みのタグとファイルを固定する。

```sh
shasum -a 256 -c SHA256SUMS.txt
bash scripts/verify-direct-release.sh --channel "$CHANNEL" --notarized-dmg "$DMG" "$VERSION" "$BUILD" "$REVISION"
```

## 更新とデータ

利用者が明示的にアップデート確認を選ぶと、X の GitHub Releases の版を照合する。利用者がリリースページから DMG を取得し、Finder で X を更新する。自動ダウンロード・インストール用の更新署名鍵は使用していない。ファイルの同一性は SHA-256、配布元は Developer ID 署名・公証・Gatekeeper で検証する。

App Sandbox のコンテナに設定、ブックマーク、復旧・保存版履歴を置く。配布アプリの権限は Sandbox、選択したファイルの読み書き、アプリスコープのブックマーク、手動更新確認用のネットワーククライアント。配布版では AI モデルやダウンローダーを同梱しない。
