# Phase 3：LSP でのナビゲーション

## 目的

AI が **定義ジャンプ（gd 相当）でコードをステップイン** しながら読み進め、読み終えたら呼び出し元へ戻れるようにする。ここで作る「定義の取得」と「関数の範囲の計算」は、Phase 4 の展開ビューでもそのまま使う。

## ゴール

### Lua 側

| モジュール | 作るもの |
|---|---|
| `core/nav.lua` | `definition`：`client:request_sync("textDocument/definition")` で同期取得。`Location` と `LocationLink` の両方に対応。`offset_encoding`（gopls は utf-16）に合わせた位置の変換 |
| | `references`：`textDocument/references` を同期取得 |
| | `function_range`：treesitter で定義位置を囲む関数のノード（`function_declaration` / `method_declaration` など）を求める。見つからなければ ±15 行 |
| | `find_symbol`：範囲の中から `symbol` の `occurrence` 番目を探して、位置を返す |
| `api.lua` | `step_in` / `step_out` / `references`。`open` の `symbol` 引数 |
| `state.lua` | `stack`（`{ buf, file, line, col, range }`） |

- LSP のタイムアウトは設定できるようにする（既定値はこのフェーズで決める）。MCP 側の 10 秒より短くする。
- 定義が 2 件以上なら、ジャンプせずに候補を返す（`AMBIGUOUS`）。
- ジャンプ先は自動でフォーカスする。

### MCP 側

| ツール | dispatch | annotations |
|---|---|---|
| `nvim_step_in` | `step_in` | `destructiveHint: false` |
| `nvim_step_out` | `step_out` | `destructiveHint: false` |
| `nvim_references` | `references` | `readOnlyHint` |

- `nvim_step_in` の結果に、定義全体のコードを入れる（AI が追加で `nvim_read` しなくて済むように）。
- `AMBIGUOUS` のときは候補（`file:line`）をテキストで返し、「1 つ選んで `nvim_open` する」とヒントを添える。
- `nvim_open` に `symbol` 引数を加える。
- `nvim_where` の `step depth` を本物にする。
- `instructions` に基本の流れ（where → focus → annotate → step_in）を加える。

### エラーコード

このフェーズで加えるもの：`NO_LSP` / `NO_DEFINITION` / `AMBIGUOUS` / `LSP_TIMEOUT` / `STACK_EMPTY`

## 非ゴール

| 作らないもの | 理由 | 扱う時期 |
|---|---|---|
| 型定義（`typeDefinition`）・実装（`implementation`）へのジャンプ | まず定義だけ。必要になったら `step_in` の `kind` 引数として足す | → 未定 |
| コール階層（`callHierarchy`） | `references` で代わりになるか、使ってから判断する | → 未定 |
| LSP がないときの代わりの手段（ctags・grep・treesitter だけでの定義探し） | `NO_LSP` を返し、`nvim_read` / `nvim_open` で進めてもらう | → 未定 |
| 1 つのバッファに LSP クライアントが複数あるときの結果のまとめ | `definition` に対応している最初のクライアントだけを使う | → 未定 |
| nvim 本体のジャンプリスト（`<C-o>`）との統合 | AI の履歴は `state.stack` に別に持つ。ジャンプリストには、`open` と同じく移動前の位置を残すだけ | 作らない |
| スタックの中身を AI に一覧で見せるツール | `nvim_where` の深さで足りるか、使ってから判断する | → 未定 |
| 読み終えた関数を解説ごと畳む（「読了」の印） | 折りたたみ自体が保留中 | → 未定 |
| 呼び出し先をその場に展開する | | → Phase 4 |
| Go 以外の言語での動作保証 | gopls で確かめる。treesitter のノード名は言語ごとに違うので、他の言語は ±15 行の代替で動けばよい | → 未定 |

## 完了条件

- [ ] Go のコードで、`nvim_step_in { symbol = "Fprintln" }` で定義へ飛び、定義全体のコードが返り、そこにフォーカスが当たる
- [ ] 2 段以上ステップインしてから `nvim_step_out` で 1 段ずつ戻れる。戻った先のフォーカス範囲も元どおり
- [ ] マルチバイト文字を含む行でも、`symbol` の位置が正しく LSP に渡る（utf-16 の変換）
- [ ] 定義が複数のときは移動せず、候補が返る
- [ ] LSP がないバッファ、遅い LSP、スタックが空のときに、それぞれのエラーとヒントが返る
- [ ] ステップインした先のファイル（新しく開いたもの）も含め、`&modified` が 0 のまま
- [ ] テスト
  - Lua：`find_symbol`（`occurrence`・マルチバイト）、`function_range`（Go の関数・メソッド・関数リテラル）、スタックの積み下ろし
  - Go：gopls を使う結合テスト（CI で gopls がなければスキップ）

## 未決事項

- [x] LSP のタイムアウトの既定値 → 5 秒（`lsp_timeout_ms`）
- [x] `step_in` で定義のファイルを開くとき、ユーザーのバッファ一覧に残すか → `open` と同じく残す
- [x] `step_out` で戻ったあと、ステップインで開いたバッファを閉じるか → 閉じない
- [x] 定義全体が長いとき（数百行）に、`step_in` の結果をどこまで返すか → `read_range` と同じく 500 行まで。続きは `next` で読む
