# MCP 側の実装設計

全体の設計は [README.md](README.md) を参照。

MCP サーバーは **薄い翻訳層** にする。AI からのツール呼び出しを `rpc.dispatch` 1 回に変換し、Lua の構造化データを AI が読みやすいテキストにして返すだけ。状態は持たない（[README.md](README.md) の「階層設計」を参照）。

## 基本情報

| 項目 | 値 |
|---|---|
| トランスポート | stdio（AI クライアントが子プロセスとして起動する） |
| サーバー名 | `explore-with-ai` |
| capabilities | `tools`（必須）。`resources` / `prompts` は後回し |
| nvim との接続 | msgpack-RPC（Unix ドメインソケット）。接続先はレジストリで選ぶ |
| 実装言語 | Go（「使用技術」を参照） |

### 登録例（Claude Code）

```sh
claude mcp add explore-with-ai -- explore-with-ai-mcp
# 接続先を固定したい場合
claude mcp add explore-with-ai -e EXPLORE_WITH_AI_SOCKET=/path/to/nvim.sock -- explore-with-ai-mcp
```

### 配り方

このリポジトリを、そのまま Claude Code のプラグインとして入れられるようにする。

```sh
go install github.com/Rtosshy/explore-with-ai.nvim/mcp/cmd/explore-with-ai-mcp@main
claude plugin marketplace add Rtosshy/explore-with-ai.nvim
claude plugin install explore-with-ai@explore-with-ai
```

- `.claude-plugin/plugin.json`：名前は `explore-with-ai`。`mcpServers` に `explore-with-ai` を直接書き、`command` は PATH にある `explore-with-ai-mcp` とする。
- `.claude-plugin/marketplace.json`：プラグインは 1 つで、`source` は `"./"`（リポジトリの一番上）。
- skill は `skills/` から自動で読み込まれる。
- 一番上に `.mcp.json` は置かない。このリポジトリを Claude Code で開いた人に、プロジェクトの MCP サーバーとしても登録されてしまうため。
- `version` は書かない。バージョンを決めるまでは `main` の中身をそのまま配る。

## 使用技術

決めた理由と比較は [ADR 0001](../adr/0001-mcp-server-go-stack.md) を参照。

| 用途 | 採用 |
|---|---|
| 言語 | Go 1.27 |
| MCP SDK | `github.com/modelcontextprotocol/go-sdk` v1.9.1 |
| nvim クライアント | `github.com/neovim/go-client`（`main`） |
| ログ | `log/slog`（stderr のみ。stdout は MCP のメッセージ専用） |
| テスト | `testing` + headless nvim の結合テスト |

**実装上の注意**
- 公式 SDK の stdio トランスポートは、stdin が閉じるとエラーを返す。終了処理とテストではこれを正常終了として扱う。
- go-client の型は `internal/nvimconn` の外に出さない（クライアントを置き換えやすくするため）。

### ディレクトリ構成

```
mcp/
├── go.mod                 # module github.com/Rtosshy/explore-with-ai.nvim/mcp
├── cmd/explore-with-ai-mcp/
│   └── main.go            # stdio サーバーの起動、slog の設定
└── internal/
    ├── server/            # ツールの登録（TOOLS の表）、handleTool
    ├── nvimconn/          # resolveSockets / connect / dispatch（再接続を含む）
    ├── registry/          # servers/*.json の読み込み、pid の生存確認
    └── format/            # Code / Location / Error / ViewTree / NextHint
```

- Lua のプラグインと同じリポジトリに置くが、`go.mod` は `mcp/` の下に分ける（プラグインを使うだけの人が Go のモジュールを意識しなくて済むように）。
- インストール：`go install github.com/Rtosshy/explore-with-ai.nvim/mcp/cmd/explore-with-ai-mcp@main`（タグを付けるまでは `main`）
- pid の生存確認は `syscall.Kill(pid, 0)` を使う（macOS / Linux）。Windows は当面対象外。

## ライフサイクル

```
AI クライアント              MCP サーバー                       nvim
     │── initialize ──────────▶│                                 │
     │◀─ capabilities + instructions                              │
     │── tools/list ──────────▶│                                 │
     │◀─ ツール一覧 ───────────│                                 │
     │── tools/call(step_in) ─▶│── (未接続なら) connect() ──────▶│
     │                         │── dispatch("hello") ───────────▶│ プロトコルのバージョン確認
     │                         │── dispatch("step_in", params) ─▶│ ジャンプ・フォーカス
     │                         │◀─ { ok, result } ───────────────│
     │◀─ content(text) ────────│                                 │
```

- **nvim への接続は遅延させる**：`initialize` の時点ではまだ繋がない。最初の `tools/call` で接続する。nvim をあとから起動しても使えるようにするため。
- **切断されたら繋ぎ直す**：RPC が失敗したら、レジストリを読み直して 1 回だけ再接続して再試行する。それでも駄目なら `NOT_CONNECTED` を返す。
  - やり直すのは、接続が切れたときだけ。応答は届いたが読み取れなかったとき、Lua がエラーを返したとき、時間切れのときは、操作が実行済み（または実行中）かもしれないので、やり直さない。
- **候補を順に試す**：接続できない、または `hello` に正しく答えない候補は飛ばして次を試す。`Ctrl-Z` で止まっている nvim は、接続はできても答えない。後ろにまだ候補があるときは、1 つの候補を 2 秒で見切る。プロトコルのバージョンが違うときは、次を試さずに `PROTOCOL_MISMATCH` を返す。
- **ソケットの種類**：`/` を含めば Unix ソケット、含まずに `ホスト:ポート` の形なら TCP で接続する。
- nvim が終了しても MCP サーバーは終了しない。次の呼び出しで繋ぎ直す。

## `instructions`（initialize で AI に渡す説明）

AI がツールの使い方を判断する材料になる。次のことを伝える。

- このサーバーは、ユーザーが **今見ている Neovim** を操作して、コードを一緒に読むためのもの。
- 操作するのは **1 つのウィンドウだけ**。最初の呼び出しのときにユーザーがいたウィンドウに決まり、閉じられるまで変わらない。ユーザーは別のウィンドウにいるかもしれないので、質問と `nvim_where` の結果が合わなければ、どのファイルのことかを聞く。
- **ファイルは編集しない**。解説は仮想行（`nvim_annotate`）で表示する。コードのコメントとして書き込まない。
- 基本の流れ：`nvim_where` で現在地を確認 → `nvim_focus` で説明する場所を示す → `nvim_annotate` で解説を付ける → `nvim_step_in` か `nvim_expand` で先へ進む。
- **`nvim_step_in` と `nvim_expand` の使い分け**：呼び出し先を **単独でじっくり読む** なら `step_in`。**呼び出し元の流れの中で読む** なら `expand`。
- 解説は短く。1 つの解説は 3〜5 行程度にし、長くなるなら場所を分けて複数付ける。
- 解説の番号は、枠の見出しに `AI <id>`、行末のメモでは本文の後ろに数字だけで表示され、ユーザーはその番号で解説を指すことがある。
- 1 行の一言（目安は 40 文字まで）なら `position` を `eol` にして、コードと同じ行の右に出す。続く数行に 1 つずつ添えるのに向く。文で説明するなら `above` か `below`。
- ユーザーが解説を隠しているあいだは、解説を見るように頼まない（`nvim_annotate`・`nvim_annotation_update`・`nvim_annotation_list` の結果で分かる）。
- ユーザーが自分でカーソルを動かすことがある。迷ったら `nvim_where` で確認する。

## ツール共通の方針

- **名前**：`nvim_` で始める（ほかの MCP サーバーのツールと区別するため）。
- **公開 API と 1 対 1**：1 回の `tools/call` で、`dispatch` を 1 回呼ぶ（`hello` を除く）。
- **位置の指定方法**：行番号は **1 始まり**。列は使わずに `symbol`（シンボル名の文字列）で指定する。AI は列を正確に数えるのが苦手なため。同じ行に同じシンボルが複数あるときは `occurrence`（何番目か、1 始まり）で区別する。
- **パス**：絶対パスか、nvim の cwd を基準にした相対パス。解決は Lua 側で行う。
- **結果**：
  - `content`：AI が読むテキスト。コードは `行番号│コード` の形にする。最後に **次にできる操作** を 1 行添える。
  - `structuredContent` は返さない。Claude Code はこれがあると `content` の代わりに JSON だけをモデルに渡すので、行番号と「次にできる操作」が AI に届かず、AI が行を数え間違える。
- **エラー**：ツールの実行エラーは、`isError: true` とエラーコード・メッセージ・ヒントのテキストで返す（AI が読んで別の方法を試せるように）。引数がスキーマに合わないときも、nvim には送らずに `isError: true` で返す（SDK がスキーマと照らし合わせる）。JSON-RPC のエラーになるのは、知らないツール名のときなど。
- **annotations**：画面を変えるだけでファイルは変えないので、全ツールで `destructiveHint: false`。読むだけのツール（`nvim_where` / `nvim_read` / `nvim_annotation_list` / `nvim_references` / `nvim_view_rows`）は `readOnlyHint: true`。

## 主要なツール

### `nvim_where` — 現在地を知る

- 引数：なし
- dispatch：`get_location`
- 結果の例
  ```
  print.go:307 (func Println) — cursor on "Fprintln"
  focus: 306-308, 320 / annotations: 1 / step depth: 0 / view: none
  ```

### `nvim_read` — 表示を変えずに読む

```json
{ "file": "string?", "start": "integer", "end": "integer" }
```
- `file` を省略すると、現在のバッファを読む。表示もカーソルも変えない。
- 一度に 500 行まで。続きがあるときは、続きの最初の行番号を案内する。
- dispatch：`read_range`

### `nvim_open` — ファイルを開いてフォーカスする

```json
{ "file": "string", "line": "integer?", "symbol": "string?" }
```
- `symbol` は、カーソルを置く語。`line` があればその行、なければファイルの全体から、最初に見つかったものを使う。
- dispatch：`open`

### `nvim_focus` — 説明する場所を示す

```json
{ "ranges": [{ "start": "integer", "end": "integer?", "symbol": "string?", "occurrence": "integer?" }] }
```
- 目立たせる場所を複数渡せる（例：変数を定義した行と、それを使っている行）。呼ぶたびに前のハイライトは全部置き換わる。
- `end` を省略すると `start` と同じ行。
- `symbol` は、その範囲の中で強調する語。`occurrence` を省略すると範囲の中の全部、`n` なら上から n 番目だけを強調する。見つからなければ `SYMBOL_NOT_FOUND`（何も描かない）。
- 画面は **最初の範囲** に合わせる。最初の範囲が全部見えていれば、スクロールもカーソルも動かさない。
- dispatch：`focus`

### `nvim_annotate` — 解説を差し込む

```json
{ "line": "integer", "text": "string", "position": "above | below | eol ?", "focus": { "ranges": [{ "start": "integer", "end": "integer?", "symbol": "string?", "occurrence": "integer?" }] } }
```
- `focus` を渡すと、フォーカスも同時に当てる（1 回の RPC で済ませる）。形は `nvim_focus` の引数と同じ。
- `text` は Markdown ではなくプレーンテキスト。改行で複数行にできる。`position` が `eol` のときは 1 行だけ。
- dispatch：`annotate`
- 結果：`annotation 3 added above print.go:306`、`eol` なら `annotation 3 added at the end of print.go:306`（一覧も同じ言い方。id は `nvim_annotation_update` / `_remove` で使う）

### `nvim_step_in` — 定義へジャンプする

```json
{ "symbol": "string", "line": "integer?", "occurrence": "integer?" }
```
- `line` を省略すると、現在のフォーカス範囲から `symbol` を探す。フォーカスがなければカーソルの行。
- dispatch：`step_in`
- 結果の例
  ```
  → fmt/print.go:295 (Fprintln), depth 1
  295│func Fprintln(w io.Writer, a ...any) (n int, err error) {
  296│	p := newPrinter()
  ...
  301│}
  next: nvim_annotate to explain, nvim_step_in to go deeper, nvim_step_out to return
  ```
- `AMBIGUOUS` の場合は候補一覧（`file:line`）をテキストで返す。

### `nvim_step_out` — 呼び出し元へ戻る

- 引数：なし
- dispatch：`step_out`
- 結果：`← fmt/print.go:307 (func Println), depth 0` と、戻したフォーカスの範囲

### `nvim_references` — 参照の一覧

```json
{ "symbol": "string", "line": "integer?", "occurrence": "integer?" }
```
- 位置の決め方は `nvim_step_in` と同じ。表示は変えない。
- dispatch：`references`
- 結果：件数と、`file:line` とその行の中身の一覧。100 件まで。

### `nvim_expand` — 呼び出し先をその場に展開する

```json
{
  "symbol": "string",
  "line": "integer?",
  "occurrence": "integer?",
  "id": "integer?",
  "layout": "replace | split ?",
  "recursive": "boolean?",
  "scope": "project | all ?",
  "max_depth": "integer?",
  "lines": { "start": "integer", "end": "integer" }
}
```
- まだビューがなければ、読んでいる関数を元にビューを作り、そこで展開する。
- `line` は **元のファイルの行番号**。AI はビュー独自の行番号を知らないため。`id` で、どの展開の中を探すかを絞れる（0 は元のコード）。
- `layout` は `"replace"`（既定）か `"split"`（元のファイルの横に別ウィンドウで開く）。
- `recursive: true` で呼び出し先を再帰的に展開する。`scope` は `"project"`（既定）か `"all"`、`max_depth` は既定 `3`。
- `lines` で展開する本体の範囲を `{ start, end }`（元のファイルの行番号）に絞れる。省略して本体が 30 行を超えると先頭 30 行だけ表示し、残りを折りたたみ行にまとめる。
- dispatch：`expand`
- 結果：`expanded [2] doPrintln at fmt/print.go:1201 (depth 2)`、続けて中身のコード（`nvim_step_in` と同じ形）。

### `nvim_collapse` / `nvim_view_rows` / `nvim_close_view`

- `nvim_collapse { id }` → `collapse`
- `nvim_view_rows { start? }` → `view_rows`。ビューの中身を、深さ付きのツリーとしてテキストで返す。`│` の数が深さ。
  ```
  306│func Println(a ...any) (n int, err error) {
  307│	return Fprintln(os.Stdout, a...)
     ┌─ [1] Fprintln  print.go:295
  296││ 	p := newPrinter()
  ```
- `nvim_close_view {}` → `close_view`。結果は `nvim_where` と同じ形。

エラー `NO_VIEW` / `VIEW_OPEN` / `VIEW_STALE` / `NOT_EXPANDABLE` にも、次にすることのヒントを付ける。

### 管理系

- `nvim_annotation_update { id, text }` / `nvim_annotation_remove { id }` / `nvim_annotation_list {}`
- `nvim_clear { scope?: "focus" | "annotations" | "all" }`

## MCP サーバー内部の主要なメソッド

言語に依存しない擬似コードで書く。

```
// --- 接続 ---
resolveSockets() -> [socketPath]          // 良い順の候補
    1. 環境変数 EXPLORE_WITH_AI_SOCKET があれば、それだけを返す
    2. stdpath("state")/explore-with-ai/servers/*.json をすべて読む（nvim ごとに 1 ファイル）
       （MCP は nvim の stdpath を知らないので、OS ごとの既定パスを計算する。
        例：macOS / Linux は $XDG_STATE_HOME/nvim か ~/.local/state/nvim）
       読めない・形のおかしいファイルは、そのファイルだけを無視する
    3. pid が生きているものだけに絞り、cwd が自分の cwd と一致する（または親である）ものを、
       updated_at の新しい順（同じなら pid の大きい順）に返す
    4. 見つからなければ NOT_CONNECTED

connect() -> Client
    client = resolveSockets() を順に dial し、最初に繋がったもの
    info = dispatchRaw(client, "hello", {})
    if info.protocol != PROTOCOL_VERSION: error PROTOCOL_MISMATCH
    return client

// --- 呼び出し ---
dispatch(method, params) -> result | ToolError
    client = this.client ?? connect()
    try:
        res = client.call("nvim_exec_lua",
              ["return require('explore_with_ai.rpc').dispatch(...)", [method, params]])
    catch ConnectionError:
        this.client = connect()          // 1 回だけ再接続して再試行
        res = ...（同じ呼び出し）
    if res.ok: return res.result
    return ToolError(res.error.code, res.error.message, res.error.data)

// --- ツールの処理（全ツール共通の形） ---
handleTool(name, args) -> CallToolResult
    spec = TOOLS[name]                    // { method, toParams, format }
    result = dispatch(spec.method, spec.toParams(args))
    if result is ToolError:
        return { isError: true, content: [text(formatError(result))] }
    return { content: [text(spec.format(result))] }

// --- 整形 ---
（Go では format.Code / Location.String / format.Error / format.NextHint。以下は擬似コードでの名前）
formatCode(startLine, lines) -> "295│func Fprintln(...)\n296│..."   // 番号は、いちばん長い番号に合わせて右にそろえる
formatLocation(loc) -> "fmt/print.go:295 func Fprintln"
formatViewTree(rows) -> 深さ付きツリー
formatError(err) -> "[NO_LSP] no LSP client for main.go\nhint: use nvim_read and nvim_open instead"
nextHint(toolName) -> "next: ..."         // ツールごとに、次にできる操作を 1 行
```

- **ツールの定義はデータとして持つ**：`TOOLS = { nvim_step_in: { method: "step_in", schema, description, toParams, format } ... }`。ツールを追加するときは、ここに 1 行足して Lua 側の API を書くだけで済むようにする。
- **タイムアウト**：`dispatch` 全体（接続とやり直しも含む）に 10 秒の上限を設ける。超えたら接続を捨て、`NOT_CONNECTED` を返す。レジストリのファイルを読む処理だけは途中で止められないので、応答しないネットワークドライブがあると上限を超えることがある。LSP のタイムアウトは Lua 側で別に持っているので、MCP 側の上限はそれより長くする。

## テスト

- **単体テスト**：`format*` と `resolveSockets`（ダミーの servers/*.json を使う）。
- **結合テスト**：`nvim --headless --listen <tmp>` で nvim を起動し、プラグインを読み込んでから、MCP サーバーに `tools/call` を送る。結果のテキストと、nvim の状態（extmark の数、カーソルの位置、`&modified` が 0 のままであること）を確かめる。
- **分け方**：nvim を起動するテストのファイルには `//go:build integration` を付ける。`go test ./...`（開発シェルの `test-go`）は単体テストだけ、`go test -tags integration ./...`（`test-integration`）は結合テストも含めて実行する。
- **nvim の用意**：`internal/nvimtest` の `Start(t)` を使う（テスト専用の道具。`httptest` と同じ位置づけ）。`nvimtest_test.go` はこの道具自体の自己テストで、これも nvim を使うので `integration` タグを付ける。
