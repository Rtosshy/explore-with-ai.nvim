# Phase 1：接続と「いまどこを見ているか」

## 目的

AI クライアントから、ユーザーが開いている nvim に繋がり、**ファイルを開いて、範囲を読んで、ハイライトで場所を示せる** ようにする。以降のフェーズはすべて、ここで作る接続の仕組み（レジストリ・`rpc.dispatch`・`hello`・エラーの形）の上に載る。

## ゴール

### Lua 側

| モジュール | 作るもの |
|---|---|
| `init.lua` | `setup()`：ハイライトグループ（`ExploreWithAiFocusLine` / `ExploreWithAiFocusWord`）の定義、`ColorScheme` と `OptionSet background` での定義し直し、`registry` の開始 |
| `rpc.lua` | `dispatch(method, params)`。戻り値を `{ ok, result }` / `{ ok = false, error = { code, message, data } }` にそろえる。`pcall` でエラーを捕まえる。`hello` メソッド（`protocol = 1`） |
| `api.lua` | `get_location` / `read_range` / `open` / `focus` / `clear_focus` |
| `state.lua` | `win`（AI が操作するウィンドウ）と `current`（フォーカス） |
| `core/focus.lua` | 複数の行範囲の背景色・範囲ごとの単語の強調・表示位置の調整（最初の範囲が全部見えていなければ、中央に。収まらなければ先頭を画面の上に） |
| `core/registry.lua` | 自分の `servers/<pid>.json` の書き出し（`VimEnter` / `DirChanged` / `FocusGained` で更新、`VimLeavePre` で削除） |
| `core/nav.lua`（一部） | treesitter で、位置を囲む関数の名前を求める（`get_location` / `open` の結果に使う）。取れなければ `nil` |

- パスの解決（相対パスは nvim の cwd が基準）は `api` で行う。

### MCP 側

| パッケージ | 作るもの |
|---|---|
| `internal/registry` | `servers/*.json` の読み込み、pid の生存確認（`syscall.Kill(pid, 0)`）、cwd での絞り込み、`updated_at` の新しい順に候補を返す |
| `internal/nvimconn` | `EXPLORE_WITH_AI_SOCKET` の優先、遅延接続、`hello` によるバージョン確認、切断時に 1 回だけ再接続して再試行、`dispatch` 全体のタイムアウト（10 秒） |
| `internal/format` | `formatCode`（`行番号│コード`）、`formatLocation`、`formatError`（コード・メッセージ・ヒント）、`nextHint` |
| `internal/server` | ツールの表（`TOOLS`）と `handleTool`。`instructions`（このフェーズで使えるツールの分だけ） |

**ツール**

| ツール | dispatch | annotations |
|---|---|---|
| `nvim_where` | `get_location` | `readOnlyHint` |
| `nvim_read` | `read_range` | `readOnlyHint` |
| `nvim_open` | `open` | `destructiveHint: false` |
| `nvim_focus` | `focus` | `destructiveHint: false` |

- 結果は `content`（テキスト）と `structuredContent`（Lua の結果そのまま）の両方で返す。
- `nvim_where` の結果のうち、`annotations` / `step depth` / `view` はこのフェーズでは常に `0` / `0` / `none` で構わない。

### エラーコード

このフェーズで返すもの：`NOT_CONNECTED` / `PROTOCOL_MISMATCH` / `INVALID_ARGS` / `FILE_NOT_FOUND` / `SYMBOL_NOT_FOUND`

## 非ゴール

| 作らないもの | 理由 | 扱う時期 |
|---|---|---|
| 解説（`nvim_annotate` ほか）・`layout.wrap` | 接続とフォーカスに絞る | → Phase 2 |
| `nvim_clear`（解説も含めて全部消す） | 消す対象がフォーカスしかない。`clear_focus` は Lua の API としてだけ作り、ツールにはしない | → Phase 2 |
| キーマップ（`<leader>ah` / `<leader>ac`） | 解説がないと意味がない | → Phase 2 |
| LSP を使う操作（定義・参照・`step_in` / `step_out`） | | → Phase 3 |
| `NO_LSP` / `NO_DEFINITION` / `AMBIGUOUS` / `LSP_TIMEOUT` / `STACK_EMPTY` | LSP を使わないので発生しない | → Phase 3 |
| `nvim_open` の `symbol` 引数 | 同じ行の中での位置合わせは `step_in` と一緒に作る。このフェーズは `line` だけ | → Phase 3 |
| 展開ビュー | | → Phase 4 |
| 範囲の外を暗くする（dim） | 構文の色を上書きして邪魔になり、範囲が複数だと画面がまだらになる。背景色と単語の強調で足りるか、使ってから判断する（#79） | → 未定 |
| 折りたたみ（fold）による範囲外の非表示 | 仕様で保留中 | → 未定 |
| `state.win` を AI から切り替える手段 | 最初に選んだウィンドウに固定する。閉じられたら、次の操作のときに選び直すだけにする | → 未定 |
| ユーザーの手動移動と AI の移動がぶつかったときの調停 | 仕様の未決事項。このフェーズでは AI の操作をそのまま実行する | → 未定 |
| 複数の nvim から接続先を選ぶ UI・ツール | レジストリの自動選択と環境変数だけで足りるか、使ってから判断する | → 未定 |
| MCP の `resources` / `prompts` | | → 未定 |
| Windows 対応 | pid の生存確認・ソケットのパスが OS 依存のため | → 未定 |
| ユーザーコマンド（`:ExploreWithAi...`） | AI から使うことが先 | → 未定 |

## 完了条件

- [x] `claude mcp add explore-with-ai -- explore-with-ai-mcp` で登録した Claude Code から、起動中の nvim でファイルを開き、範囲にフォーカスを当てられる（Phase 6 で、プラグインとして登録して確認した）
- [x] nvim をあとから起動しても、次のツール呼び出しで繋がる。nvim を再起動しても繋ぎ直せる
- [x] 死んだ pid のエントリ（ソケットだけ残っているもの）を選ばない
- [x] Lua とプロトコルのバージョンが合わないとき、`PROTOCOL_MISMATCH` とヒントを返す
- [x] `nvim_focus` の後、範囲の行の背景色が変わり、単語が強調され、最初の範囲が画面に収まっている。最初の範囲がもともと見えていたときは、スクロールもカーソルも動かない
- [x] カラースキームを切り替えてもハイライトが消えない
- [x] ここまでの操作で、対象のバッファの `&modified` が 0 のまま・undo 履歴が増えていない
- [x] テスト
  - Lua：`rpc.dispatch` のエラーの形、`focus` の extmark の数と表示位置、`registry` の書き出しと削除
  - Go：`registry` の選び方（ダミーの `servers/*.json`）、`format*`、headless nvim を使った 4 ツールの結合テスト

## 未決事項

- [x] `nvim_read` で一度に返してよい行数の上限 → 500 行で切り、続きの最初の行番号を返す（[仕様](../spec/lua.md)）
- [x] `focus` の表示位置の調整で、ユーザーのスクロールをどこまで上書きしてよいか → 最初の範囲が全部見えていれば動かさない。見えていなければ中央に（収まらなければ先頭を画面の上に）合わせ、カーソルもそのときだけ動かす（[仕様](../spec/lua.md)）
- [x] `servers.json` を複数の nvim が同時に書き換えたときの扱い → nvim ごとに別ファイル（`servers/<pid>.json`）にして、競合が起きないようにした（[仕様](../spec/README.md)）
