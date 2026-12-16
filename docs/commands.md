# コマンド一覧

```
godot --path . -s scripts/main.gd -- <コマンド> [--オプション 値] [--フラグ]
```

フラグは値を取らないオプション。値が `--` で始まるものはフラグとみなす（負の数 `-8` は値として扱える）。
コンテナでは `docker/run.sh <コマンド> ...` が同じ引数を受ける（`--data-dir` は `/data` が既定）。

## 共通（`run` / `watch` / `zoom` / `dev dbtest`）

| オプション | 既定 | 内容 |
| --- | --- | --- |
| `--config FILE` | `/config/maps.json`（あれば） | マップ設定 |
| `--db-host`, `--db-port` | 設定の `db`、無ければ同じマシンの既定のポート (正本は `scripts/store/tile_store.gd`) | データベース |
| `--db-user` | 設定の `db.user`（既定なし） | データベースのユーザー。パスワードは環境変数かファイルから読む（[運用](operations.md)） |
| `--rate N` | 8000000 | 書き込みと blob 読み出しで共有するバイト/秒の上限。0 で無制限 |
| `--dry-run` |  | データベースへ書かない |
| `--live URL` | 設定の `live` | プレイヤー位置の WebSocket。`off` で無効 |
| `--max-load N` | `run` 4 / `watch` 2.5 | 1 分間の負荷平均がこれ以上なら待つ |
| `--max-players N` | `run` 0 / `watch` -1 | これを超える人数がいる間は待つ。負の値で人数を見ない |
| `--online-file FILE` |  | プロキシが書く `"<人数> <UNIX 時刻>"` のファイル |
| `--stale-after S` | 120 | `--online-file` がこの秒数より古いと「忙しい」とみなす |
| `--poll S` | 30 | 待機中に条件を調べ直す間隔 |
| `--data-dir DIR` | コンテナ: `/data`。`render` と `dev`: `res://data` | `build-data` の出力 |

## `render`

`render --region-dir DIR --tiles tx,ty,w,h[;...] [--persp NAME] [--out DIR] [--ref DIR]`

タイル矩形（zoom 0）を描いて `{x}_{y}.png`、`{x}_{y}.webp`（ロスレス）、`manifest.json`（HashCode 付き）を `--out` に出す。
矩形が複数のときは `OUT/r{tx}_{ty}/` に分ける。

| オプション | 内容 |
| --- | --- |
| `--persp NAME` | 視点（既定 `iso_S_90_lowres`） |
| `--ref DIR` | 参照 PNG と画素を比較して一致率を表示する |
| `--min-y`, `--max-y` | 描画する高さの範囲（-64 / 320） |
| `--repeat N` | 最初の矩形を N 回描く（計測用） |
| `--mesher cpu` | CPU の参照メッシャーを使う |
| `--cmp-chunk cx,cz[;...]` | CPU と GPU のメッシャーの差分を表示して終了 |
| `--verbose`, `--flip-front`, `--probe ...` | デバッグ用 |

## `scan`

`scan --region-dir DIR --out FILE`: 非空チャンクの `(cx, cz, min_y, max_y)` を int32 のリトルエンディアンで書く
（リトルエンディアンの int32 を 4 つ並べた形式）。

## `run`

`run --map-id N [オプション]`。マップは `--config` の `id` で引く。`--region-dir`、`--persp`、`--zoom-max`、`--mega` で
上書きまたは設定なしでの指定ができる。

| オプション | 既定 | 内容 |
| --- | --- | --- |
| `--state-dir DIR` | `/state` | スキャンキャッシュ、進捗、変更タイルの記録 |
| `--state FILE` |  | 進捗ファイルを別に指定 |
| `--scan-cache FILE` | 状態ディレクトリ内 | スキャンキャッシュの場所 |
| `--rescan` |  | キャッシュを使わずに再スキャンする |
| `--bbox tx0,ty0,tx1,ty1` |  | この範囲（両端を含む）のタイルだけ |
| `--only-missing` |  | 行がまだ無いタイルだけ描き、書く |
| `--count-missing` |  | 未作成のタイル数を数えて終了（GPU 不要） |
| `--skip-megas N` | 0 | 計画の先頭 N 個のメガタイルを飛ばす |
| `--limit N` | 0 | N 個のメガタイルで止める（試験用） |
| `--per-run N` | 8 | 1 バッチのメガタイル数 |
| `--gap S` | 1.0 | バッチの間隔 |
| `--zoom-all` |  | 全レベルの全親を点検する（全走査） |
| `--zoom-since MS` |  | この時刻（ミリ秒）以降に書かれた候補タイルも zoom の起点に加える |
| `--keep-png DIR` |  | 描いた PNG / WebP をここへも保存する |

## `watch`

`watch --config FILE [オプション]`: 設定の全マップを監視する。

| オプション | 既定 | 内容 |
| --- | --- | --- |
| `--map-id N[,N...]` | 全マップ | 監視するマップを絞る |
| `--state-dir DIR` | `/state` | 待ち行列と時刻（`watch-<MapID>.json`） |
| `--interval S` | 60 | 周期 |
| `--overlap S` | 30 | 次の周期が少し前から始まるための重なり（取りこぼし防止） |
| `--max-megas N` | 4 | 1 バッチのメガタイル数 |
| `--stale-after-queue S` | 600 | この秒数より長く待った分を最優先にする |
| `--mega-cooldown S` | 240 | 描いたメガタイルを再び描けるようになるまでの秒数（洪水制御。0 で無効） |
| `--max-render-fails N` | 5 | 描画失敗がこの回数に達したメガタイルを待ち行列から外し `dead` へ記録する（0 で無効） |
| `--bbox-threshold N` | 256 | 待ち行列がこの数以上になったマップは、優先順位ではなく範囲内の行順に処理する（0 で無効） |
| `--dirty-port N` | 0 | ゲームサーバー（TORO-Core の map-dirty）からのブロック変更イベントを受ける WebSocket のポート。0 で無効 |
| `--dirty-token-file F` |  | イベントの token を読むファイル（環境変数 `TORO_DIRTY_TOKEN` が優先）。`--dirty-port` と token の両方がそろったときだけ受ける |
| `--once` |  | 1 回見て、最大 1 バッチだけ処理して終了（試験用） |
| `--api-port N` |  | 描画要求 API（`docs/render-api.md`）をこのポートで待ち受ける。データベースに届かなくても API は動き続ける |

イベントは待ち行列に合流し、すでに入っているメガタイルは最初に入った時刻のままになる。繰り返し変わるメガタイルは
「熱い」と数えて順位を下げ、1 バッチに入る数も半分（最低 1）までに抑える。どのバッチでも最古の 1 件は必ず席を得る。
どれも捨てる仕組みではなく、待つ時間が延びるだけである。

## `zoom`

`zoom --map-id N --zoom-max Z (--all | --seed FILE)`: 描かずに zoom-out を再構築する。`FILE` は 1 行に 1 タイル
（`x y`、zoom 0）。

## `shot`

`shot --region-dir DIR --out FILE.png [オプション]`: 透視カメラで 1 枚の静止画を描き、PNG と変換情報の
JSON（`<ファイル名>.json`）を出す。カメラと API の仕様は `docs/render-api.md`。

| オプション | 既定 | 内容 |
| --- | --- | --- |
| `--out FILE` |  | 出力する PNG（必須）。変換情報は同じ場所へ `.json` で出す |
| `--map NAME`, `--map-id N` |  | `--config` のマップを名前か ID で選ぶ |
| `--region-dir DIR` | マップの設定 | ワールドの region ディレクトリ（マップより優先） |
| `--target x,y,z` | 0,70,0 | 注視点（軌道カメラ） |
| `--distance N` | 120 | 注視点からカメラまでの距離 |
| `--rotation N` | 0 | 方位（ラジアン） |
| `--angle N` | 0.75 | 見下ろし角（ラジアン。0 が真下） |
| `--fov N` | 75 | 垂直の画角（度） |
| `--eye x,y,z`, `--look-at x,y,z` |  | 軌道カメラの代わりにカメラ位置と注視点を直接指定 |
| `--size WxH` | 1280x720 | 画像の大きさ |
| `--no-adjust-height` |  | 注視点の高さの自動調整（BlueMap と同じ規則）をしない |
| `--background r,g,b[,a]` | 透明 | 何も描かれなかった所の色（0-255） |
| `--min-y`, `--max-y` | マップの設定 | 描画する高さの範囲 |
| `--data-dir DIR` | `res://data` | `build-data` の出力 |

## `build-data`

`build-data --jar FILE [--reports FILE] [--out DIR]`: クライアント jar から次を作る（`--out` の既定は `res://data`）。

- `blocks.json`, `atlas.bin`, `atlas.json`, `biomes.json`: 列単位の表（`BlockTable`）
- `assets/blockstates/*.json`, `assets/models/block/**.json`, `textures.bin`, `textures.json`: ブロックモデル（`StateRegistry`）
- `entity_textures.json`: ブロックエンティティ（チェスト、旗、頭、シュルカーボックス）のテクスチャシートの大きさ。シートのタイルも `textures.bin` / `textures.json` へ入る
- `block_defaults.json`: ブロックの既定プロパティ（`--reports` が要る）

## `dev`

`dev <サブコマンド> [オプション]`。GPU が要らないものは `--headless` でも動く。

| サブコマンド | 内容 |
| --- | --- |
| `dump --region FILE.mca --chunk cx,cz` | 1 チャンクの NBT 木（配列は要素数のみ） |
| `column --region FILE.mca --chunk cx,cz` | セクションごとのパレット数と光の有無 |
| `topblocks --region-dir DIR --tile tx,ty` | `iso_S_90_lowres` の 1 タイルの各列の最上位の非空気ブロック |
| `colblocks --region-dir DIR --chunk cx,cz --xz x,z` | 1 列のブロック状態の変化と光 |
| `encodetest --dir DIR` | PNG に対するロスレス WebP のサイズと往復の確認 |
| `zoomtest [--seed N]` | zoom のシェーダーと CPU 参照実装を乱数タイルで比較（GPU が要る） |
| `dbtest --map-id N [--scratch-id 99001]` | 実マップで、保存済みの親タイルを子から再計算して一致を確認し、その後 scratch の MapID だけに書き込み・読み出し・削除の往復を行う |
