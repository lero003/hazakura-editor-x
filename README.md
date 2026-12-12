<p align="center">
  <img src="Resources/HazakuraEditor.icon/Assets/hazakura-mark-color.svg" width="104" alt="葉桜の紋">
</p>

# Hazakura Editor X

**Markdownで書き、本として読み、手元に保存する。**

Hazakura Editor X は、SwiftUI・AppKit・TextKit 2 で開発する独立した macOS 用エディタです。Markdown やテキストを開いて編集し、原稿をページ表示で読み返し、HTML・PDF・EPUB へ書き出せます。[編集ガイド](docs/editing.md)

Apple シリコン搭載 Mac、macOS 26 以降が対象です。[GitHub Releases の v10.2.2](https://github.com/lero003/hazakura-editor-x/releases/tag/v10.2.2) から DMG をダウンロードし、開いたウインドウで Hazakura Editor X を「アプリケーション」にドラッグしてください。

既存の Markdown・テキストは、ファイルを選んで開けます。別のアプリで編集中の原稿は、そのアプリで保存してから X で開いてください。

v10.2.2 では、画面の配置やテーマの演出を保ちながら、入力直後の保存と長い原稿での改行を軽くしました。日本語やリンクの点検中も執筆を続けられます。[変更履歴](CHANGELOG.md)

## 開発と配布

Swift 6.2 以降と macOS 26 以降の SDK を用意し、リポジトリのルートで実行してください。

```sh
bash scripts/run-dev.sh
swift test --no-parallel
```

[開発・署名・公証](docs/distribution.md) · [ロードマップ](ROADMAP.md) · [変更履歴](CHANGELOG.md) · [セキュリティ](SECURITY.md) · [プライバシー](PRIVACY.md) · [ライセンス](LICENSE) · [第三者表示](Resources/THIRD_PARTY_NOTICES.md)
