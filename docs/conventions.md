# コーディング規約

設計上の約束（どの層が何を持つか、バッファを書き換えないなど）は [spec/](spec/README.md) にあります。ここには、コードの書き方の約束だけをまとめます。

## 共通

- **言語**：コード中のコメント・識別子・コミットメッセージは**英語**。`docs/` は日本語。
- **開発環境**：`nix develop`（direnv を使うなら `.envrc` の `use flake`）。Go・StyLua などのバージョンは `flake.lock` で固定する。nvim は開発シェルに入れず、各自の PATH にあるものを使う（開発シェルの nvim が、自分用に設定した nvim を覆い隠さないように）。テストもその nvim で実行される。
- **タスク**：開発シェルのコマンドで実行する（`menu` で一覧が出る）。Makefile は使わない。
- **コミット前**：`precommit`（`fmt-check` → `vet` → `test-all`）が通ること。整形は `fmt`（`nix fmt` と同じ）。
- **flake から見えるのは git に追加したファイルだけ**：新しいファイル（設定ファイルなど）は `git add` してから `nix flake check` や `nix fmt` を実行する。

## Lua

### 整形

- StyLua で整形する（設定は `stylua.toml`：スペース2つ、1行100桁、文字列はダブルクォート、関数呼び出しの括弧は省略しない）。

### モジュールの形

```lua
---@class explore_with_ai.core.nav
---@field foo string
local M = {}

M.foo = "..."

---@param bar integer
---@return string
function M.baz(bar) ... end

return M
```

- `local M = {}` に詰めて、最後に `return M`。
- モジュールの表には `---@class` を付け、フィールドは `---@field` で宣言する。クラス名は `require` のパス（`explore_with_ai.core.nav` など）にそろえる。
  - 代入のたびに `---@type` を付けたり、型を付けるためだけに `M.x = nil` を書いたりしない。
- 公開する関数には `---@param` と `---@return` を付ける。

### 副作用

- `require` しただけでは何も起こさない。キーマップ・autocmd・ハイライトグループの登録は `setup()` で行う。
- autocmd は `nvim_create_augroup(name, { clear = true })` の中に作る（`setup()` が2回呼ばれても二重に登録されないように）。
- `setup()` が呼ばれなくても初期値で動くようにする（AI は RPC から `setup()` を通らずに呼ぶ）。
  - ただし `registry`（`servers/<pid>.json` への登録）は `setup()` で始める。`setup()` を呼ばない使い方には対応しない。

### 状態と表示

- 状態は `state.lua` にだけ置く。ほかのモジュールは状態を持たない。
- ユーザーのバッファを書き換えない。表示はすべて extmark で行い、役割ごとの名前空間（`explore_with_ai_*`）に入れる。

### 行番号

- 公開 API（`api.lua`）の引数と戻り値は **1 始まり**。0 始まりへの変換は、nvim の API を呼ぶ直前で行う。

### テスト

- テストフレームワークは [mini.test](https://github.com/nvim-mini/mini.test)。flake の input で固定していて、開発シェルが環境変数 `EXPLORE_WITH_AI_MINI_TEST` でパスを渡す。
- `tests/<require のパスのディレクトリ>/test_<モジュール名>.lua` に置く（例：`explore_with_ai.core.nav` → `tests/explore_with_ai/core/test_nav.lua`）。mini.test は `tests/**/test_*.lua` を集める。
- 各テストは子プロセスの nvim（`MiniTest.new_child_neovim()`）で動かし、`pre_case` で `child.restart({ "-u", "tests/minimal_init.lua" })` してテスト間で状態を持ち越さない。
- `tests/minimal_init.lua` は `runtimepath` を作り直す（リポジトリ・mini.test・nvim 本体だけにする）。ユーザーの nvim の設定やプラグインを読み込まないため。
- 1ファイルだけ実行するときは `test-lua tests/explore_with_ai/test_init.lua`。
- **単体テストはなるべく書き、1 つのテストが保証する範囲を小さくする**。分岐の多い処理は小さな関数に分け、関数ごとにテストする。失敗したときに、どの関数が悪いかがすぐ分かるように。
  - テストのためだけに公開する内部の関数は、名前を `_` で始め、`---@package` を付ける（例：`M._decode`）。モジュールの外からは呼ばない。`---@package` があれば、外のファイルから使ったときに lua-language-server が警告（`invisible`）を出す。
  - 内部の関数を呼ぶテストのファイルは、先頭に `---@diagnostic disable: invisible` を書く（意図して内部に触れていることを示す）。
  - それらを組み合わせる公開の関数のテストでは、組み合わせて足した分だけを確かめる（部品の分岐をもう一度確かめない）。

## Go

### 整形と検査

- `gofmt` と `go vet` を通す。`vet` は `integration` タグの有無の両方で実行する（開発シェルの `vet` がこの両方を行う）。

### 依存の閉じ込め

- go-client（`github.com/neovim/go-client`）の型は `internal/nvimconn` の外に出さない。例外はテスト専用の `internal/nvimtest`。

### 出力とログ

- **stdout に何も書かない**。stdout は MCP の stdio トランスポートが使うので、1バイトでも混ざると通信が壊れる。
- ログは `log/slog` で stderr に出す。

### エラー

- 呼び出し元に返すときは `fmt.Errorf("doing x: %w", err)` で包み、何をしていて失敗したかを足す。
- 後片付けなどで、わざと無視するエラーは `_ =` で明示する。

### テスト

- テスト用の補助関数は `testing.TB` を受け取り、最初に `t.Helper()` を呼ぶ。
- 後片付けは、資源を作った直後に `t.Cleanup` で登録する。
- 本物の nvim を起動するテストのファイルには `//go:build integration` を付ける。nvim は `nvimtest.Start(t)` で用意する。
