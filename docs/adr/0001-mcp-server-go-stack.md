# ADR 0001: MCP サーバーを Go + 公式 go-sdk + neovim/go-client で作る

- 状態：採用
- 日付：2026-12-19
- 関連：[docs/spec/mcp.md](../spec/mcp.md)

## 背景

MCP サーバーは、AI クライアント（Claude Code）と stdio で話し、nvim とは msgpack-RPC（Unix ドメインソケット）で話す薄い翻訳層である。状態は持たない。実装言語・MCP SDK・nvim クライアントを決める必要がある。

候補にした言語は Go と TypeScript（`@modelcontextprotocol/sdk` + `neovim` パッケージ）。

## 決定

| 用途 | 採用 | バージョン | 理由 |
|---|---|---|---|
| 言語 | Go | 1.27（手元は go1.27.5） | 単一バイナリで配布でき、起動が速い（stdio サーバーはツール呼び出しのたびではないが、Claude Code の起動ごとに立ち上がる）。gopls などの周辺ツールもそろっている |
| MCP SDK | **`github.com/modelcontextprotocol/go-sdk`**（公式） | v1.9.1（2026-12-07） | 下の比較を参照 |
| nvim クライアント | **`github.com/neovim/go-client`** | `main` の擬似バージョン `v1.2.2-0.20250329112048-7088209f9f86` | 公式。使うのは `nvim.Dial` / `(*Nvim).ExecLua` / `Close` だけ |
| ログ | 標準ライブラリ `log/slog` | — | **stdout は MCP のメッセージ専用なので、ログは必ず stderr に出す** |
| JSON Schema | go-sdk が使う `github.com/google/jsonschema-go` | go-sdk に従う | ツールの引数の構造体からスキーマを生成する |
| テスト | 標準ライブラリ `testing` | — | 単体テストと、headless nvim を使った結合テスト |

## 理由

### 言語：Go

- 単一のバイナリで配布でき、Node.js などのランタイムが要らない。
- 起動が速い。stdio サーバーは Claude Code を起動するたびに立ち上がる。

### MCP SDK：公式 go-sdk

| | 公式 `modelcontextprotocol/go-sdk` | `mark3labs/mcp-go` |
|---|---|---|
| 最新版 | v1.9.1（2026-12-07） | v1.10.0（2026-12-15） |
| 2026-07-28 版の仕様 | 対応（v1.7.0 から）。旧版（2025-11-25 以前）にも対応 | 対応（2026-07-28 から 2024-11-05 まで） |
| メンテナンス | MCP の仕様と一緒に開発されている（Google と共同） | コミュニティ製 |
| 利用者 | 少なめだが、Grafana・Stacklok・neo4j-labs などが mcp-go から移行中 | 多い（スター数・依存プロジェクト数とも多い） |
| API | 低め。ツールの結果を作るヘルパーは自分で書く | 高め。ヘルパーが豊富 |

**公式 SDK を採用する。** 理由は次の 3 つ。
1. 2026-07-28 版でプロトコルが大きく変わったように、MCP の仕様はまだ動いている。仕様と一緒に開発されている SDK の方が追従が早い。
2. v1 系の互換性が保証されている。
3. 今回のサーバーはツールを並べるだけの薄い層なので、API が低めでも困らない。足りないヘルパー（テキストの結果、エラーの結果）は数行で書ける。

**注意点**（移行した他プロジェクトの報告から）
- 公式 SDK の stdio トランスポートは、stdin が閉じるとエラーを返す（`nil` ではない）。終了処理とテストで、このエラーを正常終了として扱う。


### nvim クライアント：neovim/go-client

- 最後のタグは v1.2.1（2022-01）で、`main` の最終コミットも 2025-03 と、更新は少ない。
- ただし msgpack-RPC はほぼ変わらない仕様で、使う API もごくわずかなので、問題ないと判断した。
- **動作確認済み**：go1.27.5 から nvim 0.12.7 のソケットへ `nvim.Dial` で接続し、`ExecLua` に引数（文字列とテーブル）を渡して、Lua のテーブルを Go の `map[string]any` として受け取れた。
- 万一問題が出たときの代替：`github.com/vmihailenco/msgpack` などで、msgpack-RPC のクライアントを自分で書く（必要なのは `nvim_exec_lua` を呼ぶことだけなので、小さく済む）。


## 結果

- MCP の仕様が変わったときは、公式 SDK を上げれば追従できる。
- SDK のヘルパーが少ないぶん、`internal/format` などで結果を作る処理を自分で持つ。
- go-client に問題が出たら、msgpack-RPC の小さなクライアントに置き換える。置き換えるのは `internal/nvimconn` の中だけで済むように、go-client の型をそこから外に出さない。

## 参考

- [modelcontextprotocol/go-sdk Releases](https://github.com/modelcontextprotocol/go-sdk/releases)
- [go-sdk v1.7.0（2026-07-28 版の仕様に対応）](https://github.com/modelcontextprotocol/go-sdk/releases/tag/v1.7.0)
- [Beta SDKs for the 2026-07-28 MCP Spec Release Candidate](https://blog.modelcontextprotocol.io/posts/sdk-betas-2026-07-28/)
- [Go MCP SDKs compared（devinsba/mcp-gateway #20）](https://github.com/devinsba/mcp-gateway/issues/20)
- [grafana/mcp-grafana：公式 SDK への移行 PR #1180](https://github.com/grafana/mcp-grafana/pull/1180)
- [StacklokLabs/mkp：公式 SDK への移行 #219](https://github.com/StacklokLabs/mkp/issues/219)
- [neo4j-labs/neo4j-mcp-canary：公式 SDK への移行 PR #8](https://github.com/neo4j-labs/neo4j-mcp-canary/pull/8)
- [neovim/go-client](https://github.com/neovim/go-client)
