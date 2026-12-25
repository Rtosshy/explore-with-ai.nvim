# Phase 4：展開ビュー（基本）

## 目的

関数呼び出しにジャンプするのではなく、**呼び出し行の直下に呼び出し先の関数本体を展開して**、呼び出し元の流れの中で読めるようにする。仕様の [5. 展開表示（expand）](../spec/README.md#5-展開表示expand) のうち、試作で動くことが分かっている **B（同じウィンドウで差し替え）** を、最小の形で作る。

## ゴール

### Lua 側

| モジュール | 作るもの |
|---|---|
| `core/view.lua` | ビューのバッファ（`buftype=nofile` / `bufhidden=wipe` / `modifiable=false` / `filetype` は元と同じ）と行のリスト（`rows`：`{ buf, lnum, path, pad, header }`） |
| | 展開：ビューの行 → 元の位置に変換 → `nav.definition` → 定義のファイルを画面に出さずに読み込む（`bufload`・`filetype` の設定）→ `nav.function_range` で本体の行を求める → `rows` に挿入 |
| | 閉じる：`path` にその id を含む行をすべて取り除く |
| | 描き直し：深さごとの背景色、`pad` と `│` の inline 仮想テキスト、見出し（`┌─ 関数名  ファイル:行`） |
| | `statuscolumn`：元のファイルの行番号を表示する。戻るときに元の値へ戻す |
| | 位置の変換：ビューの行 → 元のファイルの位置、元のファイルの行 → ビューの行（同じ行が複数あれば、いちばん深いもの） |
| `api.lua` | `expand` / `collapse` / `view_rows` / `close_view` |
| `state.lua` | `view`（`origin`：戻るためのウィンドウ・バッファ・カーソル・スクロール位置・オプション） |
| `init.lua` | `ExploreWithAiExp1` 〜 `ExploreWithAiExp5`（深さごとの背景色） |

- ビューがなければ、フォーカス範囲（なければカーソルを含む関数）を元にビューを作る。
- `layout` は `"replace"`（B）だけ。

### MCP 側

| ツール | dispatch | annotations |
|---|---|---|
| `nvim_expand` | `expand` | `destructiveHint: false` |
| `nvim_collapse` | `collapse` | `destructiveHint: false` |
| `nvim_view_rows` | `view_rows` | `readOnlyHint` |
| `nvim_close_view` | `close_view` | `destructiveHint: false` |

- `nvim_expand` の `line` は **元のファイルの行番号** で受け取る。
- `nvim_view_rows` は深さ付きのツリーとしてテキストにする（`formatViewTree`）。
- `nvim_where` の `view` を本物にする。
- `instructions` に `step_in` と `expand` の使い分けを加える。

### ユーザー側（ビューのバッファの中だけ）

| キー | 動作 |
|---|---|
| `ze` / `<CR>` | カーソル位置の呼び出しを展開する |
| `zc` | カーソルを含む、いちばん内側の展開を閉じる |
| `gd` | 元のファイルの定義へジャンプする |
| `gs` | その行の元のファイル・行・深さを表示する |
| `q` | ビューを閉じて元に戻る |

## 非ゴール

| 作らないもの | 理由 | 扱う時期 |
|---|---|---|
| 展開する範囲をプロジェクト内に絞る（標準ライブラリ・サードパーティを展開しない） | まず 1 つずつ展開する操作を作る。「まとめて展開」と一緒に入れる | → Phase 5 |
| 再帰的にまとめて展開する操作（深さを指定して一度に展開） | 範囲の絞り込みがないと標準ライブラリの奥まで潜ってしまう | → Phase 5 |
| 長い関数を先頭 N 行だけ見せて残りをまとめる | まず全行を展開して、どれくらい困るかを確かめる | → Phase 5 |
| 見出しに引数の対応を出す（`Fprintln(w = os.Stdout, a...)`） | | → Phase 5 |
| `layout = "split"`（D：分割して横に開く） | 内部の仕組みは共通なので後から足せる | → Phase 5 |
| `layout = "overlay"`（C：仮想行で場所を空けてフローティングウィンドウを重ねる） | 追従の作り込みが大きい。B を使ってから判断する | → 未定 |
| 展開したコードの構文の色の補正 | `filetype` を合わせるだけで足りるか、使ってから判断する | → Phase 5 |
| 展開の深さ 6 以上の色分け | 5 段で色を使い回す | 作らない |
| ビューを複数同時に開く | ビューは 1 つだけ。新しく作るときは前のものを閉じる | → 未定 |
| 元のファイルが変更されたときにビューを追従させる | ビューは作った時点の内容を写したもの。変わったら作り直してもらう | → 未定 |
| Go 以外の言語での関数本体の取り出し | treesitter のノード名が言語ごとに違う。Go だけを確かめる | → 未定 |

## 完了条件

- [x] `nvim_expand { symbol = "Fprintln" }` で、呼び出し行の直下に `Fprintln` の本体が展開され、見出しと `│` と背景色で深さが分かる
- [x] 展開の中の呼び出しを、さらに展開できる（`Println` → `Fprintln` → `doPrintln` → `printArg` の 3 段）
- [x] 展開した行の上でカーソルを 1 行ずつ動かせ、`gd` で元のファイルの定義へ飛べる
- [x] `statuscolumn` に元のファイルの行番号が出る。`q` で、元のバッファ・カーソル・スクロール位置・`statuscolumn` が元どおりになる
- [x] `zc` で、中の展開ごとまとめて閉じる
- [x] `nvim_view_rows` で、AI がビューの中身をツリーとして読める
- [x] ビューに何をしても、元のファイルと読み込んだ定義のファイルの `&modified` が 0 のまま
- [x] テスト
  - Lua：`rows` の挿入と削除（入れ子・閉じたあとに別の場所を展開）、位置の変換（両方向・同じ行が複数）
  - Go：gopls を使う結合テスト（3 段の展開と、閉じる・戻る）

## 未決事項（決定済み）

- [x] ビューの中の `nvim_focus` / `nvim_annotate`：Phase 4 では使えない（`VIEW_OPEN`）。Phase 5 では扱わず、[backlog.md](backlog.md) に移した
- [x] ビューを開いている間の `nvim_step_in`：`VIEW_OPEN`。黙って閉じない
- [x] 同じ関数を 2 か所で展開したとき：見出しに展開の id を出して区別する
