<p align="center">
  <img src="Resources/HazakuraEditor.icon/Assets/hazakura-mark-color.svg" width="104" alt="葉桜の紋">
</p>

# Hazakura Editor X

**Markdownで書き、本として読み、手元に保存する。**

Hazakura Editor X は、SwiftUI・AppKit・TextKit 2 で開発する独立した macOS 用エディタです。Markdown やテキストを開いて編集し、原稿をページ表示で読み返し、HTML・PDF・EPUB へ書き出せます。[編集ガイド](docs/editing.md)

Apple シリコン搭載 Mac、macOS 26 以降が対象です。配布先はこの製品の [GitHub Releases](https://github.com/lero003/hazakura-editor-x/releases) です。X の公開開始バージョンは未定です。

[Tauri 版の Hazakura Editor](https://github.com/lero003/hazakura-editor) と併用できます。保存済みの Markdown・テキストはそのまま選んで開けます。未保存の下書きは、作成したアプリでファイルに保存してから X で開いてください。設定・フォルダへのアクセス許可・復旧記録はアプリごとに管理します。

## 開発と配布

Swift 6.2 以降と macOS 26 以降の SDK を用意し、リポジトリのルートで実行してください。

```sh
bash scripts/run-dev.sh
swift test --no-parallel
```

[開発・署名・公証](docs/distribution.md) · [ロードマップ](ROADMAP.md) · [変更履歴](CHANGELOG.md) · [セキュリティ](SECURITY.md) · [プライバシー](PRIVACY.md) · [ライセンス](LICENSE) · [第三者表示](Resources/THIRD_PARTY_NOTICES.md)
