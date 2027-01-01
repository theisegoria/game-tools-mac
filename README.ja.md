# Game Tools

地形を作り、マテリアルを調整し、キャラクターの動きを確かめる。Game Tools は、ゲーム制作のための10種類のツールをひとつのMacアプリにまとめました。画面で編集する場合も、コマンドラインやMCPを使う場合も、同じプロジェクトを扱えます。

[Mac版のプレビュー](https://github.com/theisegoria/game-tools-mac/releases) · [スクリーンショット](docs/SCREENSHOTS.md) · [English](README.md) · [コマンド一覧](docs/COMMANDS.md) · [MCPの設定](docs/CONNECT.md)

![サンプルプロジェクトのアセット一覧](docs/pictures/board-ja.jpg)

## インストール

Appleシリコン搭載MacとmacOS 27以降が必要です。

1. [リリースページ](https://github.com/theisegoria/game-tools-mac/releases) からディスクイメージをダウンロードして開き、**Game Tools** を「アプリケーション」にドラッグします。
2. **Sample** フォルダをデスクトップにコピーし、ディスクイメージを取り出します。
3. Game Tools を起動し、「ファイル」メニューからデスクトップの **Sample** を開きます。

プレビュー版ではコマンドやファイル形式が変わることがあります。大切なプロジェクトはコピーを作ってからお試しください。

## サンプルを試す

- **Island** で地形の浸食や川の流れを確認します。
- **Brick wall** でマテリアルの凹凸や反射を調整します。
- **Walk** で足の接地と移動の軌跡を見比べます。
- **Blocks** で入れ子の形状を確認し、ボクセルの八分木をベイクします。

ほかにも、ニューラルテクスチャ、触覚フィードバック、間接光、スキニング、ボクセル、表情アニメーション、布のシミュレーションを扱えます。

![川と山のある地形](docs/pictures/terrain.jpg)

## ターミナルとMCP

コマンドはアプリに内蔵されています。単体で移動せず、そのまま実行してください。

```sh
G="/Applications/Game Tools.app/Contents/MacOS/gametools"
"$G" asset list --project "$HOME/Desktop/Sample"
"$G" mcp --help
```

MCPクライアントには同じ実行ファイルと、引数 `mcp --project` に続けてプロジェクトの絶対パスを指定します。MCPから要求されたGPUジョブは、利用者が承認するまで開始されません。設定例とアクセス範囲は[MCPの設定](docs/CONNECT.md)で確認できます。

ソースは[Apache License 2.0](LICENSE)で公開しています。各ツールの表記はアプリ内のライセンス画面にあります。FaceNinja のサンプルヘッド S-11 を含むデータを公開する場合は、[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)に従ってクレジットを記載してください。
