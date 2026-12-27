# Lua 側の実装設計

全体の設計は [README.md](README.md) を参照。

MCP から呼ばれる入口は `rpc.dispatch` だけ（[README.md](README.md) の「階層設計」を参照）。公開 API はどれも **同期で構造化データ（テーブル）を返す**。AI 向けの文章にするのは MCP 側。

## モジュール構成

```
lua/explore_with_ai/
├── init.lua          # setup()：ハイライト定義・autocmd・registry の開始・ユーザーコマンド
├── rpc.lua           # L3: dispatch(method, params, remaining_ms?)・hello・エラーの形をそろえる
├── api.lua           # L2: 公開 API（MCP ツールと 1 対 1）
├── errors.lua        # raise(code, message, data)：意図したエラーを投げる
├── state.lua         # 状態（AI が操作するウィンドウ・ジャンプ履歴・フォーカス・解説）
└── core/             # L1
    ├── args.lua      # 見出しに出す、引数とパラメータの対応
    ├── nav.lua       # LSP 定義・参照、ファイルを開く、treesitter で関数の範囲
    ├── focus.lua     # フォーカスのハイライト・スクロール位置
    ├── annot.lua     # 解説（virt_lines）の追加・更新・削除・再描画
    ├── layout.lua    # 折り返し・表示幅の計算（純粋関数）
    ├── text.lua      # ファイルを開いたときと同じ読み方（文字コード・改行）
    ├── stack.lua     # step_in の呼び出し位置・表示・フォーカスを控えて、戻す
    ├── view.lua      # 展開ビュー（行のリスト・展開・閉じる・描き直し・位置の変換）
    └── registry.lua  # ソケット情報の書き出し（servers/<pid>.json）
```

## 共通ルール

- **バッファを変更しない**：使うのは extmark・ウィンドウローカルなオプション・カーソル移動だけ。`nvim_buf_set_lines` などは使わない。
- **ユーザーの設定を壊さない**：ウィンドウオプションやfoldの設定は変更しない（折りたたみは保留中）。
- **名前空間を役割ごとに分ける**：`explore_with_ai_focus` / `explore_with_ai_annot`。消すときは名前空間ごと消す。
- **対象ウィンドウ**：AI が操作するウィンドウを `state.win` に固定する。選び方は「対象のウィンドウの選び方」を参照。ユーザーが別のウィンドウへ移っても、AI はそのウィンドウを操作し続ける（`nvim_win_call` を使う）。
- 描画後は `vim.cmd.redraw()` を実行する。ターミナルにフォーカスがなくても画面が更新されるようにするため。

## API ごとの処理

### 引数の確認とエラー

- `api` の関数は、引数を **1 つの表** で受け取る（`rpc.dispatch` の `params` をそのまま渡せる）。msgpack の nil（`vim.NIL`）は、省略されたものとして扱う。
- 意図したエラーは、必ず `error({ code, message, data })` の形で投げる。投げるのは `errors.raise(code, message, data)` だけにして、書き忘れを防ぐ。
- 引数の確認に `vim.validate` は使わない。文字列でエラーを投げるので、`rpc.dispatch` がプラグインのバグ（`INTERNAL`）と見分けられないため。専用の小さな確認関数を使い、`INVALID_ARGS` を投げる。
- `INVALID_ARGS` のメッセージには、どの引数が問題かを入れ子の位置まで書く（例：`ranges[2].start: expected a line between 1 and 120, got 500`）。`data.arg` にも同じ位置（`ranges[2].start`）を入れる。
- 確認は、画面や `state` を変える前にすべて済ませる。

### 対象のウィンドウの選び方

`state.win` がまだないか、閉じられていたら、current window を選んで `state.win` に入れる。current window がフローティング（telescope や lazygit などの小窓）なら、今のタブの最初の、フローティングでないウィンドウにする。

### パス

- 受け取るとき：絶対パスか、nvim 全体の cwd（`getcwd(-1, -1)`）を基準にした相対パス。`~` も展開する。
- 返すとき：cwd の下なら相対パス、そうでなければ絶対パス。名前のないバッファは空文字列。返したパスは、そのまま引数に使える。

### `get_location()`

戻り値：`{ file, line, col, word?, symbol?, focus?, annotations, depth, view? }`

- `state.win` のカーソルの位置。`line` は 1 始まり、`col` は 1 始まりのバイト位置。`word` はカーソル下の単語。
- `symbol`：位置を囲む関数の名前。treesitter で親のノードをたどり、関数のノードの `name` から取る。パーサーがない・関数の外・名前がないときは入れない。
- `focus`：`{ file, ranges = { { start, end } } }`。フォーカスがなければ入れない。範囲はバッファの編集（`nvim_buf_attach` の `on_lines`）に合わせて更新するので、上に行が増減しても今の行番号になる。行を同じ数の行で置き換えた（`gcc` など）ときは動かない。範囲の行がすべて消えたら、残っているいちばん近い行になる。undo すれば元の範囲に戻る。
- `annotations`：すべてのバッファの解説の数。`depth`：`step_in` のスタックの深さ。

### `read_range(file?, start, end)`

戻り値：`{ file, start, end, lines, total, next? }`

- `file` を省略すると `state.win` のバッファ。読み込み済みのバッファがあれば、その内容（保存していない変更も含む）を返す。なければファイルから直接読み、バッファは作らない。文字コードは、開いたときと同じ結果になるように `fileencodings` の順に試して UTF-8 に変換する（どれにも合わなければ latin1）。UTF-8 として正しくないバイトが残るときは、RPC で送れるように `�` に置き換えて返す。
- `start` が最後の行（`total`）より後ろなら `INVALID_ARGS`。`end` が後ろなら最後の行までに縮める。
- 一度に返すのは **500 行** まで。それより長ければ先頭の 500 行だけを返し、続きの最初の行番号を `next` に入れる。エラーにすると AI が範囲を決め直してもう一度呼ぶことになるため。

### `open(file, line?, symbol?)`

1. すでに読み込まれているバッファがあれば、それを使う（まだ保存していない新しいファイルも含む）。なければディスクを見て、ファイルがなければ `FILE_NOT_FOUND`（ディレクトリも同じ）。`line` がファイルの中かを確かめる。ここまでは画面を変えない。
   - `:edit` は使わない。同じファイルを開いているときに読み直しが起き、未保存の変更があると失敗するため。
2. 今の位置をジャンプリストに残し（ユーザーが `<C-o>` で戻れるように）、`state.win` にバッファを表示する。バッファの一覧（`:ls`）にも載せる。すでに表示していればそのまま使う。
   - 読み込みは `state.win` の中で行う。ユーザーの `FileType` / `BufReadPost` の autocmd が、ウィンドウの設定や前回のカーソル位置の復元をするため。画面の外で読み込むと、それが効かない。
   - 確認の画面が出ると、ユーザーが答えるまで RPC が止まるので、出ないようにする。
     - 異常終了した nvim のスワップファイルが残っている：読み取り専用で開く。
     - 開いた後に、ディスク上のファイルが変わっている：行を確かめる前に `:checktime` で確認を済ませる。未保存の変更があれば、バッファの内容を残し、`vim.notify` でユーザーに知らせる。なければ、ユーザーの `autoread` に従う。
   - `state.win` に `winfixbuf` が付いていて、別のファイルを表示することになるなら、何も変えずに `WINDOW_FIXED` を返す。
   - ユーザーの autocmd がエラーを出しても、読み込みと表示ができていれば成功とする。
3. `line` があれば、カーソルをその行の最初の空白でない文字に置き、`focus` と同じ処理でその行をハイライトする。なければ、カーソルは nvim が覚えている位置のままにし、前のフォーカスを消す。
4. 戻り値：`{ file, line, col, symbol? }`（`get_location` と同じ意味）

- `symbol` があれば、`line` の行（なければファイルの全体）で最初に見つかったところにカーソルを置き、その行をハイライトする。探し方は `focus` と同じ。なければ `SYMBOL_NOT_FOUND` で、画面は変えない。
- `col` の引数は作らない。同じ行の中での位置合わせは `symbol` で行う。

### `step_in({ symbol, line?, occurrence? })`

1. **呼び出しの位置を決める**：`line` があればその行、なければ現在のフォーカス範囲（`state.win` のバッファにあるものだけ。順に）から `symbol` を探す。フォーカスもなければカーソルの行を使う。`occurrence` は、探す範囲の全体で上から何番目か（1 始まり、省略すると 1）。範囲が重なっていても、同じところは 1 回だけ数える。探し方は `focus` の `symbol` と同じ。なければ `SYMBOL_NOT_FOUND`。
2. `client:request_sync("textDocument/definition", params, timeout, buf)` で定義の位置を **同期で** 取得する（RPC の中から呼んでも動くことを確認済み）。
   - 使うクライアントは、`textDocument/definition` に対応している最初のもの（id 順）。なければ `NO_LSP`。
   - 位置は、バッファの行のテキストから `vim.str_utfindex` でクライアントの `offset_encoding` に変換する。カーソルは動かさない。
   - `vim.lsp.buf.definition()` は非同期で結果を返さないので使わない。
   - `Location` / `Location[]` / `LocationLink[]` を同じ形 `{ path, line, col }` にそろえる。`LocationLink` は `targetSelectionRange` を使う。同じ位置の重複は 1 つにする。`file://` 以外の URI は候補から外す。
   - 時間切れは `LSP_TIMEOUT`、LSP のエラーと、待っている間に LSP が止まったときは `INTERNAL`（メッセージに LSP の文言を入れる）。
3. 0 件なら `NO_DEFINITION`。2 件以上なら `AMBIGUOUS` で、`data.candidates = { { file, line, text } }` に全部入れて返す（`text` はその行の中身）。どちらも移動しない。
4. 呼び出しの位置とフォーカスを `state.stack` に積み、`open` と同じ処理で定義のファイルを表示する。定義がいま表示している関数自身でも同じように積む。
5. 定義の範囲を `nav.function_range(buf, line, col)` で決め、`focus` する。カーソルは定義の名前に置く。
6. 戻り値：`{ file, line, col, symbol, depth, start, end, total, lines, next? }`。`start`〜`lines` と `next` は、定義の範囲についての `read_range` の結果と同じ形で、500 行まで。

- 失敗したら、画面・フォーカス・スタックのどれも変えない。
- 開いたバッファは、`open` と同じく一覧（`:ls`）に残し、`step_out` しても閉じない（ユーザーが後で見返せるように）。
- ユーザーのジャンプリストには、`open` と同じく移動する前の位置を 1 つ残す。
- LSP の待ち時間は `setup({ lsp_timeout_ms = 5000 })`。MCP の上限（10 秒）より長く待つと、AI がエラーを受け取った後に画面が動いてしまうので、8 秒より長い値は 8 秒として扱う。MCP が残り時間を渡してきたら、それより短くする。画面を変える直前にも確かめ、過ぎていたら `LSP_TIMEOUT` にして何も変えない。`setup()` なしでも 5 秒。

### `step_out()`

1. `state.stack` のいちばん上を取り出し、そのバッファを `state.win` に表示して、カーソル・スクロール位置・フォーカスを戻す。ディスク上のファイルが変わっていたときの扱いは `open` と同じ。
2. スタックが空なら `STACK_EMPTY`。戻り先のバッファがアンロードされていたら、同じファイルを開き直す。ファイルもなくなっていたら、その段を捨てて `FILE_NOT_FOUND` を返す（次の `step_out` で、その下の段に戻れる）。
3. 積んだ後に編集されて行がずれても戻れるように、位置とフォーカスは extmark（名前空間 `explore_with_ai_stack`）で追う。
4. 戻り値：`{ file, line, col, symbol?, depth, focus? }`（`depth` は残りの深さ、`focus` は `get_location` と同じ形）

### `references({ symbol, line?, occurrence? })`

- 位置の決め方とクライアントの選び方は `step_in` と同じ（対応するメソッドは `textDocument/references`、`includeDeclaration = false`）。移動はしない。
- 戻り値：`{ references = { { file, line, text } }, total }`。ファイル、行の順に並べて 100 件まで。`total` は全部の件数。0 件はエラーではない。

### `nav` の部品

- `definition(buf, line, col, timeout_ms)` / `references(...)`：`line` は 1 始まり、`col` は 0 始まりのバイト位置。戻り値は `{ path, line, col }[]`。失敗は `errors.raise` で投げる。
- `function_range(buf, line, col)`：位置を囲む、いちばん内側の **名前のある** 関数の `start, end`（1 始まり）。関数の外でも、型・変数・定数の宣言の中なら、その宣言の範囲（Go の `type_declaration` など、ファイルの直下にあるノード）。C / C++・Python・Rust・JavaScript / TypeScript のノード名も入れてあるが、確かめたのは Go・Lua・C だけ。パーサーがなければ前後 15 行（バッファの中に収める）。

### `focus(ranges)`

`ranges` は `{ start, end?, symbol?, occurrence? }` のリスト（1 始まり、`end` を省略すると `start` と同じ行）。最初の範囲を「主役」として扱う。

**api と core の分担**：引数のチェック（行番号がバッファの中か、`start <= end` か）と、エラーコード（`INVALID_ARGS` / `SYMBOL_NOT_FOUND`）を作るのは `api`。`core/focus.lua` は正しい値が来る前提で描く。編集に合わせて範囲を更新するので、`state.current` は `core/focus.lua` が書く。

1. **単語を探す**（何か描く前に全部探す）。範囲ごとに、範囲の中の行から `symbol` を探す。
   - 文字列としてそのまま探す（正規表現にしない）。大文字と小文字は区別する。
   - 単語の境界は、`symbol` の端が識別子の文字のときだけ確かめる（`err` は `error` に当たらない。`->` はそのまま探せる）。識別子の文字は `[%w_]` と 0x80 以上のバイト（多バイト文字）。`iskeyword` はバッファごとに違うので使わない。
   - `occurrence` を省略すると、範囲の中で見つかったものを全部強調する。`occurrence = n` なら上から n 番目だけ。
   - 行をまたぐ `symbol` には対応しない。
   - **1 つでも見つからなければ（`occurrence` が見つかった数より大きい場合も）、何も描かずに失敗を返す**。`api` は `SYMBOL_NOT_FOUND` にし、見つかった数を `data` に入れる。
2. **前のハイライトを消す**：読み込み済みのバッファすべてで、`explore_with_ai_focus` の名前空間をクリアする。どこに描いたかを覚えておかなくてよく、state が壊れていても古いハイライトが残らない。
3. **ハイライトグループを定義する**（`define_highlights()`、`default = true`）。`setup()` を通らずに呼ばれても色が付くようにするため、毎回呼ぶ。
4. **行を描く**：重なっている範囲と隣り合う範囲は 1 つにまとめ、範囲ごとに extmark を 1 個置き、`hl_group = "ExploreWithAiFocusLine"` と `hl_eol = true` を付ける。
   - `line_hl_group` は使わない。priority に関係なく、`hl_group` で付けた単語の強調より上に来て、単語の色を消してしまう。
   - extmark の終わりは、範囲の最後の行の**次の行の先頭**（0 始まりで `end_row = end`, `end_col = 0`）にする。`hl_eol` は、extmark の中に行末を含む行だけを行末より右まで塗るため。範囲がバッファの最後の行で終わっても、この位置はバッファの終わりとして受け付けられる。
5. **単語を描く**：見つかった位置に `hl_group = "ExploreWithAiFocusWord"` を付ける。
6. **表示位置とカーソル**：最初の範囲だけを見て決める。
   - 最初の範囲の行が閉じた fold に隠れていれば、その行が見えるまで `:{行}foldopen` で 1 段ずつ開く。`zv` と違ってカーソルを動かさずに済む。
   - 最初の範囲が、すぐ上と下の仮想行も含めて**全部**画面に見えていれば、スクロールもカーソルも動かさない。見るのは縦方向だけで、`nowrap` で単語が画面の右に外れていても動かさない。
   - 見えていなければ、カーソルを移してからスクロールする。nvim はカーソルを画面の外に置けない（`winrestview({ topline })` だけを変えても、redraw のときにカーソルが見える位置へ戻される）ため。
     - カーソルの行き先：次の順に置いてみて、範囲が全部（画面に収まらない範囲なら `start` が）見えたままになる最初の位置にする。nvim は `scrolloff` のぶんまで見えるようにスクロールし直すので、結果を計算で予測せず、置いた後の表示で確かめる。
       1. 最初の範囲で強調した単語の、最初の位置
       2. 範囲の先頭の行の、最初の空白でない文字
       3. 範囲の真ん中の行（範囲が画面に収まるときだけ。行番号ではなく、折り返しと仮想行を含めた画面上の高さの真ん中。`scrolloff` が大きくても範囲が切れにくい）。だめなら、そこから前後へ 1 行ずつ広げて範囲の中の行を順に試す
       - どれもだめで、範囲が画面に収まるなら、`topline` を中央寄せの位置から上下に 1 行ずつずらして、同じ順にもう一度試す。中央から少しずれても、範囲が全部見えるほうを優先する。閉じた fold は画面上の 1 行なので、中の行数によらず 1 つの候補として数える。
       - それでもだめなら、範囲の先頭の行の行頭にする。仮想行や折り返しが偏っていると、`scrolloff` によっては範囲を全部見せられる位置が 1 つもないことがある。
     - スクロール：範囲が画面に収まるなら範囲の中央を画面の中央に、収まらなければ `start` が画面の上になるように `topline` を設定する。
     - `scrolloff` があると、`start` を画面の一番上にしても nvim がその分だけ上へ戻す。範囲の上に数行の文脈が見える動きとして受け入れる（ウィンドウのオプションは変えない）。
   - **高さは仮想行（解説）と折り返しも含めて計算する**。`nvim_win_text_height(win, {start_row, end_row})` を使えば、仮想行を含んだ画面上の行数が取れる。
7. `priority`：`ExploreWithAiFocusLine` は treesitter のハイライト（100）より高い 200、`ExploreWithAiFocusWord` はそれより高い 210。
8. `vim.cmd.redraw()` する。
9. `core/focus.apply(win, ranges)` の戻り値
   - 成功：描いた範囲と、強調した単語の位置。`{ ranges = { { start, end, words = { { line, col, end_col } } } } }`。範囲は渡された順のまま（まとめる前のもの）で、`start` / `end` は名前付きのフィールド、`words` の要素は順番で持つ（`line` は 1 始まり、`col` は 0 始まりのバイト位置、`end_col` はその次の位置）。`symbol` のない範囲の `words` は空。`state.current` と、あとで印（#76）にするときに使う。
   - 失敗：`nil, { index, symbol, found }`。`index` は単語が見つからなかった最初の範囲が何番目か（1 始まり）、`found` はその範囲で見つかった数。前のハイライト・表示位置・カーソル・fold はそのまま残る。

`api.focus` の戻り値は、上の成功の表に `file` を足したもの。`SYMBOL_NOT_FOUND` の `data` は、上の失敗の表。

**同じバッファを開いている別のウィンドウ**：extmark はバッファに付くので、そちらにもハイライトが出る。ウィンドウを限定する `nvim__ns_set` は実験的な API なので、いまは使わない。

### `clear_focus()`

フォーカスのハイライトを消し、`state.current` を空にする。スクロールとカーソルは動かさない。戻り値は空の表。

### 【保留】範囲の外を暗くする（dim）

範囲の外の構文の色を全部上書きしてしまい、範囲が複数あると画面がまだらになるため、いったん作らない。行の背景色と単語の強調だけで場所を示す。作るときの案は #79 にまとめた。

### 【保留】折りたたみ（fold）

必要かどうか分からないため、いったん保留にする。試作して分かったことを残しておく。

- **範囲外を畳む**：`foldmethod = "manual"` に変え、`zE` で既存の fold を消してから `1,(start-1)fold` と `(end+1),$fold` を作る。フォーカス範囲だけが画面に残る。
  - ユーザーの fold 設定（`foldmethod` / `foldenable` / `foldlevel` / `foldtext` と、manual で作った fold）を一度壊すので、`mkview` で保存して `source` で戻す必要がある。
  - fold はウィンドウローカルで、`:vsplit` すると引き継がれる。
- **フォーカス範囲そのものを畳む**：その範囲に付けた解説（仮想行）も一緒に見えなくなる。`zo` で開けば再び表示される。
  - 応用案：`step_out` するときに、読み終えた関数を解説ごと 1 行に畳み、「読了」の印にする。
- 再開するときは、**フォーカス範囲と、解説を付けた行は絶対に畳まない** ことを前提にする。

### `annotate(line, text, opts?)`
1. `layout.wrap(text, width)` で折り返す。
   - **`virt_lines` は自動で折り返されない**（200 文字の解説も画面上は 1 行のままで、はみ出た部分は表示されない）。そのため Lua 側で分割する。
   - `width = nvim_win_get_width(win) - textoff`。`textoff` は `vim.fn.getwininfo(win)[1].textoff`（行番号列と sign 列の幅）。
   - 幅の計算は `vim.fn.strdisplaywidth` を使う。日本語は 1 文字で 2 マス使う。
   - `layout.wrap(text, width)` は行のリストを返す。決まりは次のとおり。
     - 改行（`\n`。`\r\n` も同じ）でまず分け、空の行は空の行のまま残す。
     - 幅に収まらない行は、収まる範囲の最後の空白で折り返し、折り返した所の空白は捨てる。空白がなければ文字の間で切る。日本語の文字の前後は、空白がなくても折り返してよい。
     - 結合文字や絵文字の組は途中で切らない。1 文字だけで幅を超えるときは、その 1 文字を 1 行にする。
     - 行の先頭の空白（箇条書きの字下げなど）は残す。字下げの後に 1 文字も入らない幅なら、字下げを捨てる。タブは空白 4 つに置き換える（仮想行ではタブの幅が決まらないため）。
2. 対象行のインデント（表示幅）に揃えて、枠で囲む（下の「解説の枠」）。
3. 位置だけを追う extmark（名前空間 `explore_with_ai_annot`）を対象行に置き、`state.annotations[id]` に保存する。`id` は 1 からの連番で、消しても使い回さない。
4. **描く**：表示用の名前空間（`explore_with_ai_annot_view`）に、**行と `position` の組ごとに 1 つ** の extmark を置き、その行の解説を id の順（付けた順）に全部入れる。
   - 解説ごとに `virt_lines` の extmark を置くと、同じ行での並びが決まらない（nvim v0.12.7 で確認。`priority` を付けても決まらない）。
   - 描き直すときは、そのバッファの表示用の名前空間を消し、`state` と位置の extmark から作り直す。元のテキストを持っているので、幅が変わっても折り返しをやり直せる。
5. 戻り値：`{ id, file, line, position }`

- **引数**：`annotate({ line, text, position?, focus? })`。`line` は `state.win` のバッファの行。`text` は空白だけにできない。`position` は `above`（既定）か `below` か `eol`。`eol` のときは `text` に改行（`\n`・`\r`）を入れられない（`INVALID_ARGS`、`data.arg = "text"`。`update_annotation` でも同じ）。`focus` は `api.focus` の引数と同じ形。
- **`focus` を一緒に渡したとき**：先に `focus` の引数と `symbol` を確かめ、間違っていれば何も変えずにエラーを返す。その後、解説を描いてから `focus` を当てる（解説の高さも含めて画面に収めるため）。
- **`focus` がないとき**：スクロールもカーソルも動かさない。ただし対象の行が閉じた fold の中なら、その部分だけ開く。
- **幅**：`state.win` がそのバッファを表示していればその幅、していなければ、そのバッファを表示している最初のウィンドウの幅を使う。どこにも表示されていなければ、次に表示されたとき（`BufWinEnter`）に描く。
- **描き直し**：画面の更新のたびに（decoration provider の `on_end`）、最後に描いたときの `changedtick`・本文の幅（`textoff` を引いたもの）・罫線の選び方（`winborder` やカラースキームで変わる）を比べ、違えば `vim.schedule` で描き直す。登録は `setup()`。
  - ウィンドウの幅だけでなく、LSP などの sign 列や行番号の列が後から現れたとき、行の削除で 2 つの解説が同じ行に集まったときも、これで直る（どれも `WinResized` では分からない）。
  - `BufWinEnter` でも描き直す（そのあとに nvim が `topfill` を 0 に戻すので、やはり `vim.schedule` で遅らせる）。

### 解説の枠

- **幅**：本文の幅は、ウィンドウの本文の幅からインデントと枠（左右の罫線と余白で 4 マス）を引いたもので、最大 80 マス。20 マスより狭くなるなら、インデントを減らす。枠は、折り返した本文のいちばん長い行（見出しのほうが長ければ見出し）に合わせて縮める。各行は空白で埋め、右の罫線を揃える。
- **見出し**：上の罫線の中に ` AI <id> ` を出す（`╭─ AI 1 ───╮`）。
- **罫線**：描くたびに `winborder` を見て決める。

  | `winborder` | 描き方 |
  |---|---|
  | `rounded` / `single` / `double` / `bold` | その罫線 |
  | 8 文字のリスト | その文字（左上から時計回り） |
  | `solid` | 罫線の代わりに空白 |
  | 空 / `none` / `shadow` | 上下左右の罫線なし。見出しの行と本文の行だけを、左右に余白を 1 マスずつ付けて背景色で見せる |

- **背景で見分けられないとき**：罫線が見えない描き方（`solid` と「罫線なし」）で、`ExploreWithAiAnnotation` に `bg` がないか、`Normal` の `bg` と同じなら、`rounded` にする。
- **枠を描けないとき**：インデントを 0 にしても本文が 20 マスに満たない狭いウィンドウと、罫線の文字が 1 マスでない設定（`ambiwidth=double` など）では、枠と見出しを付けず、各行の先頭に目印 `▍ ` を付ける。折り返しの幅は、インデントと目印を引いたもの。引いた残りが 20 マスより狭くなるなら、インデントを減らす。
- **枠と見出しの背景**：`ExploreWithAiAnnotationBorder` / `ExploreWithAiAnnotationTitle` に `bg` がなければ、本物のフロートと同じように `ExploreWithAiAnnotation` の背景を使う（仮想行のハイライトを、本文のグループに重ねて指定する）。
- 同じ行に複数の解説があれば、枠を id の順に縦に並べる。

### 行末のメモ

`position = "eol"` の解説は、`virt_text`（`virt_text_pos = "eol"`）で、コードと同じ行の右に出す。

```
local x = 1 ▍ここで初期化 2
```

- **形**：`▍<text> <id> `（最後に空白 1 つ）。短いメモでは見出しが本文より目立つので、`AI` は付けず、id は本文の後ろに薄く出す。枠は付けない。タブは空白 1 つに置き換える。
- **色**：`▍` は `ExploreWithAiAnnotationSign`、本文と空白は `ExploreWithAiAnnotation`、id は `ExploreWithAiAnnotationId`。`▍` と id は `ExploreWithAiAnnotation` に重ねて指定し、背景を揃える。
- **同じ行に複数あるとき**：1 つの extmark に、id の順に横に並べる。枠の解説とは extmark を分ける。
- **使える幅**：その行のいちばん下の画面行で、行末より右に残っているマス。行末の位置は `virtcol("$")` で調べる（`showbreak` や inlay hint の幅も入る）。`wrap` なら本文の幅で割った余りを使い、`nowrap` なら左端までスクロールしている前提で計算する。
- **収まらないとき**：その行のメモを全部並べて収まらなければ、本文だけを縮めて `…` で切る（全角の文字を途中で切らない）。`▍` と id は、どのメモでも必ず残す。本文に使える幅から、全部の本文が収まるいちばん大きい上限（1 つの本文あたりのマス数）を決め、それより長い本文だけをその幅に切る。
- **行末に場所がないとき**：収まらず、残りが 20 マスより狭いか、本文の上限が 4 マスより小さくなるときは、その行のメモを全部、`above` の解説と同じ描き方で行の上に出す（何も見えなくなるのを防ぐ）。`above` の解説と一緒に id の順に並べる。`state` と戻り値の `position` は `eol` のまま。描き直すたびに決め直すので、広くなれば行末に戻る。
- 描き直しの条件に `wrap`・`linebreak`・`showbreak`・`breakindent`・`list` は足さない。次に描き直すときに直ればよい。
- 診断など、ほかのプラグインの行末の表示の幅は数えない。

### 解説の管理

| API | 動き |
|---|---|
| `update_annotation({ id, text })` | テキストだけを差し替える。並び順と位置は変わらない。戻り値は `annotate` と同じ |
| `remove_annotation({ id })` | 1 つ消す |
| `list_annotations()` | `{ annotations = { { id, file, line, text, position } }, hidden }`。id の順。`line` は位置の extmark から取り直した、いまの行 |
| `clear_annotations({ scope? })` | `buffer`（`state.win` のバッファ）か `all`（既定） |
| `clear({ scope? })` | `focus` / `annotations` / `all`（既定）。MCP の `nvim_clear` と `<leader>ac` が使う |

- 消す API の戻り値は `{ removed }`（消した解説の数）。
- ない `id` は `INVALID_ARGS`（`data.arg = "id"`）。
- 解説はバッファと一緒に消える。バッファがアンロードされたら、その解説は `state` からも取り除く。`:e` や `autoread` での読み直しでは残る（nvim が extmark を同じ行番号に残すため。ディスク上で行がずれていれば、解説の場所もずれる）。

### 解説を隠す（`<leader>ah`）

- `state.hidden` を切り替え、すべてのバッファの表示用の名前空間を消すか、描き直す。位置の extmark は残すので、隠している間に行が動いてもずれない。
- **隠している間に AI が `annotate` しても、隠したままにする**（ユーザーが隠したものを AI が戻さない）。`annotate`・`update_annotation`・`list_annotations` の戻り値に `hidden = true` を入れ、AI に分かるようにする。

### キーマップ

```lua
require("explore_with_ai").setup({
  keymaps = {
    toggle_annotations = "<leader>ah", -- 解説の表示・非表示
    clear = "<leader>ac",              -- 解説とフォーカスをすべて消す
    expand = "<leader>ae",             -- カーソルの下の呼び出しを横に展開する
  },
})
```

- 上の値が既定。値を `false` にするとそのキーだけを、`keymaps = false` で全部を登録しない。
- ノーマルモードだけに `desc` 付きで登録する。同じキーにユーザーの割り当てがすでにあれば、上書きせずに登録しない（既定のキーのときだけ。`setup()` で指定されたキーは登録する）。

### 解説まわりの注意点

| 問題 | 対応 |
|---|---|
| **1 行目の上に置いた解説が見えない**（`virt_lines_above` を 1 行目に付けても、`topline = 1` のままだと表示されない） | 描いたあと、そのバッファを表示していて `topline` が 1 のウィンドウで、`vim.fn.winrestview({ topfill = 1 行目の上の仮想行の数 })` を実行する。`gg` などで先頭に戻ったときも nvim は 0 のままにするので、`WinScrolled` で同じことをする（`<C-e>` で送って隠すことはできる） |
| **閉じた fold の中の解説は表示されない**（fold が丸ごと 1 行になる） | ユーザーが自分で畳んだ場合も同じことが起きる。`annotate` / `focus` のときに、対象の行が閉じた fold の中にあれば（`foldclosed(line) ~= -1`）、`:{行}foldopen` でその部分だけ開く |
| 解説の行には行番号が付かず、`j` / `k` でも止まらない | 仕様どおり（読むための表示なので） |
| 解説の付いた行をユーザーが編集・削除した場合 | extmark は行に追従する。行が消えると extmark は消えずに隣の行へ寄るので、`state` 側の行番号は `nvim_buf_get_extmark_by_id` で取り直す |

### 展開ビュー

ビューは「行のリスト」で表す。各行が元のどこから来たかを持つ。

```lua
view = {
  buf = vbuf,                 -- buftype=nofile, bufhidden=wipe, modifiable=false, filetype=元と同じ
  win = win,
  origin = { buf, path, view, cursor },  -- 閉じたときに戻る場所
  rows = {
    { buf = src, lnum = 307, path = {}, text = "..." },      -- 元のコード（深さ 0）
    { buf = src, lnum = 296, path = { 1 }, pad = 2, ... },   -- 展開 1 の中身（深さ 1）
    { buf = src, lnum = 1201, path = { 1, 2 }, pad = 4, ... },  -- 展開 1 の中の展開 2（深さ 2）
  },
  expansions = { [1] = { id, symbol, file, line, col, buf, call = { path, buf, lnum, col } } },
  next_id = 2,
}
```

- `path`：その行が属している展開の id を、外側から順に並べたもの。深さは `#path`。
- `pad`：呼び出し行のインデントの表示幅。展開した中身を呼び出し行より右に出すために使う。
- `folded`：折りたたみ行（「`… N lines`」）だけが持つ `{ buf, start, end, lines }`。`lnum` は隠した最初の行。シンボルの検索・呼び出しの収集・`result` の対象にしない。開くと `lines` の行に置き換わる。
- 展開の id は 1 から始まり、閉じても使い回さない。元のコードは id 0 とする。
- `core/view.lua` は行のリストの計算と描画だけを受け持つ。`state.view` を読み書きするのは `api`。
- ビューは 1 つだけ。

#### `expand({ symbol, line?, occurrence?, id?, layout?, recursive?, scope?, max_depth?, lines? })`

1. **ビューがないとき**：もとになる行（`line`、なければ `state.win` のバッファにある最初のフォーカス範囲の先頭、それもなければカーソルの行）を `nav.function_range` に渡し、その範囲をビューの元のコードにする。`symbol` は、`line` があればその行、なければフォーカス範囲、フォーカスもなければこの範囲の全体から探す。`id` に 0 以外を渡したら `NO_VIEW`。
2. **ビューがあるとき**：`line` は **元のファイルの行番号**。`id` があれば、その展開の中身の行（さらに内側の展開は含めない）だけを見る。
   - `line` があれば、その行番号を持ち、`symbol` を含む行のうち、いちばん深いもの。同じ深さなら上のもの。`occurrence` はその行の中で数える。
   - `line` がなければ、見る行の全体を上から数える。
3. 定義を元のバッファの位置で問い合わせる（`nav.definition`）。0 件・2 件以上・時間切れ・LSP なしの扱いは `step_in` と同じ。
4. 定義のファイルを画面に出さずに読み込む（`bufadd` → `bufload`）。スワップファイルとディスク上の変更の扱いは `open` と同じで、確認の画面を出さない。
   - このとき、ユーザーの autocmd が設定したウィンドウのオプションと、前回のカーソル位置は残らない。画面に出さないで読むので、受け入れる。
5. `nav.function_body(buf, line, col)` で中身の行を決める。関数のノードの `body` の、`{` と `}` の内側の行。1 行で書かれた関数は、その関数の行をそのまま使う。関数でない・本体がない（インターフェースのメソッドなど）・パーサーがないときは `NOT_EXPANDABLE`。
6. 中身を呼び出し行の直後に入れる。同じ行に展開がすでにあれば、その後ろ。同じ呼び出しがすでに展開されていれば、何も足さずにその展開を返す。自分自身を呼ぶ関数も、1 段ずつ展開できる。
7. カーソルを中身の先頭に置く。呼び出し行と中身の両方が見えるようにスクロールし、収まらなければ呼び出し行を画面の上に置く。
8. 戻り値：`{ id, depth, symbol, file, line, start, end, total, lines, next? }`。`line` は定義の名前の行。`start`〜`lines` と `next` は `read_range` と同じ形で、500 行まで（ビューには全部入れる）。

- 失敗したら、画面もビューも変えない。
- `symbol` が見つからなければ `SYMBOL_NOT_FOUND`。
- `layout`：`"replace"`（既定。今のウィンドウを差し替える）または `"split"`（元のウィンドウの横に `:vsplit` で別ウィンドウを開いて表示する）。すでにビューが開いているときに違う `layout` を渡しても `INVALID_ARGS` にせず、現在のビューをそのまま使うか、`split` のとき `q` / `close_view` でビューのウィンドウだけを閉じて元のウィンドウに戻る。
- `recursive`：`true` のとき、展開した本体の中の呼び出しも再帰的に展開する（既定 `false`）。
  - `scope`：`"project"`（既定）または `"all"`。`"project"` では、定義のファイルがプロジェクトのルート（LSP の `root_dir`、なければ nvim の cwd）の下にあり、除外ディレクトリ（既定 `{ "vendor", "node_modules", ".git" }`、`setup({ view = { exclude_dirs = ... } })` で上書き可能）を含まないものだけを展開する。判定前にシンボリックリンクを解決する。
  - `max_depth`：再帰展開の最大深さ（既定 `3`、1 以上の整数）。
  - 再帰呼び出し（同じ定義の `path:line` がすでに祖先の展開にある場合）は展開しない。
  - `recursive = true` のときは、個々の呼び出しが展開できない（`NO_DEFINITION` / `AMBIGUOUS` / `NOT_EXPANDABLE` / `NO_LSP` / `VIEW_STALE` など）ならその呼び出しを飛ばして続行する。
  - `zE`（ビューのバッファの中だけ）：カーソル位置の呼び出しを `recursive = true` で展開する。
- `lines`：`{ start, end }`（元のファイルの行番号、1 始まり）。展開する本体をその範囲に絞る。指定しなければ本体全体を使い、行数が `view.fold_lines`（既定 `30`、`0` で無効）を超えると先頭 `fold_lines` 行だけを表示して残りを「`… N lines`」の折りたたみ行 1 行にまとめる。折りたたみ行の上で `ze` / `<CR>` を押すと残りを表示する。
  - `start` / `end` が 1 以上の整数でない・`end` が `start` より前なら `INVALID_ARGS`（`data.arg` は `lines.start` / `lines.end`）。範囲が本体と重ならなければ `INVALID_ARGS`（`data.arg = "lines"`）。本体からはみ出す部分は本体の範囲に縮める。`lines` を渡したときは折りたたまない。
  - 同じ呼び出しがすでに展開されていれば、`lines` は使わずにその展開を返す（6. と同じ）。
  - 再帰展開で足される展開は `lines` を使わず、`fold_lines` で折りたたむ。折りたたまれた行の中の呼び出しは再帰展開しない。
  - 戻り値の `lines` は表示している行だけ。折りたたんだときは `next` が折りたたまれた先頭の行になる。
- 見出しの引数対応：treesitter で呼び出し側の引数と定義側のパラメータを対応付けできるときは `┌─ [id] Func(param = arg, ...)  file:line` の形にする（可変長引数は `param...` などで崩さず表示）。対応付けできなければ従来の `┌─ [id] Func  file:line` にする。
  - 引数が 1 つもなければ `Func()`。引数の文字がパラメータ名と同じなら `param` だけにする。可変長引数は残りの引数をまとめて `param... = x, y` とし、`a...` をそのまま渡しているときは `a...`、1 つも渡していなければ省く。
  - 引数の文字は空白の並びを 1 つの空白にし、表示幅が 30 を超えたら `…` で切る。
  - 対応付けできないとみなすもの：パーサーがない・位置が呼び出しの関数名でない・引数とパラメータの数が合わない・名前のないパラメータがある・キーワード引数がある・Lua の `:` と `.` が呼び出し側と定義側で食い違う。間違った対応を出すくらいなら出さない。
  - 見出しは画面だけのもので、`expand` / `view_rows` の戻り値と MCP の出力は変えない。

#### ユーザーが開く（`:EwaiExpand`）

`:EwaiExpand` と `keymaps.expand` は、カーソルの下の単語の呼び出しを `layout = "split"` で展開する。`:EwaiExpand!` は `recursive = true` にする。どちらも `setup()` で登録する。ユーザー専用で、`rpc.dispatch` からは呼べない。

- **対象は今いるウィンドウ**。`state.win` は見ない。ユーザーはカーソルの下を指しているので、AI が使っている別のウィンドウを展開すると食い違うため。
- 何番目の呼び出しか（`occurrence`）は、ビューの `ze` と同じようにカーソルの列から決める。フォーカス範囲は使わない。
- ビューのバッファの中で実行したら、`ze`（`!` なら `zE`）と同じ。フローティングウィンドウの中ではエラーにする。
- ほかの場所で、すでにビューが開いているとき：
  - カーソルのある関数の範囲と中身が、今のビューの元のコード（id 0 の行すべて）と同じなら、今のビューに足す。行番号だけで比べない。ビューを開いた後に編集されていると、同じ行番号に別の関数が来ることがあるため。
  - 違えば、新しいビューに置き換える。同じ関数でも、編集されていれば開き直しになる。
  - 置き換えるときは、新しいビューを開けてから今のビューを閉じる。定義や本体の取得、ウィンドウの作成に失敗したら、今のビューも `state` も画面も変えない。
- ビューを開いている間は、そのウィンドウが `state.win` になる。閉じたら（`q`・`gd`・`close_view`・ビューから離れたとき・置き換え）、`state.win` は **開く前の値に戻す**。AI が別のウィンドウで `step_in` している途中でも、続きの `step_out` がユーザーのウィンドウを切り替えないようにするため。開く前の値がないか、そのウィンドウが閉じられていれば、展開したときに読んでいたウィンドウにする。カーソルが戻る先は、これとは別に、いつも読んでいたウィンドウ。
- エラーは `vim.notify` で知らせる。

#### `collapse({ id })`

`path` にその id を含む行をすべて取り除き、カーソルを呼び出し行に置く。中の展開も一緒に消える。戻り値：`{ closed = { id, ... }, expansions }`（`expansions` は残りの数）。知らない id は `INVALID_ARGS`。元のコードだけになっても、ビューは開いたまま。

#### `view_rows({ start? })`

戻り値：`{ file, expansions = { { id, parent, depth, symbol, file, line } }, rows = { { id, line, text } }, start, total, next? }`

- `rows` はビューの行の順。`id` は行が属するいちばん内側の展開（元のコードは 0）、`line` は元のファイルの行番号。
- `start` はビューの何行目からか（1 始まり）。一度に 500 行までで、続きがあれば `next` に入れる。

#### `close_view()`

ビューを閉じ、元のバッファ・カーソル・スクロール位置に戻す。元のバッファがアンロードされていたら、`step_out` と同じように開き直す。戻り値は `get_location` と同じ。

#### ビューを開いている間

- ビューがないときの `collapse` / `view_rows` / `close_view` は `NO_VIEW`。ユーザーが `:bnext` などでビューから離れると、バッファは消え、ビューもなくなったものとする（`BufWipeout`）。
- `open` / `step_in` / `step_out` / `focus` / `annotate` / `references` と、`file` を省略した `read_range` は `VIEW_OPEN`。何も変えない。行番号が元のファイルのものかビューのものか決まらず、黙って閉じるとユーザーが読んでいる途中の画面が消えるため。ビューの中の解説とハイライトは Phase 5 で考える。
- ユーザーはビューを `:split` で増やしたり、ビューのあったウィンドウで別のファイルを開いたりできる。ビューのウィンドウを使う・閉じる前に、いまもビューのバッファを表示しているかを確かめ、していなければ、表示している別のウィンドウを使う。**ビューを表示していないウィンドウは閉じず、設定も変えない。**
  - ビューのキーと `:EwaiExpand` は、押したウィンドウのカーソルを使い、そのウィンドウを動かす。ビューが 2 つのウィンドウに出ていても、もう片方は見ない。
  - `split` のビューを `<C-w>T` などで別のタブへ移していても、閉じるときはそのウィンドウ（タブに 1 つだけならタブごと）を閉じ、読んでいたウィンドウに戻る。
- ビューのバッファが `BufWipeout` を起こさずに消えることがある（autocmd の中や `:noautocmd` で閉じたとき）。使う前に確かめ、消えていればビューはなくなったものとして `state` を片付ける。
- `get_location` は、カーソルの行の **元のファイルの位置** を返し、`view = { id, depth, expansions }` を足す。
- 元のコードがビューを開いた後に編集され、行の中身が変わっていたら、その行の展開は `VIEW_STALE`。追従はしない（#52）。
- ビューの操作は、`step_in` のスタックとフォーカスを変えない。元のバッファのフォーカスと解説はそのまま残る。

#### バッファの名前

ビューのバッファに `ewai://<関数名>` の名前を付ける（例：`ewai://Fprintln`）。AI が開いたビューにも付ける。

- 関数名は、展開した呼び出し先ではなく、**元のコードの関数** の名前。1 つのビューに複数の展開が入るため。
- 関数名が取れないとき（パーサーがない・関数の外・無名関数・空の名前・改行を含む名前）は `ewai://<ファイル名>:<元のコードの先頭の行>`。
- 同じ名前のバッファがすでにあれば、末尾に `#2`、`#3` … を付ける。nvim は同じ名前のバッファを 2 つ作れない（`E95`）。
- 名前を付けるときに、ユーザーの autocmd（`BufFilePre` / `BufFilePost`）を起こさない。
- 名前があると `:e` が効くようになり、そのままでは中身が空になる。ビューのバッファに `BufReadCmd` を付けて、`rows` から描き直す。構文の色とキーマップも残し、バッファ一覧にも出さない。ウィンドウの設定は、ビューを表示しているすべてのウィンドウに付け直す。

#### キーの一覧（`g?`）

ビューのキーと説明を並べる。

- ビューのキーは、どれも英語の `desc` を付けて登録する。which-key.nvim など、`desc` を読むプラグインにもそのまま出る。
- **which-key.nvim（v3）があるとき**：`require("which-key").show({ global = false })` で、バッファ専用のキーの一覧を出す。見た目がユーザーの普段の一覧と揃う。ほかのプラグインがビューに付けたキーも混ざるが、受け入れる。
- **ないとき、または呼び出しが失敗したとき**：自前のフローティングウィンドウに並べる。which-key は必須にしない。
- 自前の一覧は、キーマップの登録に使う表（キー・動作・`desc`）から作り、実際のキーとずれないようにする。
- 自前の一覧は `q` / `<Esc>` / `g?` で閉じる。ほかのウィンドウへ移ったときも閉じる。一覧のウィンドウでは、別のバッファに切り替えられないようにする（`winfixbuf`）。閉じると、ビューの元のカーソル位置に戻る。
- 一覧を開いても、ビューと `state` は変わらない。

#### 描き直し

`modifiable` を一時的にオンにして `nvim_buf_set_lines` → オフに戻す（変えるのはビューのバッファだけ）。名前空間 `explore_with_ai_view` をクリアしてから、各行に次の extmark を付け直す。

- `line_hl_group`：深さごとの背景色（`ExploreWithAiExp1` 〜 `ExploreWithAiExp5`、6 段目からは 5 と同じ）
- `virt_text_pos = "inline"`：`pad` ぶんの空白と、深さぶんの `│`。列はずれない。
- 展開の先頭行の上に見出しの仮想行：`┌─ [id] 関数名(引数の対応)  ファイル:行`（対応付けできなければ `┌─ [id] 関数名  ファイル:行`）。id があるので、同じ関数を 2 か所で展開しても区別できる。

**`statuscolumn`**：`rows[v:lnum].lnum`（元のファイルの行番号）を表示する。見出しと折り返しの行（`v:virtnum ~= 0`）では空白にする。`vim.wo[win][0]` で設定し、ビューのバッファだけに効かせるので、閉じれば元の値に戻る。

**ビューのキーマップ**（ビューのバッファの中だけ）

| キー | 動作 |
|---|---|
| `ze` / `<CR>` | カーソルの下の単語の呼び出しを展開する |
| `zc` | カーソルを含む、いちばん内側の展開を閉じる |
| `gd` | ビューを閉じ、カーソルの下の単語の定義を `open` と同じ処理で開く。定義が 1 つに決まらなければ、ビューは閉じない |
| `gs` | その行の元のファイル・行・深さを表示する |
| `q` | ビューを閉じて元に戻る |
| `g?` | キーの一覧を表示する |

エラーは `vim.notify` で知らせる。

## ハイライトグループ（`default = true` で定義し、ユーザーが上書きできるようにする）

| グループ | 用途 | 初期値の案 |
|---|---|---|
| `ExploreWithAiFocusLine` | フォーカス範囲の行の背景 | `Normal` の `bg` を少しだけ明るく（ライトテーマなら暗く）した色を計算する。`CursorLine` と同じ色にならないようにずらす。cterm の色は `CursorLine` のものを写す。`Normal` に `bg` がない（透過の端末など）ときは `CursorLine` にリンク |
| `ExploreWithAiFocusWord` | 注目している単語 | オレンジ地に黒の太字（cterm の色も付ける） |
| `ExploreWithAiAnnotation` | 解説の本文と、枠の中の背景 | `NormalFloat` にリンク |
| `ExploreWithAiAnnotationBorder` | 解説の枠 | `FloatBorder` にリンク |
| `ExploreWithAiAnnotationTitle` | 解説の見出し（`AI 1`） | `FloatTitle` にリンク |
| `ExploreWithAiAnnotationSign` | 枠を描けないときと、行末のメモの目印（`▍`） | `DiagnosticInfo` にリンク |
| `ExploreWithAiAnnotationId` | 行末のメモの id | `Comment` にリンク |
| `ExploreWithAiExp1` 〜 `ExploreWithAiExp5` | 展開した行の背景。深さごと | `Normal` の `bg` から、深さごとに少しずつずらした色。`Normal` に `bg` がなければ `CursorLine` にリンク |

カラースキームを切り替えても消えないように、`ColorScheme` と `OptionSet background` の autocmd で定義し直す（カラースキームを指定していないと、`background` を変えても `ColorScheme` は発火しない）。`ExploreWithAiFocusLine` の色もここで計算し直す。`setup()` を通らない使い方のために、`focus` も描く前に毎回定義する（`default = true` なので、ユーザーが付けた色は上書きしない）。

`ExploreWithAiFocusLine` の計算した色は、内部用のグループ `ExploreWithAiFocusLineAuto` に `default` なしで入れ、`ExploreWithAiFocusLine` は `default = true` でそこへリンクする。`default = true` の定義は前の定義を置き換えないので、色を直接入れると、背景が変わっても古い色が残ってしまうため。ユーザーが上書きするのは `ExploreWithAiFocusLine` のほうで、そうすればリンクごと置き換わる。

`termguicolors` の値は見ず、GUI の色と cterm の色を 1 つの定義に両方入れる。nvim は端末の応答を待って、`setup()` より後に `termguicolors` をオンにすることがある。オンになった時点で定義し直さなくても、正しい色が出るようにするため。

## 状態（`state.lua`）

```lua
state = {
  win = nil,             -- AI が操作するウィンドウ
  stack = {},            -- step_in の履歴: { buf, path, mark, topline, view, positions, focus = { { first, last, words } } }。位置は extmark の id、positions はその控え
  current = nil,         -- 現在のフォーカス: { buf, ranges = { { start, end, words } }, lines, undo_state, last_state, saved }。lines は行のハイライトの extmark の id、saved は undo の番号（changenr()）ごとの範囲の控え
  focus_attached = {},   -- buf -> 編集の通知を受け取っているか
  annotations = {},      -- id -> { buf, extmark_id, text, position }
  next_annotation = 1,   -- 次の解説の id
  hidden = false,        -- 解説を隠しているか
  view = nil,            -- 展開ビュー（なければ nil）。形は「展開ビュー」を参照
  drawn = {},            -- buf -> 最後に描いたときの条件（changedtick・本文の幅など）。描き直すかどうかの判断に使う
}
```

## 検証済みのこと（nvim v0.12.7 で確認）

- extmark（`line_hl_group` / `virt_lines`）を付けても `&modified` は立たず、undo 履歴も増えない。
- `line_hl_group` は priority に関係なく、同じ行の `hl_group` の背景色より上に表示される（priority 200 の `line_hl_group` が、priority 210 の `hl_group` を隠す）。
- `hl_group` + `hl_eol = true` の extmark は、終わりが次の行の先頭（`end_col = 0`）なら、空の行も含めて範囲の各行を行末より右まで塗る。終わりが最後の行の行末だと、その行は行末より右が塗られない。
- `virt_lines` は自動で折り返されない。200 文字の解説も、80 列のウィンドウで 1 行のまま表示される。
- `virt_lines_above` を 1 行目に付けた場合、`topfill` を設定しないと表示されない。
- 閉じた fold の中の行に付けた `virt_lines` は表示されない（高さに数えられない）。
- `nvim_win_text_height` は、`virt_lines` の高さを `fill` として含めて返す。
- manual fold は `:vsplit` で新しいウィンドウに引き継がれる。
- RPC（`nvim_exec_lua`）の中から `client:request_sync("textDocument/definition", ...)` を呼んでも動く（gopls で 0.4ms）。
- 仮想行にはカーソルが入らない。展開した行にカーソルを入れるには、本物の行（別バッファ）が必要。
- ビュー（`buftype=nofile` で `filetype=go`）の行からでも、元のバッファの位置に変換すれば `gd` で定義へ飛べる。
- 名前を付けた `buftype=nofile` のバッファで `:e` を実行すると、`modifiable = false` でも中身が空になり、`buflisted` がオンになる。バッファに `BufReadCmd` を付けると、その中で描き直せる。名前がなければ `:e` は `E32` で失敗し、何も変わらない。
- ビューの中での再帰展開（`Fprintln` → `doPrintln` → `printArg`）が動く。ビューに何をしても、元の `print.go` の `&modified` は立たない。
