# Phase 2：解説の差し込み

## 目的

AI の解説を **ファイルに書き込まずに** コードの間へ表示できるようにする。このプラグインの中心の機能。LSP がなくても、Phase 1 の `nvim_open` / `nvim_focus` と組み合わせれば、コードリーディングの体験が一通り成り立つ。

## ゴール

### Lua 側

| モジュール | 作るもの |
|---|---|
| `core/layout.lua` | `wrap(text, width)`。`strdisplaywidth` で幅を数える（日本語は 1 文字 2 マス）。純粋関数としてユニットテストする |
| `core/annot.lua` | `virt_lines` の extmark の追加・更新・削除。先頭の目印（`▍` など）、対象行のインデントに揃える、`above` / `below` |
| `api.lua` | `annotate`（`focus` を同時に指定できる） / `update_annotation` / `remove_annotation` / `clear_annotations` / `list_annotations` / `clear` |
| `state.lua` | `annotations`（id → `{ buf, extmark_id, text, position }`）。折り返す前の元のテキストを持つ |
| `init.lua` | `ExploreWithAiAnnotation` / `ExploreWithAiAnnotationSign` の定義。`WinResized` / `VimResized` で全部の解説を折り返し直す |

仕様の [解説まわりの注意点](../spec/lua.md#解説まわりの注意点) にある問題はすべてこのフェーズで対応する。

- 1 行目の上の解説：`topfill` を設定して見えるようにする
- 閉じた fold の中の行：`:{行}foldopen` でその部分だけ開く
- 解説を付けた行が編集・削除されたとき：行番号は `nvim_buf_get_extmark_by_id` で取り直す
- `focus` の表示位置の計算に、解説の高さを含める（`nvim_win_text_height`）

### MCP 側

| ツール | dispatch | annotations |
|---|---|---|
| `nvim_annotate` | `annotate` | `destructiveHint: false` |
| `nvim_annotation_update` | `update_annotation` | `destructiveHint: false` |
| `nvim_annotation_remove` | `remove_annotation` | `destructiveHint: false` |
| `nvim_annotation_list` | `list_annotations` | `readOnlyHint` |
| `nvim_clear` | `clear` | `destructiveHint: false` |

- `instructions` に「解説は短く、3〜5 行。長くなるなら場所を分ける」「コードのコメントとして書き込まない」を加える。
- `nvim_where` の `annotations` の数を本物にする。

### ユーザー側

| キー | 動作 |
|---|---|
| `<leader>ah` | 解説の表示・非表示を切り替える（消さずに隠す） |
| `<leader>ac` | 解説とフォーカスをすべて消す |

- キーマップは `setup()` のオプションで無効にしたり、キーを変えたりできるようにする。

## 非ゴール

| 作らないもの | 理由 | 扱う時期 |
|---|---|---|
| 解説の永続化（ファイルを閉じて開き直したときに復元する） | 保持の単位（ファイルかバッファか）が未決。このフェーズは **バッファ単位・バッファを消したら消える** で作る | → 未定 |
| 長い解説をフローティングウィンドウに逃がす | 仕様の未決事項。まず折り返しだけで使ってみる | → 未定 |
| 解説の中の Markdown（太字・コード・リンク）の表示 | 解説はプレーンテキスト | → 未定 |
| 解説の中のコードに色を付ける | | → 未定 |
| セッション（`start_session` / `end_session`）・読書ノートの書き出し | 解説が一通り動いてから設計する | → 未定 |
| ユーザーが解説を編集・返信する操作 | 解説は AI が書くもの | → 未定 |
| `<leader>a?`（カーソル位置について AI に質問する） | AI クライアント側の仕組みが必要 | → 未定 |
| 展開ビューの中での解説 | ビューの設計と一緒に決める | → Phase 4 で決める |
| LSP・展開ビュー | | → Phase 3・4 |

## 完了条件

- [ ] AI が `nvim_annotate` で付けた解説が、指定した行の上（または下）に、対象行のインデントに揃って表示される
- [ ] 日本語を含む長い解説が、ウィンドウ幅で折り返される。ウィンドウの幅を変えると折り返し直される
- [ ] 1 行目の上の解説、閉じた fold の中の行の解説が見える
- [ ] 解説を付けた行の上に行を追加・削除しても、解説が正しい行についていき、`nvim_annotation_list` の行番号も正しい
- [ ] `<leader>ah` で隠して戻せる。`<leader>ac` で全部消える
- [ ] 解説を何度付け直しても、`&modified` が 0 のまま・undo 履歴が増えていない
- [ ] テスト
  - Lua：`layout.wrap`（全角・タブ・空行・幅ちょうど）、extmark の追加・更新・削除、リサイズ後の折り返し、`topfill`
  - Go：5 ツールの結合テスト、`nvim_annotate` に `focus` を付けたときに RPC が 1 回であること

## 未決事項

- [x] 解説の目印と、初期の色 → `▍` と緑系の斜体（絵文字は端末によって幅がずれることがある）
- [x] 1 つの行に複数の解説を付けたときの並び順 → 付けた順（id 順と同じ）に上から
- [x] `<leader>ah` で隠している間に AI が `annotate` したとき → 隠したままにし、隠れていることを AI に返す
