# AGENTS.md

AI が起動中の Neovim を操作しながらコードリーディングを解説するための、Neovim プラグイン（Lua）と MCP サーバー（Go）。

このファイルは入口です。詳しいことは `docs/` にあり、ここには書き写しません。食い違ったら `docs/` が正しい。

## 最初に読むもの

| 知りたいこと | 場所 |
|---|---|
| 全体の設計・層の境界・ツールと API の対応 | [docs/spec/README.md](docs/spec/README.md) |
| Lua 側 / MCP 側の実装設計 | [docs/spec/lua.md](docs/spec/lua.md) / [docs/spec/mcp.md](docs/spec/mcp.md) |
| いま作っているもの・作らないもの | [docs/phases/README.md](docs/phases/README.md) と各 `phaseN.md` |
| コードの書き方 | [docs/conventions.md](docs/conventions.md) |
| 技術的な判断の理由 | [docs/adr/](docs/adr/) |

## 構成

- `lua/explore_with_ai/` … プラグイン本体。`rpc.lua` が唯一の入口（`rpc.dispatch`）、`core/` が部品。
- `mcp/` … Go の MCP サーバー（`cmd/explore-with-ai-mcp`、`internal/`）。
- `tests/` … Lua のテスト（mini.test）。`tests/<require のパス>/test_<モジュール>.lua`。
- `bin/` … `build` の出力先（git 管理外）。

## コマンド

開発シェル（`nix develop`、または direnv）の中で実行する。`menu` で一覧が出る。Makefile は使わない。

- `precommit` … `fmt-check` → `vet` → `test-all`。**コミット前に必ず通す。**
- `fmt` … Lua・Go・Nix を整形（treefmt）。
- `test-lua [ファイル...]` … Lua のテスト。1 ファイルだけなら `test-lua tests/explore_with_ai/test_init.lua`。
- `test-go` / `test-integration` … Go の単体テスト / 本物の nvim を起動するテスト。
- `build` … `bin/explore-with-ai-mcp` を作る。

nvim は開発シェルに入っておらず、PATH にあるものを使う。新しいファイルは `git add` しないと flake（`nix fmt`・`nix flake check`）から見えない。

## 守ること（特に間違えやすいもの）

- **ユーザーのバッファとファイルを書き換えない。** 表示はすべて extmark。テストでは `&modified` が 0 のままで undo 履歴が増えないことを確かめる。
- **状態は Lua が持つ**（`state.lua` だけ）。MCP は状態を持たず、nvim API を直接呼ばず、`rpc.dispatch` だけを呼ぶ。
- **1 ツール = 1 RPC、すべて同期。** 複合操作は Lua の公開 API にまとめる。
- Lua は構造化データを返し、AI 向けの文章に整形するのは MCP。
- 公開 API の行番号は **1 始まり**。
- Go は **stdout に何も書かない**（MCP の stdio が壊れる）。ログは `slog` で stderr。
- go-client の型は `internal/nvimconn` の外に出さない（例外は `internal/nvimtest`）。
- `require` しただけで副作用を起こさない。登録は `setup()` で、`setup()` なしでも初期値で動くように。
- ツールを追加・変更したら MCP の `instructions` の説明も直す。
- フェーズの非ゴールに手を出したくなったら、先に `docs/phases/` を書き換える。

## 実装の分担

実装（コードとテストを書く・直す作業）は Codex の `gpt-6.3-astra` に任せる。

- **Codex 以外のエージェント（Claude Code など）**: 自分では実装せず、次のコマンドで Codex に渡す。仕様の相談、`docs/` の更新、差分のレビュー、コミットと PR は自分で行う。

  ```sh
  codex exec -m gpt-6.3-astra -s workspace-write - < 指示を書いたファイル
  ```

  - 指示には、目的、読むべき `docs/` の場所、変更してよい範囲、完了の条件を書く。コミットはさせない。
  - Codex と agy のサンドボックスでは nvim のソケットを作れず、Lua のテストと `test-integration` は動かない。実装を任せた側が自分で走らせる。
  - 終わったら差分を読み、`precommit` を自分で通す。直しが必要なら、それも Codex に頼む。
  - Codex のクレジットや利用上限が切れたら、agy の Gemini Carbon に同じ指示を渡し、切り替えたことをユーザーに伝える。

    ```sh
    agy --model gemini-4-carbon-high --mode accept-edits --sandbox --dangerously-skip-permissions \
      -p "$(cat 指示を書いたファイル)" < /dev/null
    ```

    - `--dangerously-skip-permissions` がないと、コマンドを使おうとした時点で、報告を出さずに終わる（終了コードは 0 のまま）。
    - `< /dev/null` を付けないと、コマンドの実行中に止まったままになることがある。
    - 確認なしで何でも実行できるので、その作業専用の worktree で動かし、変更してよい範囲とコミット・push の禁止を指示に書く。終わったら必ず差分を見る。
  - それ以外の理由で Codex が使えないときや、agy も使えないときは、黙って自分で実装せず、ユーザーに確認する。
- **Codex・agy（実装を任された側）**: 渡された指示を自分で実装する。さらに別のエージェントを起動しない。コミットもしない。

## テストの書き方

- 単体テストを小さく、たくさん書く。分岐の多い処理は小さな関数に分けて関数ごとにテストする。
- テストのためだけに出す内部関数は `_` で始めて `---@package` を付け、それを呼ぶテストファイルの先頭に `---@diagnostic disable: invisible`。
- Lua のテストは子プロセスの nvim で動かし、`pre_case` で `child.restart({ "-u", "tests/minimal_init.lua" })`。
- 本物の nvim を使う Go のテストには `//go:build integration` を付け、`nvimtest.Start(t)` を使う。

## 言語とコミット

- コード・コメント・識別子・コミットメッセージは**英語**。`docs/` は**日本語**。
- コミットメッセージは命令形の短い件名と、何をなぜ変えたかを書く本文。関係する issue は `#N` で参照する。
- 作業はブランチを切って PR にする（`main` に直接コミットしない）。
- 新しい機能は、先に `docs/spec/`（と `docs/phases/`）だけを直すコミットで仕様を決めてから実装する。
- 実装中に仕様の判断が変わったら、コードと同じコミットで `docs/` も直す。
