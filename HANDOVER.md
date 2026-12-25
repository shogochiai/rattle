# 引き継ぎ書: Rattle コンパイラへの `--dump-paths` 追加

ブランチ `claude/dumppaths`（`shogochiai/rattle`、起点は `anthropics/rattle` の `3237c1496 Initial release`）。
このファイルと `handover/` は引き継ぎ用。本体の変更は別コミット。

## 1. 目的

Idris2 の `--dump-paths-json` 相当の機能を Rattle に入れる。つまり、各関数の「パス責務」
（パスカバレッジの分母）を、コンパイラ由来の情報として JSON で書き出す。

## 2. 状態（随時更新）

| 項目 | 状態 |
|---|---|
| リポジトリ調査 | 済（3 節） |
| 設計 | 済（4 節）。書式は `rattle/compiler/mir/paths/README.md` |
| 実装 | 済 |
| アルゴリズムの検算 | 済。Python 模型を総当たりの参照実装と乱数で突き合わせて一致（5 節）。レビュー後の改訂版で 14 万件 |
| 別エージェントによる敵対的レビュー（意味論・コンパイル可否・CLI の 3 本） | 済。指摘は反映した（11 節） |
| ステージ 0（AnTT のビルド） | 済。4 コアで 16 分 |
| 参照フロントエンド（ステージ 0）が新コードを受理するか | **済。** `mir_paths` と変更した `cli` を、スキップ無しで MIR まで通した（6 節の `delta-stage1.sh front`） |
| 変更入りの木のステージ 1（`--dump-paths` 付き `bootstrap`） | **済。** `rattle/build/stage1/bootstrap`（6 節の `delta-stage1.sh finish`、54 分） |
| 実機テスト | **済。** `tests/paths.sh` がステージ 1 のコンパイラで通る。期待値 `tests/shapes.json` は実機の出力で、15 関数すべてが手計算の予測と一致 |
| 本物のフロントエンド（Rattle 製）が新コードを受理するか | **済（型検査・借用検査まで）。** ステージ 1 のコンパイラで `mir_paths`、`cli`、`bootstrap` の `interface` / `codegen-interface` / `mir` が通った（`handover/dump-all.sh`） |
| コンパイラ自身の全クレートへの適用 | **済。** 77 クレート・44,210 関数を 11 分でダンプ、`check_dump.py` のエラー 0（12 節） |
| 本物のフロントエンド＋バックエンドで作った第 2 世代のコンパイラ | **済。** `handover/rebuild.sh` で 77 クレートをステージ 1 のコンパイラにコンパイル・リンクさせた（18 分、`rattle/build/dumppaths/bootstrap`）。`tests/paths.sh` が通り、全 77 クレートのダンプと MIR がステージ 1 のものとバイト単位で一致 |
| コンパイラ自身の証明（`//compiler:proved`） | 全体は実行不可（8 節）。**新しいコードの分は手動で確認済み**（13.3 と 15.3: `mir_paths`・`interpreter`・`cli` は最終のソースで `typing` まで通過。`cli/rattle` だけは 21.5 GB 要るので未確認） |
| 第 2 期: 改名、証明の確認、分子（`interpret --record-paths`）、ソース位置 | 13 節 |
| 第 3 期: テストでのパスカバレッジ（examples、コンパイラ自身、スレッド） | 14 節と `handover/coverage/README.md` |
| 第 4 期: 大きなクレートでの `--dump-paths` の時間 | **直した**（15 節）。位置を求めるたびにテキストや展開の一覧を端から見ていたのを、1 回だけ作る表で引くようにした。ダンプはバイト単位で同じで、`cli` の証明も通り、参照フロントエンド（ステージ 0）も受理する。3000 関数の `mir` ステップ（ダンプ付き）が 325 秒 → 12 秒。上流向けのブランチにも入れて、fork に push した（`e7073bd55`、13.1） |
| 第 5 期: ビルドの最適化の段階 | 16 節。**`handover/full.sh` が作るバイナリは最適化なし（`bootstrap.sh` のステージ 2 相当）だった。** `handover/optimize.sh` で dev と `-O3` を作れる。`-O3` では、インタプリタが 37〜49 倍、証明が 3〜4 倍、`mir` ステップが 20〜45 倍（コンパイラのクレートで 22〜30 倍、生成した 3000 関数のクレートで約 40 倍）速い。出力は同じ。12〜15 節の時間は、どれも遅いコンパイラ（12 節はステージ 1、13〜15 節は最適化なしの完全版）でのもの。`-O3` で測ると、記録を使わない `interpret` が上流より 2〜7% 遅い（16.3。まだ直していない） |
| 第 6 期: パスの番号（計装の計画） | 17 節。`mir_paths` に `Plan` を足し、ダンプに `starts` と `weights` を出す。インタプリタ以外（WASM など）で記録を取るための土台。計装そのものはまだ無い |

## 3. 調査でわかった重要事項

- **Rattle の MIR は CFG ではない。** BasicBlock / Terminator / SwitchInt は無い。
  `rattle/compiler/mir/src/body.rt` の `Statement` は構造化 IR で、制御は `Cond`、`Switch`、
  `Block`、`Loop`、`Exit(n)`、`Return`、`Abort`、`Unreachable`、`Label(k)` で表す。
  `Exit(n)` は外側の `Block` / `Loop` だけを数え（0 が最内）、`Block` なら末尾へ、`Loop` なら
  先頭へ飛ぶ。`Loop` の本体の終わりは先頭へ戻る。意味は
  `rattle/compiler/interpreter/src/denotation/frame.rt` と `rattle/logic/semantics` で確認した。
- **MIR に Span は無い。** 関数は名前と `ItemId`（パスの FNV ハッシュ。ビルド間で安定）で、
  分岐は「関数内での出現順の番号」で識別する。
- **境界チェック・オーバーフロー・キャストは実行時テストではなく証明ゴールで、MIR には何も残らない。**
  Rattle 方言（`.rt` の既定）の `a[i]` は素の射影になり、境界は「使う箇所のゴール」
  （`rattle/docs/REFERENCE.md` の表: None of these is checked at run time。
  `compiler/elaborate/src/walk/places/indexing.rt` は `checks_at_run_time()` のときだけ検査を積む）。
  `Cond(i < len, [], [Unreachable])` の形（`walk/operations.rt` の `check_index`）が書かれるのは、
  `match` / `let` の対象が配列要素で、どのパターンもそれを読まない場合だけ（`walk/places.rt` の `subject_place`）。
  Rust 方言（`dialect(Rust)`、`.rs`）の添字は「panic しうる関数（lang item `CheckedIndex`）の呼び出し」で、
  これも呼び出し側の分岐にはならない。
  （この引き継ぎ書の以前の版は「添字ごとに `Cond` と `Unreachable` が書かれる」としていた。誤りで、レビューで訂正した。）
- **`Unreachable` として MIR に残るのは主に `match`。** 網羅的な `match` の「その他」は `[Unreachable]`。
  証明済みプログラムでは `Unreachable` は決して実行されない（UB なので）。だから
  **先頭が `Unreachable` のアーム**は「証明で到達不能と決まったアーム」と読める。
- **`Unreachable` がアームの先頭に来ない形もある。** `match` のアームを順に試す lowering
  （`walk/turns.rt` の `in_turn`）は、全部の試しが外れた先（ブロックの末尾）に `Unreachable` を置く。
  決定木の `Decision::Try` の後ろの `Impossible` も同じ。これらは「終わり方が `unreachable` のパス」になる。
- **戻らない呼び出し**（panic、exit）は、型 `{never}`（`ItemId::root("{never}")`）のローカルへの
  普通の `Call`。値として使われる位置（`NeverToAny`）では直後に `Unreachable` が来る。
  これは「到達不能」ではなく「ここで発散」。`core` の `panic!` は `process::abort()` の呼び出し。
- **elaboration は `Exit` / `Return` / `Unreachable` の後ろのコードを捨てる**（`compiler/elaborate/src/draft.rt`
  の `push_named`）。だから「return の後ろの死んだ分岐」は MIR に現れない。戻らない呼び出しの後ろは残る。
- **定数条件の `Cond`** を lowering はわざと書く（コルーチンの再開専用の枝 `Cond(false, [Label(k); ..], [])` など）。
- **コルーチン**（`async`）の `poll` は `Entry::Resume(.., ラベル数)` で、入口ではなく `Label(k)` から始まる。
- **コンパイラは Rattle 製でセルフホスト。公開バイナリは無い。** 変更のテストには自前のブートストラップが要る。
- CLI は `rattle STEP --crate-name NAME --output FILE [OPTION]... INPUT...`。`mir ROOT` がクレートの MIR を書く
  （`rattle/compiler/cli/src/steps.rt` の `mir`）。ステージ 1 の `bootstrap` バイナリにも `mir` ステップがある。
- ブートストラップ用スクリプトは各クレートの `BUILD.bazel` を `sed` で読んで依存を知る
  （`rattle/bootstrap/steps.sh` の `dependencies`）。行頭が `"//...` の行はすべて依存と見なされる。
- コンパイラのソースハッシュ（`build/compiler/cli/source-hash/src/lib.rt`）は全 `.rt` から計算され、
  コンパイラが書くファイルに入る。ソースを変えるとハッシュも変わる。

## 4. 実装したもの

- **オプション**: `rattle mir ... --dump-paths FILE.json`（副出力）と `--dump-paths-limit COUNT`（既定 256）。
  `rattle/compiler/cli/src/arguments.rt`、`steps.rt`（`mir` と `write_paths`）、`cli/BUILD.bazel`。
- **新クレート** `rattle/compiler/mir/paths`（Bazel ラベル `//compiler/mir/paths:mir_paths`）。
  - `src/run.rt`: 本体を書かれた順に 1 回なめて「次の文に届くパス数」を運ぶエンジン。数えながら、
    パスが出会うもの（ブロック、`Exit`、アーム、ラベル、終わり）も並べる。
  - `src/plan.rt`: それを後ろから読んで、パスの番号（始点の番号とアームの重み）を決める。17 節。
  - `src/lib.rt`: `Dump::new / add / finish`。関数ごとの JSON を組み立てる。
  - `src/json.rt`: 文字列エスケープなど。
  - `README.md`: パスの定義と JSON の書式。
  - `proofs/Lib.antt`、`specs/Lib.antt`、`specs/Allows.antt`: 他の小クレートと同じ最小構成。
  - `tests/`: `logic_test` 用の `paths.sh`、`shapes.rt`、期待値 `shapes.json`（実機の出力。手計算と一致）。
- 登録: `rattle/compiler/BUILD.bazel` の `proved` と `lemmas_test` の `data`、`rattle/RELATED_WORK.md`。
- **パスの定義**: Ball–Larus の非巡回パス。始点は関数入口（コルーチンなら各ラベル）と、
  「次の周回に届くパスがあるループ」の先頭。終点は `return` / `abort` / `diverges`（戻らない呼び出し）/
  `unreachable` / `repeat`（ループ先頭への後退辺）/ `fault`（壊れた MIR。常に 0 のはず）。
- **到達不能の印**: 分岐ごとに `unreachable`（先頭が `Unreachable` のアーム。**どのパスも通らない**）、
  `always`（定数条件が必ず取るアーム）、`dead`（どのパスも届かない分岐）。関数ごとに `arms`（全アーム数）と
  `branches`（取りうるアーム数）。取れるアームが 1 つも無い分岐に届いたパスは、そこで `unreachable` として終わる。
- **コルーチンのラベル**がパスの始点になるのは、そのラベルを含む分岐にパスが届く場合だけ
  （届かないなら、そのラベルを保存して中断するコードも走らない）。`WithStorage` / `WithWitness` の中の
  ラベルは始点にしない（インタプリタの `skip_to` もそこは探さない）。
- **switch のキーは 10 進の文字列**（`u128` まであり、数値のままだと JSON 読み手の浮動小数で壊れる）。
- **数が `u64::MAX` で頭打ちになった関数は、上限に関係なく列挙しない。**
- **2 通りの数え上げの突き合わせ**: `run.rt` が前から数えた本数と、`plan.rt` が後ろから数えた本数が違えば
  `error: internal: ...` で止まる。列挙は、番号を 0 から順にパスへ戻したもの（17 節）。

## 5. アルゴリズムの検算（Python 模型）

`handover/model.py` は `run.rt` と `plan.rt` の逐語的な移植と、継続つきのプログラム点を総当たりする参照実装。
乱数で作った構造化本体（不正な `Exit`、重複ラベル、定数条件、発散呼び出し、先頭が `Unreachable` の
アーム、`WithStorage` の中のラベル、分岐を 3〜11 個つないだ「鎖」を含む）について、
パスの一覧・終わり方ごとの本数・周回するループ・始点になるラベル・死んだ分岐・`unreachable` の一覧が
一致すること、列挙したパスが通る（分岐, アーム）の組が「通れるアーム」の全部であることを確かめる。

```sh
python3 handover/model.py 1 20000    # 種と本数。「ok: ...」と出れば一致
```

## 6. 環境の作り方と、ビルド・テストの手順

```sh
handover/env.sh      # nightly-2026-08-15 + musl ターゲット、スワップ 24G（root 権限が要る）
handover/stage0.sh   # AnTT をビルド。4 コアで 16 分
handover/stage1.sh   # ステージ 1。rattle/build/stage1/bootstrap ができる。数時間
```

- この作業をした環境は 4 コア / 15.7 GiB。`JOBS=3`（1 ジョブ最大 4 GiB）。スワップ 24G を足したが、
  ステージ 1 の間メモリは 2〜4 GiB しか使わず、スワップは使われなかった。
- ステージ 1 の実測（4 コア）: 構文 5 分、名前解決 46 分、MIR 2679 バッチ 104 分（`JOBS=3`）、
  組み立て 54 分（`JOBS=4`。到達項目の調査 43 巡で 27 分、コード片 420 個で 22 分）。合わせて約 3.5 時間。
  変更入りの木だけで最初からやるなら `handover/stage1.sh`（= `bootstrap.sh` のステージ 1）で同じくらい。
- できたステージ 1 のコンパイラの速さ: `core` の `interface` 67 秒、`codegen-interface` 84 秒、
  `mir --dump-paths` は 1 分未満。コンパイラ全 77 クレートのダンプが 11 分。
- Bazel は入っていない。`bootstrap.sh` と `bootstrap/steps.sh` は Bazel 無しで動く。
- `rattle/build/` は `.gitignore` 済み。

### いちばん簡単な道（新しい環境で最初から）

```sh
handover/env.sh && handover/stage0.sh && handover/stage1.sh   # 約 4 時間。rattle/build/stage1/bootstrap
handover/rebuild.sh rattle/build/stage1/bootstrap             # 18 分。rattle/build/dumppaths/bootstrap（第 2 世代、速い）
RATTLE=$PWD/rattle/build/dumppaths/bootstrap bash rattle/compiler/mir/paths/tests/paths.sh /tmp/paths-test   # 30 秒
handover/dump-all.sh rattle/build/dumppaths/bootstrap         # 2 分半。全 77 クレートのダンプと検査
```

`stage1.sh` はこの木の `bootstrap.sh` のステージ 1 で、参照フロントエンド（AnTT で書かれた別実装）が
コンパイラを最初のバイナリにする。`rebuild.sh` は、すでにあるコンパイラにこの木をクレートごとにコンパイルさせて
リンクする（入力のハッシュが同じステップは飛ばす）。

ソースを直したあとの繰り返しは `rebuild.sh` だけでよい（数分）。ただし、渡すコンパイラと出力先が同じファイルに
ならないよう、写しを渡す。

```sh
cp rattle/build/dumppaths/bootstrap /tmp/given && handover/rebuild.sh /tmp/given
```

この作業では、第 2 世代のコンパイラでもう一度 `rebuild.sh` をかけた第 3 世代が、第 2 世代と
バイト単位で同じになることを確かめた（ブートストラップの不動点。4 分）。

### この作業で実際にやった道（素の木の成果物の使い回し）

引き継ぎには要らないが、記録として残す。変更の無い木（`anthropics/rattle` の素のクローン。この作業では
`/home/user/anthropics/rattle`）でステージ 1 を先に回し始めていたので、変更入りの木はその成果物を使い回した。
項目の番号はクレートの並び順に振られるので、素の木と違う最初のクレートより前の出力は、両方の木で同じになる
（ソースハッシュのクレートだけ別）。第 1 期はそれが `mir_paths`（75 番目、`driver` の次）、第 2 期は
`interpreter` が `mir_paths` に依存したので、`mir_paths` をその直前に入れ、そこから後ろ（`mir_paths interpreter
lower lang_items driver cli bootstrap`）とソースハッシュをやり直す。並びは素の木の順のままにして、新しい
クレートだけを最初に使うクレートの直前に入れる（`./bootstrap.sh` は BUILD ファイルの順で並べるが、どちらも
依存の後に並ぶので、できるコンパイラの意味は同じ）。

```sh
P=/home/user/anthropics/rattle/rattle          # 素の木の rattle フォルダ
handover/delta-stage1.sh $P prepare   # 素の木の名前解決が driver まで済んだら。作業フォルダとキャッシュを写す
handover/delta-stage1.sh $P front     # 変更したクレートだけ、構文・名前解決・MIR を参照フロントエンドに通す（8 分）
handover/delta-stage1.sh $P redo      # ソースを直したら。変更したクレートの出力を消す（そのあと front）
handover/delta-stage1.sh $P finish    # 素の木の MIR が全部済んだら。取り込んで組み立てる（54 分）
```

`front` が通れば「参照フロントエンドは新しいコードを受理する」と言える（ここで訳したバッチにスキップされた
項目があれば失敗する。`finish` の後は、素の木から取り込んだバッチの、元から許されているスキップ 146 件も
`skipped` に載るので、それは数えない）。素の木のほうは MIR が済んだ時点で止めた（素の木のバイナリは要らない
ので、組み立てを省いた）。

### 出力の検査

```sh
python3 handover/check_dump.py FILE.json...   # ダンプの中の、別々に計算した値どうしを突き合わせる
handover/dump-all.sh COMPILER                  # コンパイラ自身の全クレートをダンプして、上の検査にかける
```

## 7. 利用者の元メモとの違い（報告用）

- 「MIR は BasicBlock と Terminator の CFG」→ 違う。構造化 IR。フックは MIR で正しいが、
  列挙は木の上でやる。
- 「各基本ブロックに Span がある」→ MIR には無い。ソース位置が要るなら型付き本体
  （`rattle/compiler/body`、`Session::try_typed_bodies`）から出す必要がある。第 2 期でそうした（13.7）。
- 「証明済みの境界チェックは dead code として消えているので proved_unreachable と印を付ける」→
  Rattle の境界チェック（オーバーフロー、ゼロ除算、キャストも）は最初から実行時テストではなく証明ゴールで、
  MIR に分岐として現れない。印を付ける相手が無く、分母にも入らない。
  MIR に `Unreachable` として残るのは網羅的 `match` の「その他」などで、これは証明の結果を読まなくても
  MIR だけで分かる（ダンプでは `unreachable` のアームとして、パスから除く）。
  ただし「panic しないと証明された関数の panic パス」は契約を見ないと分からず、`diverges` のまま。

## 8. この環境でできないこと

（第 1 期の時点の記述。第 2 期で、証明器入りの `rattle` はこの環境でも作れ、新しいクレートの証明は
Bazel 無しで手動で回せると分かった。13 節を参照。）

- `bazel test //compiler:proved` の全体。32 GiB と Bazel と長時間が要る。Bazel の配布元
  （`releases.bazel.build` など）はこの環境のネットワーク設定で拒否される。
- `compiler/cli/rattle`（バイナリ本体）の証明。`proof_megabytes = 21500`（21.5 GB）で、下に 209 クレートある。
- `bazel test //compiler/mir/paths/tests:paths_test` そのもの。同じスクリプトを手で
  `RATTLE=rattle/build/stage1/bootstrap bash rattle/compiler/mir/paths/tests/paths.sh 作業フォルダ` として通した。

## 9. 次にやること

（第 2 期の終わりに書き、第 3 期と第 4 期（`e7073bd55` の push まで）で直した。第 5 期に 8〜10 を足した。第 1 期にここへ挙げた 4 つは、
証明を手で回す（13.3）、改名（13.1）、ソース位置と分子（13.4〜13.7）として済んだ。）

1. **Bazel と 32 GiB のある環境で、本物のテストと証明を回す。**
   `bazel test //compiler/mir/paths/tests:paths_test //compiler/mir/paths/tests:taken_test
   //compiler/mir/paths:mir_paths_test //compiler/interpreter:interpreter_test //compiler/cli:cli_test`。
   この環境では同じスクリプトと同じステップを手で通した（13.3、13.5）が、Bazel のサンドボックスでは回していない。
   バイナリ本体 `//compiler/cli/rattle` の証明（21.5 GB）は、ここで唯一回していない証明で、変えたのは
   `interpret.rt` と `main.rt` の数行（呼ぶ相手の契約が渡ることは 13.3 で確かめた）。
2. `steps::paths_of` と `places::of_unit` の allowance を狭められるか試す（今はどちらも `unrestricted`。
   `steps` 全体が元から `unrestricted` で、`of_unit` は `Pool::map` に `pool` の Allows の項が無いため）。
3. 上流への PR は、ブランチ（`HANDOVER.md` と `handover/` を外した 1 コミット）と英語の本文を用意してある
   （13.11）。fork の `claude/dumppaths-upstream`（`e7073bd55`）は、15 の修正も入れて作り直し、push してある
   （13.1）。`claude/dumppaths` の `rattle/` をさらに変えたら、出す前に `handover/upstream.sh` で作り直して
   push し直す（13.11）。新しいファイルの著作権行（今は SPDX 行だけ）は、出す前に上流の流儀を確かめる。
4. 機能の候補: ループの頭とパスの終わりの位置、契約を読んで「panic しないと証明された関数の `diverges` パス」を
   分母から除く、`interpret` が `#[test]` を選んで走らせるオプション（今は `handover/record-tests.sh` のルートで
   代用）、出力の重なりの検査をファイルの同一性で行う（`--output` と `--dump-paths` も含めて。13.8）。
5. 位置のコスト（`mir` ステップの 1.20〜1.96 倍。`core` で 1.43 倍。15.4。`-O3` では 1.3〜1.8 倍。16.3）を下げるなら、`mir` ステップが
   lowering のために作る型付き本体から位置を取る（今は項目を検査し直している。MIR に Span を持たせない設計は
   そのまま保てる）。
   そうすれば、判断ごとに lowering が見た文を直接対応づけられるので、`fits` が見分けない同じ種類どうしの
   入れ替わり（13.9）も心配しなくてよくなる。
6. 最終レビューで仕様として書くにとどめたもの（13.9）: `macros` に規則が書いた呼び出しを全部出す（展開の
   記録 `Origins` に、規則の中の呼び出しも残す必要がある）、`|` の腕の 2 回目の switch の、通らない腕に
   `unreachable` の印を付ける（lowering の変更）、消した属性の後ろの列を文字で数える（消した部分を元の
   テキストで数える。エラーの表示も同時に直る）。
7. （第 3 期）ダンプと記録に MIR のハッシュを書き、違う MIR から出た組を拒む（別のレビューの指摘。14.4）。→ 書く方は 19 節で
   済み。`handover/coverage.py` はまだ突き合わせない（`handover/graph.py` が突き合わせる）。
   `Keys::finds_all` の u64::MAX の件は、上流に知らせる文面を用意した（14.2）。利用者が出したら、その番号を
   ここに書く。
8. （第 5 期）**記録を使わない `interpret` が、`-O3` では上流より 2〜7% 遅いのを戻す（16.3、16.4 の 2）。**
   `Frame` に足した `id`・`arm`・`trail`（80 バイト）を、フレームの外（記録の側に、フレームと並ぶスタックを
   持つ）か 1 つのポインタに出す。直したら、`interpreter` の証明（13.3）、`taken.sh`、記録の一致（16.2）、
   16.3 の測定をやり直す。上流に出す前に直したい所で、直すまでは PR 本文の費用の節に測った値を書いてある。
9. （第 5 期）記録ありの費用（`-O3` で記録なしの 1.2〜1.6 倍）を下げる。`Frame::mark` が、判断・ブロック・ループ・
   呼び出しの文のたびに表を引く所から（16.4 の 1）。
10. （第 5 期）`-O3` のプロファイルを、インタプリタを走らせる訓練を足して取り直す（16.4 の 5。上流の
    `tools/profile/train.sh` を変える話）。
11. （第 6 期）**WASM への計装。** 17.3 の分け方で、`MIR → WASM` のツールの側に作る。そのツールはこの木に無い。

## 10. 証明について分かっていること（第 1 期の時点の見込み。第 2 期に手で確かめた結果は 13.3）

- `mir_paths` は `#![never_panics]`。二項演算・添字・`unwrap`・縮小キャストを使わず、
  `saturating_*` / `checked_*` / `.get()` だけで書いたので、ゴールは出ないはず。
- 全関数が非 total なので、ループに尺度は要らない。不変条件のレコードも、既存コードの前例からは
  要らない見込み。ただ `cli` の `render::printable`（`for it in s.chars()` の中で `it as u32`）だけは
  `loop-it = λ now. Unit` というレコードを持っている。理由は突き止めていない（ループの要素そのものの
  キャストが原因だろう、というのは推測）。同じ形だった `json.rt` は、キャストをループの外の関数に移した。
- `specs/Allows.antt` は `("", allocations)`。`cli` 側の呼び出し元 `steps::write_paths` は
  `#[unconfined]` で、`steps` は `unrestricted`。
- どれも `bazel test //compiler/mir/paths:mir_paths_test //compiler/cli:cli_test` で確かめる必要がある。

## 11. レビューで見つかったことと対処

別エージェント 3 本（意味論／コンパイルと証明の可否／CLI とビルド・文書）に、読むだけの敵対的レビューをさせた。

| 指摘 | 対処 |
|---|---|
| テスト用ソースの `early` は死んだ分岐にならない（elaboration が `return` の後ろを捨てる）。`dead`・`always`・コルーチンの形が無い | `stops`（`panic!();` の後ろの分岐）、`fixed`（`if false`）、`twice`（`async fn`）に差し替え・追加 |
| 届かないコードの中のラベルがパスの始点になる | ラベルを含む分岐にパスが届くときだけ始点にする |
| 先頭が `Unreachable` のアームへのパスが本数と上限を食う | そのアームはパスが通らないことにした（分岐の `unreachable` には載る） |
| switch のキーや頭打ちの数が 2^53 を超える JSON 数値になる | キーは文字列にした。数は数値のまま（README に明記） |
| 上限を `u64::MAX` にすると、頭打ちの関数を際限なく列挙する | 頭打ちなら列挙しない |
| `WithStorage` / `WithWitness` の中のラベル（コンパイラは書かない） | 始点にしない |
| **通常の添字は Rattle 方言では分岐を書かない**（README・テスト・この文書の誤り） | 記述を訂正。実機の出力でも `third` は分岐 0 |
| `paths_test` が、まだ無い `shapes.json` を参照している | 実機の出力を検算して `shapes.json` を置いた |
| `--if-io-tests` と併用すると、古いダンプが空の MIR の横に残る | 併用を拒否する（`a step takes only one of ...`） |
| 「数え上げは 2 回」という記述（周回するループが無ければ 1 回） | README とコメントを訂正 |
| `write_paths` が `Allows.antt` で `unrestricted` のまま | 未対処（9 節の 2）。証明を回せないので足していない |
| 証明は一度も回っていない | 未対処（8 節） |

レビューが「問題なし」と確認した主な点: 呼んでいる関数・メソッドの名前と型（`requires` 付きのものは無い）、
網羅性・可変性・ムーブ、ループ不変条件のレコードが要らないこと、`BUILD.bazel` と登録、ブートストラップの
スクリプトが新クレートを拾うこと、スタック深さのテストに行が要らないこと。

## 12. 実測（ステージ 1 のコンパイラで、コンパイラ自身の 77 クレートをダンプ）

```sh
handover/dump-all.sh rattle/build/stage1/bootstrap     # 11 分。rattle/build/dumps/*.json
```

- 関数 44,210、分岐 57,483（`switch` 29,010、`cond` 28,473）、アーム 139,348、うち取りうるもの 124,512。
- 先頭が `Unreachable` のアームは 14,830（全部が `switch` の「その他」、つまり網羅的 `match`。`switch` の 51% がこれを持つ）。定数条件 6、死んだ分岐 0、
  コルーチン 0（コンパイラは `async` を使っていない）。
- ループ 6,706（全部が周回する）。
- パス数の中央値は 1。1 本だけの関数が 56%、16 本以下が 96.2%、256 本以下（既定の上限内）が 99.8%。
  上限を超えて列挙されなかった関数は 86。最大は `driver::constants::resolve_and_compute` の約 1.76 兆本（分岐 85）。
- 終わり方: `abort` 14、`diverges` 5,172、`unreachable` 7（どれも本体全体が `Unreachable` の、呼ばれえない関数）、`fault` 0。
- 列挙した関数すべてで「数えた本数 = 列挙した本数」（違えばコンパイラが内部エラーで止まる）。
  `check_dump.py` の検査（通るアームの集合、終わり方の内訳、順序と重複、合計）もエラー 0。
- 上限 20,000 で `typeck`（1,869 関数、27,531 パス）を全部列挙させても整合し、MIR の出力は変わらない。
- 新クレート自身は 66 関数・1,774 パス。`cli::steps::write_paths` は 6 パスで、ソースから手で数えた結果と一致。
- 第 2 世代のコンパイラ（`rattle/build/dumppaths/bootstrap`）は同じ 77 クレートを 2 分半でダンプし、
  出力はステージ 1 のものと全部同じ（`DUMPS=build/dumps2 handover/dump-all.sh rattle/build/dumppaths/bootstrap`）。
- リポジトリのテストプログラム（`reference/tests/programs` と `tests/programs` の 273 ファイル）にも一括でかけた:
  単体でコンパイルできた 199 本（1,929 関数、コルーチン 16 個）のダンプはすべて検査を通り、内部エラーは 0。
  残り 74 本は別クレートが要るなどの理由でコンパイル自体が拒否され、ダンプは残らなかった（仕様どおり）。
  ほかに `async` のテスト 5 クレート（コルーチン 33 個）も検査を通った。
- ほかに実機で確かめた形: ループの中の `await`（ラベルとループの両方が始点になる）、ガード付きや範囲の `match`
  （`cond` の列になる。`Unreachable` は出ない）、`match items[2] { _ => 0 }`（`unreachable: [1]` の `cond`）、
  負のキー（`i8` の -1 は `"255"`、`i64` の -1 は `"18446744073709551615"`）、`i128` の `match`（`cond` になる）、
  クロージャ（`...::closure-1::Fn::call`）、9 個の `if`（512 本で `listed: null`）。


## 13. 第 2 期: 改名、証明の確認、分子の記録、ソース位置

利用者の指示（第 1 期の「次にやること」への回答）: 1. 証明を回して直す、2. オプション名はハイフン入りでよい、
3. 分子（実行時にどのパスを通ったか）を `interpret` に足す、4. 分岐ごとのソース位置を型付き本体から出す。

### 13.1 状態

| 項目 | 状態 |
|---|---|
| 2. 改名 | **済。** `--dump-paths` / `--dump-paths-limit`（コミット `7e0c99a74`） |
| 完全版コンパイラ（証明器と `interpret` 入りの `rattle`） | **この環境で作れる。** `handover/full.sh GIVEN` → `rattle/build/dumppaths/rattle`（差分ビルドなら 1 分）。これは最適化なしのビルドで、`-O3` にするのは `handover/optimize.sh`（16.1） |
| 1. 証明: `mir_paths`・`interpreter`・`cli` | **済（最新のソースで）。** 3 クレートとも `theorem --trial` の未証明ゴール 0、`contracts` → `theorem` → `typing` が通る（`*_test` 相当）。手書きの証明・spec の変更は無し。Allows に `("places::of_unit", unrestricted)` を 1 行足した（13.7） |
| 1. 証明: `cli/rattle`（バイナリ本体。`interpret.rt` と `main.rt` の数行） | **未確認。** 21.5 GB 要るので回せない。ただし呼んでいる `mir_paths::Taken::finish` の契約が `interpreter.contracts.below` で渡ってくることは確かめた（13.3） |
| 3. 分子の記録 | **済。** `rattle interpret --record-paths FILE.json [--record-paths-limit COUNT]` |
| 3. 記録の検証 | **済。** `tests/taken.sh`（3 本のプログラム＋歩数切れ。期待値は手計算と一致）、テストプログラムの一括検査（13.5）、敵対的レビュー 3 本（13.8） |
| 4. ソース位置 | **済。** 判断ごとの `at`（`path:line:column`）・`from`・`macros`、関数ごとの `at`（13.7）。全 210 クレートで判断の 98.07% に位置が付く |
| `#[test]` の分子 | **道具を用意した。** コンパイラは変えずに、テストを 1 つ選んで走らせるルートを作り、テストごとに `interpret` する（`handover/record-tests.sh`、13.5） |
| 参照フロントエンド（ステージ 0）が第 2 期のソースを受理するか | **済（最終のソースで）。** 最初に変わった `mir_paths` から後ろの 7 クレートと、ソースのハッシュを持つ `compiler_source`（236 バッチ）を MIR まで通し、スキップ 0。`compiler/cli/rattle` はステージ 0 が作らないので入らない（`delta-stage1.sh redo` → `front`、2 並列）。バックグラウンドの 30 分の時間切れで止まった分は、出来た出力を使って続きから走らせた（最後の続きが 17 分） |
| 上流への PR の用意 | **済。** `handover/upstream.sh` が、`claude/dumppaths` にコミットされた木から `claude/dumppaths-upstream`（上流の `main` の上に `rattle/` の変更だけの 1 コミット）を作る。本文は `handover/upstream-pr.md`。fork に push 済み（`e7073bd55`、50 ファイル、すべて `rattle/` の中。第 3 期の paths のテストと README の直し、15 の修正を含む）。前の `b6fc73f38` から `handover/upstream.sh` で作り直し、13.11 の `--force-with-lease` の手順で push し直した（前との違いは `rattle/compiler/cli/src/places.rt` だけ）。本文 `upstream-pr.md` は 15 の後の数を書いている。PR はまだ出していない（13.11） |

### 13.2 完全版コンパイラの作り方と、バイナリの世代の注意

```sh
cp rattle/build/dumppaths/bootstrap /tmp/given          # 第 1 期の第 2 世代コンパイラの写し
handover/full.sh /tmp/given                             # rattle/build/dumppaths/rattle（初回は 210 クレート）
IMAGE=no JOBS=3 handover/full.sh /tmp/given             # ソースを直したあとの作り直し（1 分半）
```

**ここで作る `rattle/build/dumppaths/rattle` は、最適化なし（`--baseline`）のビルドである**（第 5 期に分かった）。
同じソースを `-O3`（`bootstrap.sh` の `build/rattle` の段階）にしたものより、`mir` と `interpret` で 20〜50 倍、証明で
3〜4 倍遅い。時間を測る時と、バイナリを人に渡す時は、16.1 の `handover/optimize.sh` で `-O3` にする。

**コンパイラは、ソースハッシュの違うバイナリが書いたファイルを読まない。** ソースを 1 行でも直して作り直すと、
以前のバイナリが書いた `.interface` / `.mir` / `.contracts` などは全部読めなくなる。だから:

- ライブラリの MIR（`rattle/build/lib`）は、コンパイラを作り直すたびに消して作り直す（1 分弱）:
  `rm -rf rattle/build/lib && DUMPS=build/lib handover/dump-all.sh rattle/build/dumppaths/rattle library/std`
- **証明には、固定した 1 つのバイナリを使う。** `rattle/build/proofs/rattle` は記録機能を入れる前の完全版の写しで、
  これに「今のソース」を普通の入力として証明させる（証明器が読むのはソースで、証明器自身のソースではない）。
  こうすると、下位クレートの契約（6 分〜）を作り直さずに済む。

### 13.3 証明を Bazel 無しで回す

`bazel/proofs.bzl` と `bazel/dev.bzl` がやることを、`handover/prove.sh` が手でなぞる。

```sh
P=rattle/build/proofs                     # 作業フォルダ（数 GB になる）。$P/rattle が証明に使うバイナリ
handover/prove.sh $P/rattle $P front compiler/mir/paths:mir_paths logic   # 論理の検査。1 回だけ（1 分強）
handover/prove.sh $P/rattle $P front compiler/mir/paths:mir_paths below   # 下の 14 クレートの interface と contracts（6 分）
handover/prove.sh $P/rattle $P front compiler/mir/paths:mir_paths trial   # theorem --trial。残ったゴールを表示（18 秒）
handover/prove.sh $P/rattle $P front compiler/mir/paths:mir_paths full    # contracts → theorem → typing（30 秒）
handover/prove.sh $P/rattle $P front compiler/interpreter below           # 下にもう 2 クレート（30 秒）
handover/prove.sh $P/rattle $P front compiler/interpreter trial           # 1 分半
handover/prove.sh $P/rattle $P front compiler/interpreter full            # 2 分強
handover/prove.sh $P/rattle $P backend compiler/cli logic                 # backend の論理（x86 の模型入り）。50 秒
handover/prove.sh $P/rattle $P backend compiler/cli below                 # 下の 75 クレート。長い
```

- `trial` は `--only 名前の接頭辞` で関数を絞れる（証明上の名前。`m::f` は `m-f`、メソッドは
  `denotation-frame-impl-Frame-a-step` のような形）。該当なしはエラーになる。
- **`trial` が本当にゴールを見つけることは確かめた。** `fn sanity(numbers: &[usize]) -> usize { numbers[0] + 1 }`
  を一時的に足すと `goal in_bounds-numbers` と `goal overflow_add-result` が報告され、消すと 0 に戻る。
- 出力があるステップは飛ばすので、下位クレートのソースを直したら `$P/名前.*` を消してから回す。
- 証明の対象クレートのソースを直したら、`$P/mir_paths.{contracts,theorem,typing}` などを消して `full` をやり直す。
- 証明のために契約を弱めたり `requires` を足したりはしていない。`proved = False`、`unproved`、`axioms` も足していない。
- **`cli/rattle` が `mir_paths` に直接依存していないことについて。** `interpret.rt` は `Taken::finish`（`mir_paths` の
  メソッド）を呼ぶが、`compiler/cli/rattle/BUILD.bazel` の deps に `mir_paths` は無い。`theorem` ステップが読むのは
  直接の依存の契約と、それらが「渡す」部分（`NAME.contracts.below`）だけなので、確かめた:
  `interpreter.contracts.below` に `mir_paths::taken::impl-Taken::finish` の契約（requires / ensures / allows /
  panics_only_if など）が入っている。さらに、同じ形（`interpreter` にだけ依存する `driver`）に一時的に
  `taken.finish(...)` を呼ぶ関数を足して `trial` をかけると、`finish` については何も言われず、わざと入れた
  オーバーフローのゴールだけが出た（確認後に元に戻した）。だから deps の追加は要らない。

### 13.4 分子の記録: 何を足したか

- **オプション**: `rattle interpret ... --record-paths FILE.json`、`--record-paths-limit COUNT`（既定 256）。
  `compiler/cli/src/arguments.rt`、`compiler/cli/rattle/src/interpret.rt`。
- **`mir_paths` に 3 ファイル**:
  - `src/chart.rt`: 関数の本体に番号を振り（関数本体が 0、分岐のアームは連番、ブロック・ループ・storage は 1 つずつ）、
    各文が「何番の分岐か／何番のループか／どの内側の本体に入るか／戻らない呼び出しか」を引けるようにする。
    番号の振り方はダンプと同じ「書かれた順」。
  - `src/taken.rt`: `Taken`（記録全体）と `Trail`（1 回の呼び出しが今いる本体の列と、たどっているパス）。
    関数は最初に呼ばれた時に chart を作る。JSON を書くのもここ。
  - `src/never.rt`: 「戻らない呼び出し」の判定を `run.rt` から切り出して、両方で使う。
- **インタプリタ**（`compiler/interpreter`）: `Evaluator` に `taken: Option<Taken>`、`Frame` に `id`、`arm`
  （直前の `Cond` / `Switch` が取ったアーム）、`trail`。`Frame::step` は記録中だけ `step_recorded` に回る。
  `step_recorded` は、これから実行する文を分類し（`Seen`）、実行後に記録へ知らせる。記録なしの経路に足したのは
  「記録中か」の判定 1 つと、`cond` / `switch` でのアーム番号の保存だけ。
  結果は別の入口 `Program::run_recording(...) -> (Run, Taken)` で返す（`Run` の型は変えていない）。
- **書式**は `rattle/compiler/mir/paths/README.md` の「What a run took」。関数ごとに `calls`、分岐ごとのアームの回数 `arms`、
  終わりまで行ったパス `taken`（回数つき）、実行が終わった時に途中だったパス `cut`、上限を超えた分 `unlisted`。
- **記録するのはインタプリタだけ。** コンパイルした実行ファイルには何も入らない。`interpret` をオプション無しで
  走らせた時の差は 13.6。
- `Frame` は 80 バイト大きくなった（`id`、`arm`、`trail: Option<Trail>`）。深さ 100,000 の再帰で、最大 RSS が
  223.3 MiB → 231.0 MiB（記録なし）、記録ありで 237.0 MiB（レビューの実測）。
- 呼び出しを数えるのは、呼ばれた関数の最初の 1 歩を実行した時。1 歩も実行しないうちに実行が終わった呼び出しは、
  バックトレースには出るが記録には無い。終わったコルーチンの `poll` は呼び出しとして数えるが、ラベルに着く前に
  abort するのでパスを始めない。どちらも README に書いた。
- 記録のファイルは、プログラムの出力と結果ファイルを書いた後に書く（書けなくても、実行の結果は失われない）。

### 13.5 記録の検証

```sh
RATTLE=$PWD/rattle/build/dumppaths/rattle bash rattle/compiler/mir/paths/tests/taken.sh /tmp/taken-test   # 50 秒
handover/record-all.sh rattle/build/dumppaths/rattle /tmp/record-all     # テストプログラム全部。6 分半
python3 handover/coverage.py --dump app.json lib/*.json --record app.taken.json --functions --missed
```

- `tests/taken.sh`（Bazel では `//compiler/mir/paths/tests:taken_test`）: `walks.rt`（分岐・ループ・switch・再帰・
  コルーチンの再開・呼ばれない関数）、`falls.rt`（呼び出しの中で panic）、`turns.rt`（外側のループへの `continue`、
  `dyn` を開いたスコープの中のループ、ループの中の中断、どの実行も届かない判断の後の判断）を記録つきで
  走らせ、テストクレート自身の関数の記録を期待値と比べる。期待値は手計算と一致。`spins.rt` は歩数切れで
  止まる実行（入れ子の呼び出しが `cut` になる）。ほかに: 記録の有無で結果が変わらない、記録の各行の形
  （JSON として壊れていない。同じ関数が 2 度出ない。上限を超えて並べない）、記録のすべての関数（core の関数も）が
  ダンプにあり、名前と判断ごとのアームの数が合う、通ったパスがすべてダンプの列挙にあり、`cut` のパスはダンプの
  あるパスの始まりと一致する、回数が合う（README の「The counts add up」: 呼び出しの数と、アームごとの回数を、
  パスの回数から検算する）、上限 0 や 1 でも、関数ごとのパスの回数の合計（並べた分と `unlisted`）が変わらない、
  始められない実行は古い記録を残さない、書けない記録は実行の結果を消さない、オプションの誤用 6 種。
- `handover/record-all.sh`: `rattle/tests/programs` の `main.rt` 121 本のうち、単体でコンパイルできたのは 89 本。
  そのうち時間内に終わる 88 本を記録なし・ありの両方で走らせた。**88 本すべてで、結果ファイルと標準出力が記録の
  有無で同じ、通ったパスは全部ダンプに列挙されたもの、回数の検算も一致**（25,837 回の呼び出し。
  `coverage.py --strict` の警告 0）。残りは、別クレートが要る 32 本と、どちらの実行も制限時間で終わらない 1 本
  （`orders/scalars`）。記録に現れた形: ラベルからの始点（コルーチン。3 本）、ループ（48 本）、`cut`（16 本）、
  `diverges`、`abort`。この時の版は「記録ありだけが失敗する」実行も skip に数えていた（レビューの指摘）。
  今の版は、終了コード・結果・標準出力・標準エラーを `SEEDS` の各 seed で比べ、違えば「不一致」として失敗する。
- `handover/coverage.py`: ダンプと記録を突き合わせて、クレートごと（`--functions` で関数ごと）に
  関数・ブランチ・パスのカバレッジを出す。`--missed` で通っていないアームとパス、`--strict` で不整合があれば失敗。
- **単体テスト（`#[test]`）: `handover/record-tests.sh`。** `#[test]` は普段ハーネスがネイティブで走らせ、
  `rattle interpret` が走らせるのは `main` だけ。そこでコンパイラは変えずに、`env!("TEST")` で選んだテスト 1 つを
  走らせるルート（`handover/harness/chosen.rt`、io テスト用に `chosen_io.rt`。中身は `bazel/harness` と同じ
  `builtin # with_tests`）を作り、テストごとに `mir --env harness/TEST=ID` → `interpret --record-paths` する。
  合否の決まりは `run_tests.sh` と同じ。全テストの記録を足し合わせて、テスト無しでビルドしたクレートのダンプ
  （`coverage.txt`）と、テスト付きのダンプ（`coverage.tests.txt`）に対するカバレッジを出す。

  ```sh
  handover/record-tests.sh rattle/build/dumppaths/rattle /tmp/rt-stack tests/runner/stack     # 4 テストとも合格
  handover/record-tests.sh rattle/build/dumppaths/rattle /tmp/rt-headers tests/runner/headers # io と panics のテストも
  ```

  インタプリタに無いもの（ファイル、多くのシステムコール、ステップ上限を超える実行）を使うテストは失敗として出る。

### 13.6 オーバーヘッド

`handover/overhead.sh PROGRAM.rt RUNS WORK NEW NEW_LIB [OLD OLD_LIB]` で測る。

- **記録が乗るのは `interpret --record-paths` の時だけ。** コンパイルした実行ファイルには乗らない。オプション無しの
  `interpret` は、記録を入れる前のコンパイラと比べて、レビューの実測で 0.95〜1.02 倍、最終の測定で 0.99〜1.01 倍で、
  誤差の範囲だった（記録の有無で分かれるのは「記録中か」の判定 1 つと、アーム番号の保存だけ）。**ただし、これは
  最適化なしのビルドでの話で、`-O3` で測ると上流より 2〜7% 遅い（16.3）。**
- 記録ありの `interpret` は、記録なしの 1.08〜1.32 倍（レビューの実測。呼び出しが多い fib(25) で 1.12〜1.17、
  判断だけの密なループで 1.30〜1.32、ソートと HashMap の混ぜ物で 1.08、`tests/programs/orders/scalars` で
  283.0 秒 → 309.2 秒 = 1.093）。別のレビューでは 144 万回呼ぶプログラムで +14〜17%、小さいプログラム
  （呼び出し 2,090 回）で 0.51 秒 → 0.58 秒（3 回ずつの中央値。記録なしでも 0.45〜0.56 秒とばらつく）。
- **静かな状態での最終の測定値（13.10）**: 記録ありは記録なしの 1.12〜1.25 倍、記録なしは記録を入れる前の
  0.99〜1.01 倍。
- **この節と 13.10 の値は、どれも最適化なしのビルド（16 節）でのもの。** `-O3` では、記録ありは記録なしの
  1.2〜1.6 倍、記録なしは上流の 1.02〜1.07 倍（16.3）。

### 13.7 ソース位置（項目 4）: 何を足したか

`rattle mir --dump-paths` が、関数ごとの `at` と、判断ごとの `at`（`path:line:column`）・`from`（何から出来た
判断か: `branch` / `switch` / `drop` / `resume` / `poll` / `state`）・`macros`（外側から）を書くようになった。
`totals` に `placed`（位置の付いた判断の数）。書式の `version` は 1 のまま（欄が増えただけ）。
詳しくは `rattle/compiler/mir/paths/README.md` の「Where a decision is written」。

- **仕組み**: MIR には Span が無いので、`compiler/cli/src/places.rt` が項目を型付き本体まで検査し直し
  （`Session::try_typed_bodies`。型検査・elaborate・借用検査で、lowering はしない。`theorem` ステップが
  証明の主張に位置を付けるのと同じやり方）、本体の点を書かれた順にたどって、lowering が判断にする文
  （`Lowering.antt` と `Coroutines.antt` の規則）を拾う。マクロ展開の中の位置は、エラーと同じ規則で
  外へ移す。`compiler/mir/paths/src/written.rt` が、その並びを MIR から数えた判断と照らし合わせ
  （数と種類が同じ。`resume` は `always == 1` の `Cond`）、**合う時だけ**書く。合わない関数は位置無し
  （lowering が判断を足したり減らしたりしても、位置がずれて付くことはない。同じ種類どうし、たとえば条件の
  判断と drop の判断の入れ替わりは見分けないが、今の lowering は入れ替えない）。
- **速さのための工夫**: 判断を持つ関数（と、それを中に書いた項目）だけを検査し直す。残りの関数は
  `Session::written` で項目の頭の位置だけを付ける。クロージャや async の部品は自分の項目を持たないので、
  名前の各接頭辞を項目 ID（パスのハッシュ。`ItemId::root(..).child(..)`）にして `Session::written` で引き、
  書かれた項目のうち最も内側のもの（関数でも static でもよい）の位置を使う。判断を持つ関数の外側の項目が
  MIR の関数でない（static のクロージャ）なら、その項目も検査し直す。最適化の前後で、210 クレート中 207 の
  ダンプがバイト単位で同じで、違う 3 つ（`cli`・`interpreter`・`rattle`）は、間に編集した関数の中だけが
  違った（行のずれと、編集した `of_unit` と `interpret::run` の形）。
- **全 210 クレート（`full.sh` が作る `rattle` の全部）での結果**（最終のソースで。13.10）: 関数 78,682、
  判断 131,637、位置付き 129,094（**98.07%**）。15 の修正で `cli` に関数が 9 個ふえ、関数 78,691、
  判断 131,647、位置付き 129,104 になった（割合は同じ。下の内訳は修正の前のもの）。`from` の内訳は
  branch 64,740・switch 64,100・drop 2,796。
  位置が無い判断 2,543 のうち 2,542 は、コンパイラが型のために書いたメソッドのもの（`from` だけある）。
  2,541 は derive が作ったもの（`#[derive]` のほかに、`core::tuple` の `derived!` と、`#[derive]` を書くマクロ
  `std::shared` の `shared_slice!`）、1 つは Rust 方言の型が derive 無しで持つ `drop`
  （`std::net::dns::exchange::Outcome`）。残る 1 つは組み込みの
  `generated_c65642c2f618fe00` の判断（`generated_*` は `core` に 74 個あり、型付き本体が無いので、関数にも
  判断にも位置と `from` が無い）。型付き本体のある関数で、位置が MIR の判断と合わずに捨てられたものは無い
  （`from` の無い判断は上の 1 つだけ）。判断の一部にだけ位置が付いた関数も無い。`check_dump.py` のエラー 0
  （`rattle/` で走らせて、`at` の行と列がファイルの中にあることも確かめた）。
- **コスト**: `mir` ステップの CPU 時間（3 回の最小）。最終版で `core` が 12.62 秒 → 20.38 秒（1.61 倍）、
  測った 6 クレートでは 1.24〜2.34 倍（判断の多い `typeck` が 2.34 倍。13.10）。13.9 の修正の前の版は `core` で
  1.55 倍、速さの工夫の前は 2.25 倍、位置を出す前の版（ダンプだけ）は 1.03 倍。時間の多くは検査し直す型検査に
  使われている（gdb で確認）。ただし、位置を求めるたびにテキストや展開の一覧を端から見ていた分もあった。
  1 ファイルの大きなクレートではそれがほとんどを占め、この 6 クレートでも増分の 14〜26% だった（15 で直した。
  15.4 で同じ時刻に測ると、旧の 1.26〜2.11 倍に対して、直した後は 1.20〜1.96 倍）。
- **テスト**: `tests/paths.sh` に `tests/spots/`（`spots.rt` と、モジュールのファイル `inner.rt`、Rust 方言の
  モジュール `rusty.rs`。マクロの中の判断、`drop` の位置、コルーチンの `resume` / `poll` / `state`、クロージャ、
  derive）。期待値 `spots.json` は実機の出力で、位置は手で確かめた（列は文字で数える、`&&` の両辺、マクロに
  渡した式と規則が書いた式、`?`、数える `for` の範囲、引数の `drop` が本体の `{`、`async fn` の `state` が
  その頭）。最終レビューのあとで、レビューが見つけた形をすべて足した（13.9: 規則が呼ぶマクロ、項目を書く
  マクロの中の呼び出し、static のクロージャと同じ名前の関数、マクロで書いた derive、`partial_cmp` の比較、
  自前の `drop` のあとのフィールドの drop、腕の末尾や閉包の引数の drop、`|` の腕の 2 回目の switch、
  腕を順に試す `match`、ラベル付き `while`、`async` ブロック、Rust 方言の算術の検査）。ダンプが書けない時も
  MIR は書かれることも `paths.sh` で確かめる。
- **証明**: `cli` の `specs/Allows.antt` に `("places::of_unit", unrestricted)` を 1 行足した。`of_unit` は
  スレッドのプールの `Pool::map` を呼び、`pool` の Allows にはその項が無い（何をしてもよい扱い）ので、
  `cli` で `pool.map` を呼ぶほかの関数（`steps` の `read_objects` など）と同じく `unrestricted` になる。
  項目の検査し直し（`Session::try_typed_bodies`）は `driver` の既定の `allocations` で足りる。それ以外の
  新しい関数はモジュールの既定（`allocations`）のままで証明が通る。

### 13.8 第 2 期のレビュー（記録の部分）と対処

ワークフローで 3 人のレビュアー（意味論、インタプリタへの影響、CLI・文書・テスト）を走らせた。各指摘を
別のエージェントが検証する段は、利用上限で動かなかったので、指摘は自分で再現・確認してから直した。

- **意味論**: ファズで作った約 6,000 本の記録が `coverage.py --strict` より厳しい検査を通り、手計算と
  照らしたプログラムも全部一致。間違った記録は見つからなかった。指摘: 終わったコルーチンの `poll` は
  パスに乗らない呼び出し（README を直した）、テストの穴（`tests/turns.rt` と `tests/spins.rt` を足した）、
  呼び出しは最初の 1 歩で数える（README に書いた）、上限は `taken` と `cut` にそれぞれ効く（README と
  `--help` を直した）、記録を書く順番（下）。
- **インタプリタへの影響**: 88 本 × 5 seed の 440 組で、記録の有無による出力・結果・終了コードの差は無し。
  ステップ上限で止まる位置も同じ。指摘: 記録をプログラムの出力より先に書いていたので、記録が書けないと
  実行結果まで失われた（順番を直し、`taken.sh` に検査を足した。直す前のバイナリでは落ちることも確認）、
  `record-all.sh` が「記録ありだけ失敗」を skip に数えていた（直した）。
- **CLI・文書・テスト**: `prove.sh` の `print` モードが対象の証明の出力を消していた（直した。今は何も
  消さない）、`taken.sh` が記録の先頭行と `totals` を見ていなかった（`framed` で、関数の行から足し直した
  値と比べるようにした）、`coverage.py --strict` が別のプログラムのダンプでも通った（記録の関数が 1 つも
  ダンプに無ければ警告に。`record-all.sh` は、どのダンプにも無い関数があれば失敗）、`coverage.py` の
  `cut` の言い方と `global::extern-*` の数え方（直した）、README の文のいくつか（直した）。
  直していないもの: 出力のパスを文字列で比べるので、`./a.json` と `a.json` のように同じファイルの別の
  書き方だと「出力どうし・入力との重なり」の検査をすり抜ける。しかも、走らせる前に古い出力と古い記録を
  消すので、記録のパスが入力の別の書き方だと、その入力が消えて実行は「読めない」で失敗する
  （`--record-paths ./in.json ... in.json`。`--output` を入力の別の書き方にした時も元から同じ）。
  `--output ./both.json --record-paths both.json` なら、結果は記録で上書きされる。これは `--output` や
  `--dump-paths` も元から同じで、直すなら全部の出力をまとめて（ファイルの同一性で比べ、消す前に調べる）
  直すべきもの。README（ファイル名の検査の段落）と PR の本文に、限界として書いた。

### 13.9 最終レビュー（ソース位置と道具）と対処

ワークフローで 3 人のレビュアー（位置の意味、位置の頑健性、第 2 期の修正と道具・文書）を走らせ、各指摘を
別のエージェントが再現して確かめた（今回は検証の段も動いた）。位置の意味のレビュアーは小さなプログラム
23 本の位置を手で確かめ、実行して通った判断がすべて実際に走ったソースにあることを記録で照らした。
頑健性のレビュアーは、MIR・標準出力・終了コードが `--dump-paths` の有無で同じこと、スレッド数や繰り返しで
ダンプが同じこと、最適化の前後でダンプが同じことを確かめた。どちらも判断の順番の取り違えは見つけなかった。

直したもの（コード）:

- **同じ名前の関数を拾う**: 名前を `::` で外側へたどる時、MIR の関数の名前だけを見ていたので、
  `mod m` の static のクロージャが、無関係な `fn m` の位置になった（モジュールと関数は名前空間が別）。
  各接頭辞を項目 ID にして `Session::written` で引き、書かれた項目のうち最も内側のもので止まるようにした。
- **static のクロージャに位置が無い**: static は MIR の関数でないので、検査し直す対象に入らなかった。
  判断を持つ関数の外側の項目が MIR の関数でなければ、それも検査し直すようにした（関数の中の static も）。
- **アロケータの関数が `main` の属性の行に付く**: `std` がプログラムの `main` の横に書く
  `global::extern-*` の 4 関数が、`main` の最初の属性（`#[unconfined]` など）の行を指していた。展開を出た
  位置が、展開のもとの項目全体に当たるなら、属性の後ろ（項目の頭）にするようにした。
- **ダンプが書けないと MIR も消える**: ダンプを MIR より先に書いていたので、ダンプの書き込みに失敗すると、
  古い MIR も新しい MIR も残らなかった（13.8 で記録について直したのと同じ問題）。MIR を先に書き、ダンプを
  後にした（`steps::paths_of` がダンプの文字列を作り、`finish` が MIR を書いてから書き出す）。
  `paths.sh` に検査を足した。

直したもの（文書と、仕様の明記）:

- **`macros` に、マクロの規則が書いた呼び出しが載らない**（`twice!` の規則が呼ぶ `pick!`、`assert_eq!` が
  呼ぶ `assert_comparison!`、再帰の内側の呼び出し）。展開の記録（`Origins::macros`）は項目のテキストにある
  呼び出ししか持たず、ほかのクレートのマクロは規則がこのクレートに無いので、全部を正確に出すことはできない。
  README の定義を「項目のテキストにある呼び出し（関数の項目と、マクロがその項目を書いたなら呼び出しの
  ある項目、…）」と正確に書き直した。項目を書くマクロの規則の中の呼び出し（`make_checker!` が書いた関数の
  `assert!`）は、書かれた項目のテキストにあるので載る。
- **マクロで書いた derive**（`Debug`、コンパイラの `Pack`）のメソッドとその判断は、derive の名前の位置に
  付く（組み込みの derive は型の位置で、判断には位置が無い）。README に書いた。
- **README の表に無かった判断の出どころと位置**: Rust 方言の算術の検査（README は「判断にならない」と
  誤って書いていた。実際は演算子の位置の `branch` で、失敗すると panic）、`partial_cmp` を呼ぶ比較（比較の
  位置の 2 つの `switch`）、自前の `Drop::drop` のあとの、enum のフィールドの drop（`self` の位置の `switch`）、
  ラベル付き `while`（ラベルの位置）、`async` ブロックの `state`（それを書いた項目）、腕を順に試す `match` の
  部分パターンの検査（部分パターンの位置。決定木の形では switch が `match`、範囲などの検査は部分パターン）、
  drop の位置の規則（式の最後の文字なので単語の最後の文字にもなる、引数は本体の `{`、閉包の引数は `|`、
  取り消しは `.await`）。
- **`|` の腕の 2 回目の switch**: 値で受ける（Copy でも Drop でもない）enum の `match` で、`A | B =>` の腕は
  どちらに合ったかをもう一度 switch で調べ、その switch には最初の switch が別の腕へ送った値の腕も
  印無しで残る。どの実行も通らない腕が `branches` と `paths` に数えられる。lowering の性質なので README に
  書いた（直すなら lowering で、MIR が変わる）。
- **`fits` の言い過ぎ**: 数と種類（`Cond` / `Switch`）しか見ないので、同じ種類どうしの入れ替わりは
  見分けない。README とコメントの「取り違えない」を「判断が増減しても位置がずれて付かない」に直した。
- **列がバイトで数えられる場合**: 同じ行で、コンパイラが消す属性や項目（`#[cfg]` で外れた項目、`reason` に
  非 ASCII のある `#[allow]` など）の後ろでは、列がその部分のバイト数で数えられる。消した部分を空白
  1 バイトずつで埋めるためで、エラーの表示も同じ（元からの性質）。README に書いた。
- **この引き継ぎ書の 13.7**: 数が最適化の前のダンプ（dumps3）のもの、「並びが合わなかった関数が 1 つ」は
  誤り（`generated_*` は型付き本体が無いので照らし合わせまで行かない）、`unrestricted` の理由（`Pool::map`
  のため）、13.9 への前方参照。すべて直した（最終の数は 13.10）。

spots に、上の形をすべて足した（13.7 のテスト）。修正後のコンパイラで、ライブラリ 7 クレートのダンプは
修正前とバイト単位で同じ（その中に該当する形が無いため）。レビュアーの再現プログラム（同じ名前、static、
アロケータ）はすべて正しい位置になった。

修正と道具・文書のレビュアー（第 2 期の修正が効いているか、`taken.sh` が何を見落とすか、道具と文書が正しいか）は、
13.8 の 4 つの修正（記録を出力の後に書く、上限が `taken` と `cut` に別々、呼び出しは最初の 1 歩から数える、
終わったコルーチンの `poll`）がどれも効いていることを再現で確かめた。`record-all.sh` を全部走らせ直して
88 本合格・失敗 0・不一致 0、呼び出し 25,837 回、記録に現れた形の数も 13.5 と同じ。指摘とその対処:

- **`taken.sh` が見落とす壊れ方**（記録をわざと壊して、テストが気づくかを見る変異テストで 20 種）: core の関数の
  記録の誤り（回数、id、並び、重複、作り物のパス）、JSON の壊れ（カンマや引用符の欠け）、上限 0・1 の記録の
  一部の欄。テストを強めた: core のダンプも作って、記録のすべての関数をダンプと照らす（名前、判断ごとの
  アームの数、通ったパスが列挙にあること、`cut` のパスがあるパスの始まりであること）、各行の形の検査、
  回数の検算（README の「The counts add up」）、上限での並べ方の検査、上限を変えた記録どうしで関数ごとの
  パスの回数の合計が同じこと、`spins` の自前の関数を丸ごと比べる（ループが回った回数だけは core の実装
  しだいなので、実行から取って 2 つの記録で突き合わせる）。同じ変異を当て直すと、捕まらないのは core の関数の
  並び順の入れ替え 3 種（順は core の実装しだいなので固定しない）と、実際には何も変えない 1 種だけ。
  変異テストの道具は scratchpad の `run6/mut`（レビュアーのものの写し）。
- **README の「What a run took」**: 実行が呼び出しの中で終わると、返っていない呼び出しはどれも `cut` になると
  書いていたが、戻らない関数の呼び出し（`"diverges"`）と `Abort`（`"abort"`）でパスを終えた呼び出しは `cut` に
  ならない。panic は `std::rt::panic` など戻らない関数を通るので、panic した呼び出しから abort までは終わった
  パスで、`cut` はその外側だけ。そう書き直した。「記録に無い関数は呼ばれていない」も「1 歩も実行していない」に。
- **`record-tests.sh` の `#[should_panic]` の判定**: 標準エラー全体から期待した文を探していたので、
  `run_tests.sh` なら失敗するテスト（文が panic のメッセージの外にだけある、期待した文が複数行）が合格に
  なっていた。`run_tests.sh` の `has_message` をそのまま写した（レビュアーの 4 本で、`run_tests.sh` と同じ判定）。
- **`coverage.py --strict`**: ライブラリのダンプと一緒に別のプログラムのダンプを渡すと通っていた。記録の `crate`
  （`main` を走らせたクレート）のダンプが無い時と、そのクレートの関数がダンプに無い時に警告する。ハーネスの
  記録を読む `record-tests.sh` は `--root-not-dumped` で外す。`cut` の数は、上限で切られた関数があれば
  「at least」を付ける。
- **`record-all.sh`**: 失敗の時、理由の書かれた `$out.coverage` も名指しする。
- **`prove.sh`**: `print` が同じコマンドを何度も出し、対象の `contracts` は出力が既にあると出さなかった（`full` は
  消してから走らせる）。各コマンドを 1 回ずつ、対象の `contracts` は必ず出すようにした。`--only` の例を
  証明器の名前の形（`run-impl-Run`）に。
- **`delta-stage1.sh`**: `front` の検査が、`delta.batches` が空だと何も見ずに通っていた。空なら失敗にし、
  awk は `FILENAME` でファイルを分ける。
- **この引き継ぎ書**: 13.4（`mir_paths` に足したファイルは 3 つ）、13.5（`taken.sh` の中身）、13.8（別の書き方の
  パスは、実行の前に古い出力を消すので、その入力を消してしまう）。

### 13.10 最終の確認と測定

最終のソース（`.rt` の最後の変更は 20:25 の `cli/src/places.rt`）から作った `rattle/build/dumppaths/rattle`
（sha256 が `54c0ec15cd33fca5` で始まる。`handover/full.sh` の 2 回目）で、確認を全部やり直した。走らせたのは
これだけ（`/tmp/w` は作業用の空のフォルダ。時間を測る 2 つは、ほかに何も走らせない時に。このバイナリは今は
`rattle/build/dumppaths-old/rattle` にあり、`rattle/build/dumppaths/rattle` は 15 の修正の後のものに置き換えた。
やり直すなら `R` を `$PWD/rattle/build/dumppaths-old/rattle` にする。下の `build/dumps-fin` はこのバイナリが
書いたもので、今の `rattle/build/dumppaths/rattle` は読まない）:

```sh
R=$PWD/rattle/build/dumppaths/rattle
RATTLE=$R bash rattle/compiler/mir/paths/tests/paths.sh /tmp/w/paths-test
RATTLE=$R bash rattle/compiler/mir/paths/tests/taken.sh /tmp/w/taken-test
(cd rattle && DUMPS=build/dumps-fin JOBS=3 ../handover/dump-all.sh "$R" compiler/cli/rattle)
(cd rattle && python3 ../handover/check_dump.py build/dumps-fin/*.json)   # rattle/ で走らせると at の行と列も見る
SEEDS="0 1" handover/record-all.sh "$R" /tmp/w/record-all
handover/record-tests.sh "$R" /tmp/w/rt-stack tests/runner/stack
handover/record-tests.sh "$R" /tmp/w/rt-headers tests/runner/headers
handover/dump-cost.sh "$R" rattle/build/dumps-fin 3 library/core library/std compiler/mir/paths:mir_paths \
    compiler/typeck compiler/interpreter compiler/driver
DUMPS=build/lib-old handover/dump-all.sh rattle/build/proofs/rattle library/std   # 旧（13.2）のライブラリ。13:46 に作ったものを使った
for p in calls decisions mixed; do   # 最終の測定は、同じ中身の scratchpad の写しで走らせた
  handover/overhead.sh handover/bench/$p.rt 5 /tmp/w/overhead-$p "$R" rattle/build/dumps-fin \
      rattle/build/proofs/rattle rattle/build/lib-old
done
```

| 確認 | 結果 |
|---|---|
| `tests/paths.sh` | 通る（37 秒） |
| `tests/taken.sh`（13.9 で強めた版） | 通る（57 秒） |
| 全 210 クレートのダンプ（`dump-all.sh`、`JOBS=3`。ステージ 0 と同時に走らせて 10 分） | 13.7 の数。`check_dump.py` のエラー 0 |
| テストプログラム（`record-all.sh`、`SEEDS="0 1"`） | 88 本が合格、失敗 0、不一致 0（seed ごとに、終了コード・結果・標準出力・標準エラーが記録の有無で同じ。通ったパスは、ダンプが列挙している関数ではすべて列挙にあり、回数の検算も合う。列挙の上限を超える `std` の関数 `OpenOptions::refusal`（864 パス）を通ったパスが 2 本のプログラムに 1 つずつあり、これは数だけ）。呼び出しは seed 0 で 25,837 回、seed 1 で 26,373 回、`cut` のある記録はどちらも 16 本。skip 33 は、単体でコンパイルできない 32 本と、どちらの実行も 2 分の制限で終わらない `orders/scalars`（インタプリタのステップ上限で止まるまで 280 秒ほど）。11 分 |
| `#[test]`（`record-tests.sh`） | `tests/runner/stack` の 4 テストと `tests/runner/headers` の 3 テスト（`#[should_panic]` と、io を使う `#[unconfined]` のテストを含む）が、`run_tests.sh` と同じ判定ですべて合格 |
| 参照フロントエンド（ステージ 0） | 最終のソースで受理（13.1） |
| 証明 | `mir_paths`（16:00）・`interpreter`（16:05）・`cli`（20:30）の `typing` が、どれも自分のクレートの最後のソースの変更より後。`cli` は `theorem --trial` の未証明ゴール 0 |

**`--dump-paths` の時間**（`dump-cost.sh`、`mir` ステップを交互に 3 回ずつ走らせた最小。CPU は user+sys 秒）:

| クレート | CPU | CPU（ダンプ付き） | 比 | 経過 | 経過（ダンプ付き） | 比 |
|---|---:|---:|---:|---:|---:|---:|
| `core` | 12.62 | 20.38 | 1.61 | 12.63 | 20.42 | 1.62 |
| `std` | 15.34 | 20.99 | 1.37 | 15.38 | 21.07 | 1.37 |
| `mir_paths` | 1.44 | 1.79 | 1.24 | 1.46 | 1.79 | 1.23 |
| `typeck` | 4.82 | 11.29 | 2.34 | 4.84 | 11.36 | 2.35 |
| `interpreter` | 2.43 | 4.52 | 1.86 | 2.43 | 4.53 | 1.86 |
| `driver` | 6.34 | 12.53 | 1.98 | 6.36 | 12.57 | 1.98 |

ふえた分はほぼ、判断のある項目を型付き本体まで検査し直す時間（13.7）。判断の多いコンパイラのクレートほど
比が大きい。位置を出す前の版（ダンプだけ）は `core` で 1.03 倍だった。オプションを付けなければ何も変わらない。
（この表は 15 の修正の前のもの。15.4 で同じ時刻に交互に測ると、比は旧の 1.26〜2.11 倍に対して、直した後は
1.20〜1.96 倍で、増分の 14〜26% が、位置を求めるたびにテキストや展開の一覧を端から見ていた分だった。その日は
ダンプなしの時間がこの表より 10〜22% 長かったので、この表の比と直した後の比を直接比べないこと。）

**記録の時間**（`overhead.sh`、3 つの構成を交互に 5 回ずつ走らせた CPU 時間の中央値。旧は記録を入れる前の
コンパイラ `rattle/build/proofs/rattle`）:

| プログラム（`handover/bench/`） | 旧 | 新・記録なし | 新 / 旧 | 新・記録あり | 記録あり / なし | 記録の呼び出し |
|---|---:|---:|---:|---:|---:|---:|
| `calls.rt`（`fib(24)`。呼び出しが多い） | 4.21 | 4.26 | 1.012 | 4.94 | 1.160 | 225,074 |
| `decisions.rt`（コラッツの歩数。判断だけの密なループ） | 3.01 | 3.01 | 1.000 | 3.75 | 1.246 | 3,000 |
| `mixed.rt`（ソートと `HashMap`） | 9.53 | 9.44 | 0.991 | 10.56 | 1.119 | 218,545 |

記録ありは記録なしの 1.12〜1.25 倍。記録なしの `interpret` は、記録を入れる前と 0.99〜1.01 倍で、差は
誤差の範囲（各回のばらつきのほうが大きい）。どのプログラムも、記録の有無で結果と標準出力が同じ
（`overhead.sh` が `cmp` で確かめる）。

**上の 2 つの表は、最適化なしのビルドでの値である（16 節）。** `-O3` で測り直した表は 16.3 にあり、ダンプの比は
1.3〜1.8 倍、記録ありは記録なしの 1.2〜1.6 倍、記録なしは上流の 1.02〜1.07 倍。

### 13.11 上流（anthropics/rattle）への PR の用意

- **上流の状況（2026-12-19 に確認）**: `anthropics/rattle` の README の 3 行目は "Research preview. Not
  maintained and not accepting contributions."。`main` は `3237c1496 Initial release` のままで、PR は 113 件
  あるが、マージされたものは無い。CONTRIBUTING も PR のテンプレートも無い。出しても取り込まれる見込みは低いが、
  いつでも出せるように用意してある。
- **PR 用のブランチ `claude/dumppaths-upstream`**: 上流の `main` の上に 1 コミットだけ。木は `claude/dumppaths`
  から `HANDOVER.md` と `handover/` を除いたもの（変わるのは `rattle/` の中だけ）。作業の途中のコミット
  （コンパイルしていない版など）は含めない。`handover/upstream.sh` が作る:

  ```sh
  handover/upstream.sh                                            # claude/dumppaths から作る（main の上に 1 コミット）
  git push -u origin claude/dumppaths-upstream                    # 初回
  # claude/dumppaths を進めて作り直した時。このクローンは main しか追っていないので、期待値を書く
  git ls-remote origin refs/heads/claude/dumppaths-upstream       # fork の今のコミット。前に push したものか確かめる
  git push --force-with-lease=claude/dumppaths-upstream:<そのハッシュ> origin claude/dumppaths-upstream
  ```

  スクリプトは、`rattle/` の外に `main` との違いがあれば失敗し、木もメッセージも前と同じなら何もしない
  （`upstream-commit.txt` だけを変えた時も作り直す）。作業ツリーと index には触らず、push もしない。木も
  コミットのメッセージ（`handover/upstream-commit.txt`）も、`claude/dumppaths` にコミットされたものを読む。
  作業ツリーの変更は入らないので、先にコミットしてから走らせる。
- **PR の題と本文**: 題は `handover/upstream-commit.txt` の 1 行目、本文は `handover/upstream-pr.md`（英語。
  何を足したか、仕組み、テスト、Bazel 無しで確かめたことと確かめていないこと、コスト、限界）。出す時は:

  ```sh
  gh pr create --repo anthropics/rattle --base main --head shogochiai:claude/dumppaths-upstream \
      --title "$(head -n 1 handover/upstream-commit.txt)" --body-file handover/upstream-pr.md
  ```

  またはブラウザで https://github.com/anthropics/rattle/compare/main...shogochiai:claude/dumppaths-upstream
  を開いて "Create pull request"（題と本文は上の 2 つのファイルから貼る）。push した時に GitHub が出す
  `pull/new/claude/dumppaths-upstream` のリンクは fork 自身の `main` への PR になるので使わない。
- **出す前に見直すこと**: `claude/dumppaths` をさらに進めたら、本文の数値（13.10 と 15 の最終値）と
  「確かめたこと」が今も正しいか。本文の費用の節（What it costs）は、第 5 期に `-O3` で測り直した値（16.3）に
  書き直した。記録を使わない `interpret` が上流より 2〜7% 遅いことも、そこに書いてある（9 節の 8 で直したら書き直す）。新しいファイルには著作権行が無い（上流のファイルには
  `Copyright 2026 Anthropic PBC` がある。本文に書いた）。Bazel では回していない（本文に書いた）。
  `rattle/compiler/mir/paths/README.md` と本文の「検査し直すのは、判断を持つ項目と、それが中に書かれている
  項目だけ」は、もう 1 種類を書いていない: リンクされた項目の本体を与える項目（`defines()` がある項目）は、
  判断が無くても検査し直す（`places::of_unit`。数は少ない）。次にブランチを作り直す時に、文を直す。

## 14. 第 3 期: テストでのパスカバレッジ（examples、コンパイラ自身、スレッド）

利用者の問いは 3 つ。

1. examples のテストで、パスカバレッジを使ったテストができることを示す。
2. コンパイラ（Rattle 製）を、テストとパスカバレッジで改善する別の PR を出すべきか。
3. スレッドセーフなプログラムの例とそのテストで、パスカバレッジが本当に取れるか。

詳しい結果は **`handover/coverage/README.md`**。ここには要点と、木に入れたものを書く。

その README、この節、paths の README と PR の本文は、別のエージェントがデータとコンパイラに照らして確かめ、
その指摘をさらに別のエージェントが反証しようとした。指摘は 30 件（テストの数字 8、paths 7、スレッド 15）で、
どれも確かめられたので、直した。

### 14.1 道具（handover/）

- `cover.sh`: main を持つテストのプログラムを、その下のクレートごとダンプ付きで作り、インタプリタで記録して、
  分母にしたクレートのカバレッジを出す。依存は `deps.py` が BUILD.bazel を Python の文法で読んで出す（変数、
  alias、select の既定の枝もたどる）。`INTERPRET_OPTIONS` で interpret にオプションを渡す。
- `seeds.sh` / `seeds.py`: `cover.sh` を seed 0〜N-1 で回し、seed ごとの数と、main が 0 を返した seed を足した
  数を出す。アームごとに、何個の seed が通ったかも出す。
- `record-tests.sh`: 合格したテストの記録だけを数えるように直した（レビューの指摘。`FAILED_TOO=1` で落ちた
  ものも数える）。`INTERPRET_OPTIONS` も渡せるようにした。時間切れのテストはもともと記録を残さない。
- 最後のコードレビューで見つかったバグも直した。seeds.sh は、ビルドに失敗した seed に前の実行の記録を写して
  いた。落ちた seed も足していた。INTERPRET_OPTIONS の `--seed` に負けていた。cover.sh は `deps = DEPS` の
  ような依存を読めなかった。record-tests.sh は、ソースを直しても WORK の古い MIR で走らせていた。
  どれも試験用のクレートで、直ったことを確かめた。表の数は、どれにもよらない。

### 14.2 結果の要点

- **examples**。カバレッジを見ながらエージェントにテストを書かせ、別のエージェントに確かめさせた。
  - exprc: アーム 1/71 → 69/71。
  - zlib: inflate のアーム 51/181 → 179/181、参照の復号器 format のアーム 0/175 → 173/175。
  - 残ったアームとパスは、exprc の 2 アームとそのパス（約 9.5 TiB 以上のコードを要する）を除き、どれも
    通りえないと確かめた。期待値は手計算、GNU as、Python の zlib で確かめた。
  - テストのプログラムは `handover/coverage/exprc_cases` と `inflate_cases`。
- **コンパイラ自身**。8 クレートの今のテストのカバレッジを測った（アーム 8.9%〜74.1%）。
  - encoding のパイロットでは、テストを 13 → 64 本に足して、アームが 46% → 94% になった
    （`handover/coverage/encoding-tests.patch`）。
  - doc とコードの食い違いが 2 つ見つかった。`Keys::finds_all` は u64::MAX を含むと false を返す。今の
    呼び出し元は速い道を飛ばすだけで、表に出る影響は無い（はじめは「resolve が IdCollision でライブラリを
    拒む」と書いたが、誤りだった。README 3.3）。`stored_checksum` はバイト順が doc に無い。
  - 上流は "not accepting contributions"（2026-12-20 の時点で PR 117 本、マージ 0）。なので PR にせず、
    このフォークに置き、finds_all だけを短い issue で知らせる。文面は `handover/coverage/finds-all-issue.md`。
    このセッションには上流に書く権限が無い（同じ名前の fork が付いているので、上流を足せない）ので、利用者が
    自分のアカウントで出す。同じ報告が無いことは、公開の issue 検索で確かめた。
- **スレッド**。インタプリタのスケジューラは seed で決まる（同じビルドなら、同じ seed で同じ実行になる。
  コードを変えると、同じ seed でもスケジュールが変わる）。
  - chunks（fork-join、証明済み）自身は、20 seed のどれでも同じアームを通る。アロケータの heap では、6 本の
    アームが一部の seed でだけ通った（ほかのスレッドを待つ側など）。
  - コンパイラの `Row::take` の競合の側は、2 スレッドのテストで 8 seed のどれでも通った。swap を
    check-then-act に壊した版は 5 seed のすべてで落ちた。
  - 新しく書いた例 tally（`handover/coverage/tally`、契約と証明の無い安全な Rattle）は、30 seed で通りうる
    アームとパスを全部通した。壊した版 2 つも、30 seed のすべてで捕まえた。検証役が 30 seed の記録をバイト
    単位で再現した。
  - ただし、カバレッジが 100% でもバグが無いとは言えない。SeqCst の対照の公開の順序のバグは、全部のアームを
    通した seed でも出ないことがあった。キューの上限を 1 つずらした版と LIFO にした版は、テストが見ていない
    ので、カバレッジも同じまま 30 seed のすべてで通った。カバレッジは、壊した版で検査を確かめることと組にする。

### 14.3 木に入れたもの（PR のブランチにも入る）

- `rattle/compiler/mir/paths/README.md` を 5 点直した。
  - `"drop"` の判断の説明。どこかのドロップで値があるかどうか決まらない（動かすか、入れない道がある）
    関数では、ドロップのすべてで検査される。なので、どの道でも入れてあり、まだ動かしていない場所の片方の腕は
    通らない（tally と zlib の format で見つかった）。
  - 印の付かない通らないアームに、範囲パターンの下限（`0..=1` を u8 に）を足した。
  - 定数の関数が、どの実行からも呼ばれないことがある（ビットを求めたスカラーの定数。呼び出しやループで
    作ったものも）と書いた。値を static に置く定数（trait の定数、ループや呼び出しで作ったものの多く、要素が
    8 個より多い配列）の関数は読むだけで、ほかの定数は使うたびに本体を走らせる。trait の impl の定数は関数を
    持たない。
  - 数が u64::MAX で止まるのは `paths` だけでなく `ends` と合計もだ、と表の下に書いた。
  - 変種の無い enum の、derive したメソッドは、`Unreachable` の文ではなく、腕が残らない判断で終わる。
- `rattle/compiler/mir/paths/tests/` に `ends.rt`/`ends.json` と `exact.rt`/`exact.json` を足し、`paths.sh` と
  `BUILD.bazel` に入れた。レビューの「期待値に abort/unreachable/fault と飽和が無い」への対処。
  - ends.rt: `"unreachable"` で終わるパス（`Unreachable` の文と、腕が残らない判断の 2 通り）、`"abort"` で
    終わるパス（公開の `core::operations::heap_overflow`）、パスが 2^64 本で数が u64::MAX で止まる関数。
    上限を最大にしてダンプするので、止まった数が上限によらず一覧にならないことも確かめる。
  - exact.rt: パスが 2^63 本（数は正確）の関数。
  - fault はコンパイラが書かないので、テストに無い理由を `paths.sh` に書いた。
- `handover/upstream-pr.md`: 上の 2 つに合わせて本文を直した。

### 14.4 別のレビュー（利用者が渡したもの）への対応

- 正しい指摘で対処したもの。
  - 落ちたテストの記録を分子に入れていた（14.1）。
  - テストの期待値に終わり方と飽和が無い（14.3）。
- 今後の候補。
  - ダンプと記録が同じ MIR から出たことを確かめていなかった（19 節で `mir_hash` を両方に書いた）。
  - 関数を分けるとパスの数が動く。品質の目安にはアームの数を使う、と README に書いた。
- 誤りか古いもの。
  - `#[test]` を記録できない → record-tests.sh で記録できる。
  - シンボリックリンクが壊れる → unlink はリンクだけを消す。
  - `proves_on_build = False` → 上流の慣習（非テストの 239 個中 204 個）。
  - パス番号の桁あふれ → パスは選択の列で表すので、番号は無い（第 6 期に番号を付けた。数が `u64::MAX` で頭打ちの
    関数には付けない。17 節）。
  - PR を分けるべき → 上流が受け付けていない。

## 15. 第 4 期: 大きなクレートでの `--dump-paths` の時間

利用者が渡した外部の計測（別の機械。生成した 1 ファイルのクレート）では、3000 関数・パス 17,489 本のクレートで、
`mir` ステップに `--dump-paths` を付けた分が約 553 秒だった（ダンプなしの `mir` は 8.9 秒）。パスの数に対する
局所指数は 1.91。原因は、位置（`path:line:column`）を 1 つ求めるたびに、テキストや展開の一覧を端から見ていた
こと。一覧と行の切れ目の表を 1 回だけ作って引くように直した。ダンプの中身は変わらない。ここでの 3000 関数の
`mir` ステップ（ダンプ付き）は 325 秒から 12 秒になった。

（この節の秒は、どれも最適化なしのビルドでの値。`-O3` では、3000 関数の `mir` ステップはダンプ付きで 0.28 秒。16.3）

### 15.1 再現と原因

- 同じ生成器で、関数が 300・1000・3000 個のクレートを作った（どれも 1 ファイルで、206 KB・693 KB・2.09 MB。
  生成器はこのリポジトリに入れていない）。13.10 の `rattle`（sha256 が `54c0ec15` で始まる）の `mir` ステップ
  （1 スレッド）では、ダンプ付きの増分が 3.6 秒・38 秒・320 秒だった（15.4 の表）。パスの数に対する局所指数は
  1.95 と 1.93 で、報告と同じ形。
- 1000 関数のダンプの途中で、gdb で全スレッドのスタックを 8 回取った。作業スレッドは 8 回とも
  `SourceFile::line` の中にいた（`before` の改行を数える `filter(..).count()`）。
- 原因は `compiler/cli/src/places.rt` の、位置を 1 つ求める所（`Here::outside` と `Here::source`）にあった次の
  3 つ。どれも位置ごとにかかる時間で、位置の数（判断と関数の頭）はクレートの大きさに比例するので、全体では
  それぞれの長さや数と、クレートの大きさの積になる。
  1. 行: `render::place` が `SourceFile::line` を呼び、ファイルの先頭からその位置までの改行を毎回数えていた。
     1 ファイルのクレートでは、ファイルの大きさの 2 乗。上の時間はほぼこれ。
  2. 列: `SourceFile::column` が、その位置から行の頭まで戻って文字を数えていた。1 行に書いたクレートでは、
     行の長さの 2 乗。改行の少ない生成コードで効く（101 KB の 1 行に書いた 1500 関数で 14 秒余り。15.4）。
  3. 展開とモジュール: `Here::outside` が `Session::expansions` を終わりから全部見て、最後に `Session::modules`
     を頭から見ていた。`Here::source` も、モジュールと展開を頭から見ていた。展開は、本体の外のマクロ呼び出し
     （項目を書くマクロや、`#[derive(Debug)]` のようにマクロで書かれた derive）と、本体から外に出した項目
     （関数の中の `use` など）の分だけある。展開やモジュールの数と、位置の数の積になる（2000 関数と、本体の
     外の 8000 個のマクロ呼び出しで 2.6 秒。15.4）。
- コンパイラ自身のクレートは小さなファイルに分かれ、行も短く、本体の外のマクロ呼び出しも多くないので、
  効き方は小さかった（15.4）。

### 15.2 直し方

変えたのは `compiler/cli/src/places.rt` だけ（+101 行、−32 行）。`of_unit` の初めに `Files` を 1 回だけ作り、
項目ごとの検査（`Pool::map` の中）はそれを読むだけにした。

- `Files::of` は、各モジュールの id と `Session::modules` での位置の組と、各展開の id と `Session::expansions`
  での位置の組を、それぞれ並べてソートする。各モジュールのテキストからは `resolve::Breaks`（改行と、UTF-8 の
  続きのバイトの位置。ドライバが panic の位置（`core::panicking::Location`）と、本体の `line!`・`column!` の
  答えを作るのに使うもの。`driver/src/passes/locations.rt`）を作る。
- 行と列は `Breaks::line_and_column`（二分探索）で求める。`SourceFile::line` と `column` と同じ数になる。
  スパンの始まりがファイルの外なら、どちらもファイルの終わりとして数える（`min(start, len)`）。`\r` は
  どちらも特別に扱わない。列は行の頭から数えた文字の数で、UTF-8 の続きのバイト（0x80〜0xBF）を数えない
  ところも `count_characters` と同じ。
- 展開は `Files::expansion_before(id, end)` で引く。ソートした組の二分探索で、`end` より前にあってその id を
  持つ最後の展開を返す。今までのループ（終わりから見て、id の合った展開で外へ移し、その親の id でさらに前を
  見ていく）と、同じ展開を同じ順にたどる。ドライバの `AllLines::expansion_before` と同じやり方。
- `Here::source` は、その id の最初のモジュール、無ければその id の最初の展開を返す（`first_of`）。頭から
  見ていく今までのループと同じものを返す。
- `Files::place` は、その位置の `Breaks` が無い時だけ `render::place` に戻る（同じ `Session` から作るので、
  無いことは無いはず）。モジュールが見つからない時は、今までと同じく位置を付けない。

先に、行だけを表にする版（1 版目。`\n` の位置の並びを二分探索する）を作って確かめた。レビューが列と展開の
2 つを見つけたので、今の版（2 版目）にした。1 版目のバイナリの sha256 は `88c6791d` で始まる（15.4 の表の
「1 版目」）。

### 15.3 確かめたこと

最終のソース（`claude/dumppaths` のコミット `f064e06b9`。その木から `bootstrap/steps.sh` の `hash_compiler` で
求めたソースのハッシュ `2309ef741cbc91ad` は、バイナリに書かれたものと同じ）から `handover/full.sh` で作った
`rattle/build/dumppaths/rattle`（sha256 が `213e88d1` で始まる）で、下の確認をした。「`a42a06dd` で」と
書いたものは、`places.rt` の頭のコメントを直す前のソースから作ったバイナリ（2 版目。コードは同じ）でだけ
確かめた。

```sh
R=$PWD/rattle/build/dumppaths/rattle
RATTLE=$R bash rattle/compiler/mir/paths/tests/paths.sh /tmp/w/paths-test
RATTLE=$R bash rattle/compiler/mir/paths/tests/taken.sh /tmp/w/taken-test
(cd rattle && DUMPS=build/dumps-new3 JOBS=3 ../handover/dump-all.sh "$R" compiler/cli/rattle)
for f in rattle/build/dumps-fin/*.json; do cmp -s "$f" "rattle/build/dumps-new3/${f##*/}" || echo "${f##*/}"; done
P=$PWD/rattle/build/proofs
rm -f $P/cli.interface $P/cli.codegen-interface   # full はこの 2 つを消さないので、古いソースのものが残る
handover/prove.sh $P/rattle $P backend compiler/cli trial
handover/prove.sh $P/rattle $P backend compiler/cli full
```

| 確認 | 結果 |
|---|---|
| 生成したクレート 3 つのダンプ | 旧とバイト単位で同じ（`a42a06dd` でそれぞれ 3 回、3000 関数は 4 スレッドでも。`213e88d1` で 300 と 1000 関数を 1 回、3000 関数を 6 回）。MIR は、1 行目に書かれる、書いたコンパイラのソースのハッシュ（16 文字。`cli/src/header.rt`）のほかは同じで、ダンプの有無やスレッドの数、2 つのバイナリでも変わらない |
| 形を変えた 7 つのクレート（15.4 の表。`a42a06dd` で） | 1 版目と 2 版目のダンプがバイト単位で同じ。旧を走らせた 5 つは旧とも同じ |
| レビューが作った端の場合（CRLF と LF の混じったモジュール 21 個、最後に改行の無いファイル、多バイト文字、タブ、マクロ、`#[path]` のモジュール。4 スレッドでも。`a42a06dd` で） | 旧とバイト単位で同じ |
| 全 210 クレートのダンプ（`dump-all.sh`） | 209 は 13.10 の `build/dumps-fin` とバイト単位で同じ。`check_dump.py` のエラー 0。違う `cli` は、足した 9 関数（`Files` の `of`・`module`・`expansion`・`expansion_before` とその閉包・`place`・`drop`、`first_of` とその閉包）と、書き直した `Here::source` と `Here::outside` と、行がずれた位置だけ（ほかの 309 関数は、位置の行と列を伏せると同じ）。`a42a06dd` のダンプ（`build/dumps-new2`）とは、`cli` の `places.rt` の位置（96 個。どれも 18 行目から後）が 1 行ずつ下にずれたほかは同じ。MIR は、1 行目と、ソースのハッシュを中に持つ `compiler_source` のほかは、`a42a06dd` のものと同じ |
| `tests/paths.sh`・`tests/taken.sh` | 通る（`a42a06dd` で 44 秒・75 秒。`213e88d1` でも通る） |
| 証明 | 最終のソースで、`cli` の `theorem --trial` の未証明ゴール 0、`full` で `cli.typing` まで通る（コメントを直す前のソースでは 62 秒・105 秒）。`Allows.antt` も契約も変えていない（新しい関数はモジュールの既定のまま） |
| 参照フロントエンド（ステージ 0） | 最終のソースを受理する。`JOBS=3 delta-stage1.sh redo` → `front`（34 分）で、最初に変わった `mir_paths` から後ろの 7 クレートと `compiler_source` の 237 バッチを MIR まで通し、スキップ 0（ログの 146 個の skipped は、どれも変えていないクレートのもので、素の木と同じ）。コメントを直す前のソースでも同じく通った |

15.4 の時間は `a42a06dd` で測った。3000 関数の `mir` ステップを `a42a06dd` と `213e88d1` で交互に 3 回ずつ
走らせると、ダンプ付きが 10.83 秒と 10.80 秒、ダンプなしが 4.88 秒と 4.93 秒（最小）で、速さは変わらない（この
時刻は、15.4 の表を測った時より 1 割ほど速かった）。生成したクレートのダンプは、この 6 回もすべて旧と同じ。

旧のバイナリ（`54c0ec15`）は `rattle/build/dumppaths-old/rattle` に残した（git の外）。`rattle/build/dumppaths/rattle`
は最終の `213e88d1` に置き換わった。`build/dumps-fin` のインターフェースと MIR は旧が書いたもので、今の
`rattle/build/dumppaths/rattle` は読まない（13.2）。組になるのは `build/dumps-new3`（`build/dumps-new2` は
`a42a06dd` と組）。`handover/cover.sh`・`seeds.sh` の例と `handover/coverage/README.md` の
`LIBRARY=rattle/build/dumps-fin` は、`dumps-new3` にするか、旧のバイナリと組にする（その README の数は旧で
測ったもの）。

### 15.4 時間

生成したクレート（`mir` ステップ、1 スレッド、経過秒。新は 2 版目の 3 回の最小。旧は 2〜3 回の最小で、別の時刻）:

| 関数 | 判断 | パス | 旧 なし | 旧 ダンプ付き | 新 なし | 新 ダンプ付き | 旧の増分 | 新の増分 |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 300 | 1,284 | 1,739 | 1.58 | 5.20 | 1.71 | 2.46 | 3.62 | 0.75 |
| 1000 | 4,316 | 5,821 | 2.60 | 40.64 | 2.74 | 5.00 | 38.04 | 2.26 |
| 3000 | 12,984 | 17,489 | 5.14 | 324.66 | 5.60 | 12.34 | 319.52 | 6.74 |

新の増分の局所指数（パスの数に対して）は 0.91 と 0.99 で、ほぼ比例になった。3000 関数では、ダンプ付きが旧の
1/26、増分が 1/47。`--threads 4` なら、3000 関数のダンプ付きは 5.44 秒（なしは 2.93 秒）。同じ時刻に 1 版目と
2 版目を交互に 3 回ずつ走らせると、3000 関数のダンプ付きは 1 版目が 12.75 秒、2 版目が 12.30 秒（最小）で、
2 版目は遅くなっていない。

形を変えたクレート（`mir` ステップ、1 スレッド、経過秒、1 回ずつ。「なし」は 2 版目のダンプなし。作った
スクリプトはこのリポジトリに入れていない）:

| クレート | なし | 旧 | 1 版目 | 2 版目 |
|---|---:|---:|---:|---:|
| 1500 関数を 1 行に（101 KB） | 1.89 | 21.26 | 17.79 | 3.35 |
| 3000 関数を 1 行に（205 KB） | 2.31 | 74.59 | 67.34 | 5.37 |
| 同じ 3000 関数を 1 行に 1 つ（205 KB） | 2.25 | 18.06 | 5.10 | 5.01 |
| 2000 関数と、本体の外のマクロ呼び出し 8000 個（519 KB） | 4.66 | 44.75 | 9.54 | 6.91 |
| 4000 関数を 300 のモジュールのファイルに（806 KB） | 3.67 | 9.69 | 9.14 | 8.85 |
| 4000 関数、どれも本体に `use` がある（898 KB） | 4.57 | | 12.52 | 10.34 |
| 4000 関数（802 KB） | 3.85 | | 8.82 | 9.34 |

1 行のクレートは、1 版目では行の長さの 2 乗のまま（関数を 2 倍にして増分が 4.1 倍）で、2 版目で比例になった
（2.1 倍）。マクロ呼び出しや外に出した項目の多いクレートでは、1 版目と 2 版目の差が展開を見る分（2〜3 秒）。
モジュールに分けたクレートでは、旧も 1 版目・2 版目とあまり変わらなかった（9.69 秒と 8.85 秒）。最後の 2 行は
旧を走らせていない（1 ファイルの大きなクレートで、上の表と同じ形）。

コンパイラ自身のクレート（このリポジトリに入れていないスクリプトで。`--dump-paths` 付きの `mir` ステップを
旧（A）と 2 版目（B）で、ダンプなしを 2 版目（N）で、N A B B A N A B N の順に走らせた CPU 秒の最小。
インターフェースはそれぞれのコンパイラが書いた `build/dumps-fin` と `build/dumps-new2`）:

| クレート | 旧 | 2 版目 | なし | 2 版目 / なし | 旧 / なし | 2 版目 / 旧 |
|---|---:|---:|---:|---:|---:|---:|
| `core` | 23.49 | 21.91 | 15.37 | 1.43 | 1.53 | −6.7% |
| `std` | 24.15 | 22.28 | 16.93 | 1.32 | 1.43 | −7.7% |
| `mir_paths` | 2.10 | 2.01 | 1.67 | 1.20 | 1.26 | −4.3% |
| `typeck` | 11.97 | 11.11 | 5.67 | 1.96 | 2.11 | −7.2% |
| `interpreter` | 5.16 | 4.72 | 2.86 | 1.65 | 1.80 | −8.5% |
| `driver` | 12.89 | 12.10 | 7.12 | 1.70 | 1.81 | −6.1% |

ダンプ付き / なしの比は、2 版目で 1.20〜1.96 倍、旧で 1.26〜2.11 倍。増分（ダンプ付き − なし）のうち、位置を
求めるたびに端から見ていた分は 14〜26%（`typeck` と `driver` が最も小さく、`std` が最も大きい）。ただしこの
機械は揺れる。同じバイナリのダンプなしの時間が、測った時刻で 2 割余り違ったこともある（旧の 1000 関数で 3.31 秒と
2.60 秒）。この表のダンプなしの時間も、13.10 の表（12 月 19 日）より 10〜22% 長い。なので比べるのは、同じ時刻に
交互に走らせたものどうしにした。

### 15.5 残る費用

- 残る増分のほとんどは、判断のある項目を型付き本体まで検査し直す時間（13.7）。1 版目（`88c6791d`）で取った
  gdb の見本（3000 関数で 15 回、`typeck` で 9 回）では、24 回のうち 20 回は型検査・借用検査・elaborate の
  関数か、`Vec` やスライスや id の小さな関数、3 回はダンプ自身（`mir_paths` の `run` と `json`。うち 1 回は
  `Run::pass` から呼ばれた `rattle_copy`）、1 回は `core::mem::replace` から呼ばれた `rattle_copy`（その先は
  たどれない）にいた。列や展開を見る所にいた見本は無いので、2 版目にもあてはまる。このバイナリはフレーム
  ポインタを持たないので、たいていは呼び出し元をたどれず、内訳は測っていない（valgrind は、このバイナリを
  `_overflow` の SIGTRAP で止めてしまうので使えない）。
- `mir` ステップの `--threads` の既定は 1。検査し直しは `Pool::map` で並ぶので、スレッドを渡せば短くなる
  （上の 4 スレッドの数）。外部の計測で、列挙の時間がスレッドの数で変わらなかったのは、`mir` に `--threads` を
  渡していなかったため。
- 位置ごとに、`out_of` がその展開や本体のマクロ呼び出しを全部見て（`Origins::macros`）、`Origins::trace` が
  スパンの長さに比例する時間で元をたどる（レビューの測定）。なので、1 つの項目や本体の中のマクロ呼び出しの
  数の 2 乗になる形が残っている。1 つのマクロ呼び出しが書いた長い `else if` の鎖（1000 個の判断で 3.4 秒。
  同じものを直接書けば 0.13 秒）、1 つの関数の中の 8000 個の `assert!`（3.8 秒）、項目を書くマクロ呼び出しを
  1 つのマクロ呼び出しの中に並べたもの（`all! { one!(f0); one!(f1); … }`。展開は 1 つで、その中の呼び出しを
  位置ごとに全部見る）。旧も同じで、ふつうのコードでは小さいので、手を付けていない。
- 証明のステップにも、位置の行をファイルの頭から数える所がある（`proof-terms` の `Written::line_below` と、
  `prover` の `lines_of`）。3000 関数のクレートの `theorem` ステップ（1 スレッド）の途中で gdb の見本を 30 回
  取ったが、作業スレッドがそこにいたことは無く（30 回で 25 種類の関数にばらけた）、このクレートでは効いていない。
- 報告の 3000 関数の内訳（1 スレッドで prove 約 10 分、列挙約 9 分、記録約 35 分）のうち、この修正で変わるのは
  列挙（報告の言い方で、ダンプ付きの `mir` ステップ全体。561 秒）だけ。報告の機械は、旧のダンプなしの `mir` が
  ここの 1.7 倍かかる（8.9 秒と 5.14 秒）ので、列挙は約 9 分から約 20 秒になる見込み（1 スレッド）。合計は
  約 54 分から約 45 分。残る記録の時間のほとんどはインタプリタの実行で、記録そのものの分は約 7%（報告の数）。
  （その後、渡していたバイナリが最適化なしだったと分かった。`-O3` にすれば、記録は約 35 分から 1 分足らず、合計は
  約 54 分から 4 分ほどになる見込み。16 節）

## 16. 第 5 期: ビルドの最適化の段階（ここまでのバイナリは最適化なしだった）

利用者の「インタプリタの 35 分にもチューニングの余地はあるか」（14 節の後の報告で、3000 関数のクレートの記録が
2,124 秒）を調べて分かった（2026-12-21）。

**`handover/full.sh` の `rattle/build/dumppaths/rattle` は、`rattle/bootstrap.sh` のステージ 2 に当たる、最適化なし
（`--baseline`）のビルドである。同じソースを `-O3`（上流が使う `build/rattle`、ステージ 5 の段階）にしたものより、
`mir` と `interpret` で 20〜50 倍、証明で 3〜4 倍遅い。** 13〜15 節の時間と、利用者に渡した 2 つのバイナリ（sha256 が
`54c0ec15` と `213e88d1` で始まるもの）での時間は、全部この最適化なしのビルドのものである（12 節の時間はステージ 1 の
コンパイラのもので、これも遅い）。ダンプ、記録、証明の出力は、ビルドの段階に依らない（16.2）。変わるのは速さと、
費用の比である（16.3）。

### 16.1 段階と作り方

| `bootstrap.sh` の段階 | ここでの場所 | sha256 の頭 | バイト |
|---|---|---|---:|
| 2: 最適化なし（`--baseline`。共有する汎用コードで、遅い） | `rattle/build/dumppaths/rattle`（13.2 の `full.sh`） | `213e88d1` | 133,994,144 |
| 3: dev ビルド（特殊化、小さい関数のインライン化、レジスタ割り付け） | `rattle/build/opt-dev/rattle` | `cc37eef6` | 108,944,304 |
| 4・5: `-O3`（全部のパス。`compiler/cli/rattle/profile.txt` を使う） | `rattle/build/opt-o3/rattle` | `718ca787` | 112,081,184 |

```sh
handover/optimize.sh rattle/build/dumppaths/rattle build/opt-dev                                              # ステージ 3
handover/optimize.sh rattle/build/opt-dev/rattle build/opt-o3 -O3 --profile compiler/cli/rattle/profile.txt   # ステージ 4
handover/optimize.sh rattle/build/opt-o3/rattle build/opt-o3b -O3 --profile compiler/cli/rattle/profile.txt   # ステージ 5
cmp rattle/build/opt-o3/rattle rattle/build/opt-o3b/rattle                                                    # 同じになる
```

- `handover/optimize.sh COMPILER FOLDER [OBJECT-OPTION...]` は、`bootstrap/steps.sh` の `optimize` と `link` に当たる。
  全クレートの `interface`、`codegen-interface`、`bodies` を書き、`object`（オプションなしで dev、`-O3 --profile …` で
  O3）にして、`full.sh` が作ったイメージとリンクする。Bazel もネットワークも要らない。
- 4 コア・16 GB で足りる。1 ステップの最大 RSS は 0.4 GiB（リンクと、`-O3` の `proof_terms`）。`JOBS`（既定 3）が
  同時に走らせる数。
- 時間（`JOBS=3`。上の 3 つのコマンドに当たるビルドを、別のフォルダで 1 回ずつ走らせた）: 最適化なし → dev が 13 分 9 秒
  （うちインターフェースの段が 7 分 20 秒。この段は、クレートを依存の順に 1 つずつ進める）、dev → `-O3` が
  6 分 20 秒、`-O3` → `-O3` が 4 分 8 秒。できた 3 つの sha256 は表のとおり（`cc37eef6`、`718ca787`、`718ca787`）。
  この 3 つは、スクリプトにフォルダの確かめ（下）を 1 つ足す前の版で走らせた。足した後の版でも、`-O3` → `-O3` を
  1 回通した（4 分 2 秒、`718ca787`。bodies とオブジェクトの 420 個と、インターフェースの 420 個も同じ）。
- FOLDER は、1 つのコンパイラ・1 組のオプション・1 つのソースのためのもの（`FOLDER/made-with` に書いて、違えば断る。
  `made-with` が無くて空でないフォルダも断る）。できている出力は飛ばすので、止まったら同じコマンドで続きから走る。
  各ステップの秒数・最大 RSS・終了コードは `FOLDER/times.tsv`。ソースを直した後は、`full.sh` を通してから（通して
  いないと断る。生成されるソースのハッシュが古いため）、新しいフォルダに作るか、前のフォルダを消してから作る。
- **この機械の `rattle/build/opt-dev` と `rattle/build/opt-o3` は、スクリプトの前の版で作ったもので、`made-with` も
  インターフェースのファイルも無い。** なので、上のコマンドをこの機械でそのまま走らせると断られる。バイナリと
  bodies・オブジェクトは、今の版が作るものと同じである（上の「時間」の 3 つのビルドで比べた）。
- 3 つは同じソースから作るので、ソースハッシュ（`2309ef741cbc91ad`）が同じで、互いの書いたファイル（`.interface`、
  `.mir`、`.contracts` など）を読める（13.2 の注意は、ソースを変えた時の話）。
- **`bootstrap.sh` との違い**（レビューで、代役のコンパイラに引数を記録させて突き合わせた）:
  - コンパイルのコマンド（1 段階で 840 個）は、フォルダのパス（入力にも出力にも出る）と、出力を `.part` に書いてから
    名前を変える所を除いて、引数まで同じ。
  - 同時に走らせる数を絞る。`$RUN_UNDER`（未証明のコンパイラを入れるサンドボックス）は使わない。
  - できている出力は飛ばす（`bootstrap.sh` は毎回消してから作る）。`ANTT_CACHE_DIR` は設定しない。各ステップの
    標準入力は `/dev/null` で、GNU time があればその下で走る。レビューで比べた出力は、どれも変わらなかった。
  - リンクに渡すオブジェクトが、クレートの依存順（`full.sh` と同じ）。`bootstrap.sh` は名前順（`FOLDER/*.object`）で、
    **順が違うとバイナリのバイトが変わる**（中の関数の並びが変わる。オブジェクトは同じ）。なので、ここのバイナリは
    `bootstrap.sh` のものとバイト単位では比べられない。比べる時は `LINK_ORDER=name` を付ける（リンクだけやり直す）。
    名前順の sha256 は、`-O3` が `b817f7df…`、dev が `6884eed0…`、最適化なしが `4aab125e…`（`-O3` の値は、レビューで
    `steps.sh` の `link` 関数そのものでも同じになることを確かめた。dev と最適化なしの値は、オブジェクトを名前順に
    並べて渡してリンクしたもの。最適化なしのオブジェクトは、それを書いたコンパイラ、つまり `full.sh` に渡したもので
    ないとリンクできない）。どちらの順でも、自分を作り直すと同じものになる。速さは変わらない（16.3）。
- `213e88d1` は、ステージ 2 そのものではない。`full.sh` は、前の状態の木から作ったブートストラップのコンパイラ
  （13.2）で今の木をコンパイルするので、オブジェクトに入るコンパイラのハッシュが `bootstrap.sh` のものと違う。
- dev と `-O3` のコードは、深い再帰で、最適化なしのものよりスタックを多く使うことがある
  （`compiler/backend/README.md` の Stack）。ここで試した範囲（16.2）では問題は出ていない。

### 16.2 確かめたこと

| 確認 | 結果 |
|---|---|
| ステージ 4 と 5 が同じか | 同じ。`-O3` のコンパイラで自分を作り直すと、210 クレートの bodies・オブジェクトと、バイナリがバイト単位で同じ（4 回。うち 3 回は `optimize.sh` で、インターフェースから。最後は、最後の版のスクリプトで）。最適化なしのコンパイラから dev、`-O3` と作り直しても同じバイナリになる |
| どの段階のコンパイラが書いても同じか | interface・codegen-interface・bodies の 630 ファイルは、最適化なし・dev・`-O3` のどのコンパイラが書いても同じ |
| コンパイラの 210 クレートの出力（`dump-all.sh`） | `-O3` が書いた `interface`・`codegen-interface`・`mir`・ダンプの 840 ファイルが、`213e88d1` のもの（`build/dumps-new3`）と同じ。`JOBS=3` で 30 秒（最適化なしでは 9 分） |
| `tests/paths.sh`、`tests/taken.sh` | dev と `-O3` の両方で通る |
| 記録 | 300 関数のクレートの完走の記録が最適化なしと同じ。3000 関数のクレートの最初の 1,000 万歩と 1 億歩の記録が最適化なしと同じ。3000 関数のクレートの完走の記録が、`-O3` の 6 回、dev の 1 回、最適化なしの 1 回で同じ |
| 証明の出力 | 3000 関数のクレートの `contracts`・`theorem`・`typing` のファイル（82 MB、110 MB、111 MB）が、最適化なしのものとバイト単位で同じ（`-O3` は 1 スレッドで 3 回、4 スレッドで 1 回） |
| 利用者に渡した計測スクリプト（証明・列挙・記録を工程ごとに走らせて測る） | `-O3` で、前準備（標準ライブラリの契約と MIR）と、10 関数・100 関数のクレートの実行が通り、結果の 3 つの値が最適化なしの時の見本と同じ。3000 関数のクレートは、歩数の上限を上げると完走して、主張の判定が true になる |
| 命令セット | x86-64-v3 のまま（下） |

「N 関数のクレート」は、15.1 と同じ生成器が作る 1 ファイルのクレートと、それを呼ぶ `main` を持つプログラムである
（生成器も、計測スクリプトも、このリポジトリには入れていない）。

命令の数（`objdump -d` の出力を、拡張ごとに awk で数えた）:

| バイナリ | VEX | LZCNT | TZCNT | POPCNT | BMI1 | BMI2 |
|---|---:|---:|---:|---:|---:|---:|
| 最適化なし（`213e88d1`） | 225 | 93 | 15,256 | 9 | 0 | 0 |
| dev | 64,662 | 100 | 17,664 | 63 | 0 | 3,306 |
| `-O3` | 482,630 | 281 | 19,370 | 372 | 5,598 | 12,228 |

- 増えたのは AVX・AVX2 のベクトル命令と、BMI1（`andn`、`blsi`、`blsr`）、BMI2（`mulx`、`rorx`、`sarx`、`shlx`、`shrx`）。
  `pdep`・`pext` は無い。
- QEMU の `-cpu Haswell`（AVX-512 なし）で、`-O3` のバイナリで 10 関数のクレートの証明・列挙・記録が通り、
  出力は実機と同じ。`-cpu Denverton`（AVX なし）では、最適化なしと同じく起動直後に SIGILL。
- 逆アセンブルに AVX-512 に見える行があるが、コードの間のデータを命令として読んだもの（最適化なしにもある）。

### 16.3 時間

4 CPU・16 GB の仮想マシン、経過秒。この機械は時刻で 2 割ほど揺れるので、比べる組は続けて走らせた。

**計測スクリプトで、3000 関数のクレートの全工程。** 左の 2 列は同じ条件（証明は 1 スレッド、歩数の上限は既定の
1 億歩で、記録はそこで止まる）。右の 2 列は `interpret` に `--max-interpreted-steps 1000000000` を渡して完走させた
もの（渡せるように、利用者に渡した計測スクリプトに環境変数を足した）:

| 工程 | 最適化なし | `-O3` | 比 | `-O3`、完走 | `-O3`、完走、4 スレッド |
|---|---:|---:|---:|---:|---:|
| `contracts` | 30.49 | 11.18 | 2.7 | 12.19 | 5.30 |
| `theorem` | 411.86 | 109.45 | 3.8 | 116.89 | 51.93 |
| `typing` | 9.11 | 2.73 | 3.3 | 3.38 | 2.21 |
| `dump-paths` | 13.87 | 0.32 | 43 | 0.30 | 0.23 |
| `record-paths` | 950.60 | 23.37 | 40.7 | 41.52 | 50.76 |
| 合計（ほかの 3 工程も入れて） | 1,422.0 | 147.3 | 9.7 | 174.6 | 110.7 |

別の時刻の `-O3` の 1 回目は theorem が 126.6 秒、record-paths が 24.6 秒だった。右端の record-paths は、同じ機械で
レビューが動いていた時の値（記録は 1 スレッドなので、スレッドを増やしても縮まない）。

**インタプリタだけ**（3000 関数のクレートを呼ぶプログラムの `interpret`、1 スレッド。完走まで約 1.7 億歩: 1.64 億では
足りず、1.72 億で完走）:

| | 最適化なし | dev | `-O3` | 最適化なし ÷ `-O3` |
|---|---:|---:|---:|---:|
| 最初の 1,000 万歩、記録なし | 80.71 | 4.31 | 1.66 | 48.6 |
| 最初の 1,000 万歩、記録あり | 93.63 | 6.06 | 2.05 | 45.7 |
| 完走、記録なし | 測っていない | 84.7 | 27.4〜30.4 | |
| 完走、記録あり | 1,548.3 | 83.1 | 35.5〜41.9 | 37〜44 |

完走の `-O3` は、記録なしと記録ありを交互に 3 回ずつ走らせた範囲。dev と最適化なしは 1 回ずつで、別の時刻（dev の
2 つは 30 分離れていて、互いに比べられない。最適化なしの時は、同じ機械で文書の検証が動いていた）。利用者の報告の機械（最適化なしのバイナリ）では、同じ完走の記録が
2,123.9 秒で、ここの 1.37 倍だった（既定の上限で止まる記録は 1,248.9 秒と 950.6 秒で 1.31 倍、証明は 579 秒と
455 秒で 1.27 倍）。

**`--dump-paths` の費用**（`dump-cost.sh`、`-O3`、交互に 5 回ずつの最小、CPU 秒。13.10 と 15.4 の表の `-O3` 版）:

| クレート | CPU | CPU（ダンプ付き） | 比 | 最適化なしでの比（15.4） |
|---|---:|---:|---:|---:|
| `core` | 0.53 | 0.72 | 1.36 | 1.43 |
| `std` | 0.62 | 0.83 | 1.34 | 1.32 |
| `mir_paths` | 0.07 | 0.09 | 1.29 | 1.20 |
| `typeck` | 0.24 | 0.43 | 1.79 | 1.96 |
| `interpreter` | 0.12 | 0.19 | 1.58 | 1.65 |
| `driver` | 0.32 | 0.51 | 1.59 | 1.70 |

`dump-cost.sh` は秒を小数 2 桁で出すので、小さいクレートの比は粗い。生成した 3000 関数のクレート（1 ファイル 2 MB）の
`mir` は、1 スレッドで 0.15 秒（ダンプなし）と 0.28 秒（ダンプ付き）。最適化なしでは 5.6 秒と 12.3 秒だった（15.4）。

増えた分がどこに掛かっているかを、`-O3` で perf に見せた（`core` と `typeck` の `mir` ステップを、ダンプなしと
ダンプ付きで 5 回ずつ、5 kHz。`RUN_UNDER="perf … record … --"` を `steps.sh` の `step` に渡す）。増えた見本のうち、
パスを数えて書く `mir_paths` は `core` で 8.4%、`typeck` で 8.7%、位置の `cli`（`places`）は 3.6% と 0.8%。
名前で分かる分では、項目を検査し直すフロントエンドのクレート（`types`、`elaborate`、`borrowck`、`typeck`、`syntax`、
`resolve` の 6 つ）が 60% と 72%（`traits` と `expansion` を足すと 68% と 77%）で、残りは確保や標準ライブラリなど、
呼び出し元を分けられない所（呼び出しの連鎖は取っていない）。13.10 の「位置を出す前の版は `core` で 1.03 倍」（最適化なし）と合う（0.36 × 0.084 = 0.03）。

**記録の費用と、記録を使わない時の差**（`overhead.sh`、`-O3`、3 つの構成を交互に 7 回ずつ、CPU 秒の中央値。
13.10 の表の `-O3` 版）。「上流」は、機能を入れる前のソース（`3237c1496`）を `-O3` にしたもの（作り方は下）。
`handover/bench/` のプログラムは `-O3` では 0.1 秒ほどで終わってしまうので、大きくした写し（`fib(30)`、6 万個、
2 万要素）で測った:

| プログラム | 上流 | 新・記録なし | 新 / 上流 | 新・記録あり | 記録あり / なし | 最適化なしでの 2 つの比（13.10） |
|---|---:|---:|---:|---:|---:|---|
| `calls`（`fib(30)`） | 1.58 | 1.69 | 1.07 | 2.33 | 1.38 | 1.01、1.16 |
| `decisions`（コラッツ、6 万個） | 2.50 | 2.55 | 1.02 | 4.08 | 1.60 | 1.00、1.25 |
| `mixed`（ソートと `HashMap`、2 万要素） | 3.69 | 3.78 | 1.02 | 4.81 | 1.27 | 0.99、1.12 |
| 3000 関数のクレートの最初の 4,000 万歩（経過秒の最小 / 中央値） | 5.62 / 5.84 | 5.91 / 6.03 | 1.03〜1.05 | 7.47 / 7.85 | 1.26〜1.30 | |

- **`-O3` では、記録ありは記録なしの 1.2〜1.6 倍**（表の 3 つのプログラムで 1.27〜1.60、3000 関数のクレートで
  1.23〜1.38。最適化なしでは 1.12〜1.25 倍だった）。インタプリタの本体が 37〜49 倍速くなった分、記録の分が目立つ。
- **`-O3` では、記録を使わない `interpret` も、上流より 2〜7% 遅い**（最適化なしでは 0.99〜1.01 倍で、差は見えな
  かった）。リンクの順を変えたバイナリの組でも同じ（3000 関数のクレートで 5.59 / 5.65 と 5.78 / 5.89、記録ありは
  7.56 / 7.70）。13.10 の「記録なしの `interpret` は、記録を入れる前と 0.99〜1.01 倍」は、最適化なしのビルドでの
  話である。
- 上流の `-O3` は、上流のコミットの `rattle/` を別の場所に取り出し（`git archive 3237c1496 rattle | tar -x`）、
  生成されるソース 3 つ（`build/compiler` の下。表の一覧とロジックのハッシュは今の木のものを写し、ソースのハッシュは
  `steps.sh` の `hash_compiler` で作る）と `build/cargo` へのリンクを置いて、今の `-O3` のコンパイラで
  `optimize.sh ... -O3 --profile …` にかけて作った（ソースのハッシュは `178810e5606b0129`）。上流のコンパイラは
  fork のコンパイラが書いたファイルを読めないので、ライブラリのインターフェースと MIR も上流のコンパイラに書かせる。

**プロファイルの効き**: プロファイルなしの `-O3`（`optimize.sh ... -O3` だけ。sha256 は `90aaa9ea…`）と比べると、
`mir` のステップはプロファイルで 8〜16% 速い（`core` 0.59 → 0.52、`typeck` 0.26 → 0.24、ダンプ付きで 0.81 → 0.70 と
0.51 → 0.44）。インタプリタは 5〜10% 速い（3000 関数のクレートの最初の 4,000 万歩を交互に 7 回ずつ走らせた経過秒の
最小で、記録なしが 6.46 と 6.92、記録ありが 8.24 と 9.03。別の時刻の 3 回ずつでは 6.76 と 7.13、8.35 と 8.74。
どちらの時も機械が揺れていて、回によっては逆転した）。記録（JSON）は同じ。

### 16.4 残る費用（`-O3` にした後）

`-O3` のバイナリで、3000 関数のクレートの最初の 4,000 万歩を `perf record -e cpu-clock` で見た。

**perf の注意**: この rattle のバイナリは、どのビルドも同じ Build ID（`a50cdbd3…`。リンクするイメージのもの）を持つ。
`perf report` は Build ID でキャッシュ（`~/.debug`）を引くので、先に測った別のビルドのシンボルで名前を付けてしまう
（`interpret` の実行なのに `resolve` の関数が並ぶ）。`perf --buildid-dir 空のフォルダ report -i …` とすれば正しい。

- 記録なし（見本 12,903）: `Machine::run_to_end` 12.6%、`Frame::enter` 10.7%、`global::extern-allocate` 6.2%、
  `stack::machine::run` 6.0%、`frame::resolve_all` 4.9%、`Frame::next_statement` 4.8%、`Value::drop` 4.5%、
  `global::extern-deallocate` 3.8%、`Evaluator::decode` 3.4%、`Program::function` 2.7%。
- 記録あり（見本 17,211、記録なしの 1.33 倍）: `Frame::step_recorded` 16.8%、`Frame::enter` 7.2%、`Frame::mark` 6.8%、
  `mir_paths::taken::Paths::add` 4.1%、`Taken::choose` 1.8%、`Taken::enter` 1.8%。
- 上流と記録なしの差（見本 12,294 と 12,749）: 増えた分は `run_to_end`（+146）と `Frame::drop`（+104）が大きい。

縮められそうな所（どれも試していない）:

1. 記録の分（記録なしの 1.2〜1.6 倍）。`mark` が、判断・ブロック・ループ・呼び出しの文のたびに、関数の表（`Chart`）を
   引いている。判断だけのループで割り増しがいちばん大きい。
   増えた見本（4,308）の内訳は、`step_recorded` が 2,888（代わりに `run_to_end`・`next_statement`・`enter` が
   合わせて 1,491 減るので、差し引き 1,400 ほど）、`mark` が 1,175、`Paths::add` が 699、`Taken::choose` と
   `Taken::enter` が 617。呼び出しごとには、関数の番号を表で引き（`Taken::enter`）、`Trail` の配列を 2 つ（`bodies` と
   `way`）確保している（確保と解放で増えた見本は 300 ほどで、増えた分の 7%）。配列を使い回すか、記録の側の 1 本の
   スタックにまとめれば、その分は減らせる（下の 2 も一緒に片付く）。
2. 記録を使わない時の 2〜7%。フレームが 80 バイト大きくなった（`id`、`arm`、`trail`）のと、1 歩ごとの
   「記録するか」の判定。記録用の状態をフレームの外（か、1 つのポインタ）に出せば、ほぼ戻せるはず。
   **上流に出す前に直したい所。**
3. 呼び出しごとの準備（2 割強）。`Frame::enter` は呼び出しのたびに、関数を引き（`Program::function`、HashMap、
   `PackedFunction::get`）、型引数を具体化し、引数と変数の型を解決して、レイアウトを確かめる。記録なしの見本で、
   `Frame::enter` 10.7%、`resolve_all` 4.9%、関数を引く 3 つで 5.3%（合わせて 21%）、レイアウトの関数を足して 24%
   （呼び出しの連鎖は取っていないので、名前で数えた）。関数と型引数の組ごとに覚えておけば減る。上流のコードの話。
4. メモリの確保と解放（1 割）。上流のコードの話。
5. プロファイル。`compiler/cli/rattle/profile.txt` はコンパイルの仕事で取ったもので、`tools/profile/train.sh` に
   `interpret` は出てこない。それでもインタプリタに 5〜10% 効いている（16.3）ので、インタプリタを走らせる訓練を
   足した時の上積みは、あっても同じ程度だろう（試していない）。数えるコンパイラを作る所から
   （`tools/profile/README.md`）で、ここの機械で 1 時間ほど。
6. 測るプログラムの作り（生成したクレートの実行は、事象の数 × 規則の数だけ関数を呼ぶ）と、テストを別々のプロセスに分けて並べること。

`interpreter` は証明のあるクレートなので、1〜4 はコードと一緒に証明を直すことになる。

### 16.5 引き継ぎの注意

- **時間を測る時と、バイナリを人に渡す時は、`-O3` のもの（`rattle/build/opt-o3/rattle`）を使う。** ソースを直したら、
  `full.sh`（最適化なし）の後に、新しいフォルダで `optimize.sh` を 2 回通す（dev、`-O3`。同じになることを確かめるなら
  3 回。16.1）。
  開発中の確かめ（テスト、ダンプの一致、証明）は最適化なしのままでよい。
- 12〜15 節の秒の値は、遅いコンパイラでのものである（12 節はステージ 1、13〜15 節は最適化なしの完全版）。`-O3` では、
  `mir` ステップと `interpret` が 1/20〜1/50、証明の工程が 1/3〜1/4 になる。ダンプと記録の費用の比は 16.3 のとおりで、
  ダンプはほぼ同じ、記録は大きくなる。`handover/upstream-pr.md` の「What it costs」は `-O3` の値に書き直した。
- 証明用に固定してあるバイナリ（13.2 の `rattle/build/proofs/rattle`）も最適化なしである。そのソースは今の木と
  違うので、今の木から `-O3` を作っても、そのキャッシュ（`rattle/build/proofs`）は読めない。`-O3` で証明し直すなら、
  下位クレートの契約から作り直すことになる（標準ライブラリの分は、`-O3` のコンパイラなら 4 スレッドで 2 分）。
- 利用者に渡した一式: scratchpad の `optimized-20261221.zip`（`-O3` のバイナリ、歩数の上限を渡せるようにした計測
  スクリプト、`optimize.sh`、README。sha256 は `9c10664b…`）。渡す前に、空のフォルダに展開して、README の手順
  （展開、sha256 の確かめ、前準備、10 関数と 100 関数のクレートの実行）を通した（通したのは、README の 1 段落に
  その結果を書き入れる前の zip で、ほかの 4 つのファイルは渡したものと同じ）。
- 第 5 期は、`rattle/` の下も `handover/upstream-commit.txt` も変えていない。だから、上流向けのブランチ
  `claude/dumppaths-upstream`（`e7073bd55`）は作り直していない。変わったのは、PR の本文にする
  `handover/upstream-pr.md` の「What it costs」と、この文書と、`handover/optimize.sh`（新規）だけである。

## 17. 第 6 期: パスの番号（計装の計画）

インタプリタ以外で分子を取る（コンパイルしたコードに計数を足す）時に、番号を決める所が 2 つにならないように、
番号付けを `mir_paths` に置いた。使う側は、ここが出す数を焼くだけでよい。

### 17.1 何を足したか

- **`src/plan.rt`**: `Plan`（関数 1 つの番号）と `Route`（パス 1 本）。`Plan::new / paths / starts / weights / route`。
  パスの番号は、ダンプの `listed` の中の位置に等しい。番号 = 始点の番号 + 通ったアームの重みの和。
- **`src/run.rt`**: 数えながら、パスが出会うものを並べる（`Step`）。`Plan` はそれを後ろから読む。1 本ずつ本体を
  歩き直していた列挙（`follow`、`advance`、`choose`）は消え、列挙は `Plan::route` を 0 から順に呼ぶだけになった。
- **ダンプ**: 関数に `starts`、死んでいない判断に `weights`。ほかの欄は変わらない。欄を足しただけなので `version` は
  1 のまま。数が `u64::MAX` で頭打ちの関数は `starts` が `null` で、`weights` は無い。
- 使い方（どこで足し、どこで数えるか、`cut` の名付け方、番号の読み戻し）は `mir/paths/README.md` の
  「The number of a path」。

### 17.2 確かめたこと

| 何を | 結果 |
|---|---|
| 前のコンパイラのダンプとの比較 | コンパイラの 210 クレート（78,709 関数）。ソースが変わった `mir_paths` を除く 209 クレートで、`starts` と `weights` を除けばバイト単位で同じ。`std`・`typeck`・`elaborate` は、上限を 2 万本に上げても同じ |
| MIR | 先頭行（コンパイラのソースのハッシュ）を除いて、`mir_paths` と `compiler_source`（そのハッシュを持つクレート）以外は同じ |
| 番号 | 並んだ 386,615 本の全部で、和が `listed` の位置に等しく、README の読み戻しで元のパスに戻る。途中の 1,830,256 地点の全部で、（番号, 最後に通った判断）がそこまでの選択を言い当てる |
| 模型（`model.py`） | `plan.rt` の写しも足した。乱数の本体 4 万個（種 1 と 777）で、総当たりの参照実装と一致。`cut` の名付け方も含む |
| テスト | `paths.sh`・`taken.sh` が通る。見本 4 つは、欄が増えた分だけ更新した |
| 証明 | `mir_paths`・`interpreter`・`cli` が `full` で `typing` まで通る。契約・`Allows.antt` は変えていない |
| 参照フロントエンド（ステージ 0） | 受理する。`delta-stage1.sh redo` → `front`（`JOBS=2` で 37 分。ほかの仕事と同時）が通った |

- `check_dump.py` は番号も調べる（17 節より前のダンプでは、番号だけ飛ばす）。
- レビューで直した主な点: `cut` の名付けに使う判断は「呼び出し」ではなく「今のパス」で最後に通ったもの（ループを
  回ると前の周の判断が残る）。取れるアームの無い判断でパスが終わること。
- **上の 3 クレートの証明をやり直す時は、`driver` の途中出力も消す。** `mir_paths` → `interpreter` → `driver` → `cli` の
  順に依存していて、古いものが残ると `the records that were given do not show one build` で断られる。
- `rattle/build/dumppaths/rattle` は、この変更を入れた最適化なしのビルドに変わった。16 節の `213e88d1` ではない。
  `-O3` は作り直していない。利用者に渡した一式には、この変更は入っていない。

### 17.3 WASM に使う時の分け方

この番号を使う計装を `tools/wasm` に作った。18 節にある。

## 18. 第 7 期: WASM でパスの回数を数える（`tools/wasm`）

`research-ag/rattle-wasm` の `mir_to_wasm`（MIR から WebAssembly を作る道具）に、通ったパスの**回数**を数える計装を
足した。普通の WASM でも IC のカニスターでも、`interpret --record-paths` と同じ形の記録が出る。使い方・数えないもの・
メモリの形は [`rattle/tools/wasm/PATHS.md`](rattle/tools/wasm/PATHS.md) が正本。

### 18.1 どこに何があるか

- ブランチは `claude/wasm-paths`。最初のコミットは `research-ag/rattle-wasm` の `0ae288c1f`（`wasm-backend`）の
  `rattle/tools/wasm` をそのまま取り込んだもので、次のコミットが変更の全部。**取り込み元へは何も送っていない。**
- `src/paths.rt`（新しい）: 数える関数、メモリの形、記録を読む側。`src/lower.rt` は、始点・アーム・ループの戻り・
  呼び出し・終わりで `Track` を呼ぶだけ。`mir_paths` には、数えた結果を足す `Taken::add` が増えた。
- **計装は 1 つで、出口だけが 2 つ。** プログラムは、終わった後（trap の後も）にホストがメモリを読む
  （`tests/run_paths.py`）。カニスターは、メッセージの終わりと trap の直前に `ic0.debug_print` で行を出して 0 に戻す。
  だから query・trap・upgrade で消えず、カニスターの公開メソッドも増えない。
- 最適化なしの経路（`compile-plain`、`canister-plain`）だけに付く。最適化を通すと分岐が変わり、分母のダンプと合わなくなる。

### 18.2 確かめ方

```sh
JOBS=4 handover/wasm-tool.sh GIVEN      # Bazel なしで mir_to_wasm を作る（40 秒）
PYTHON=… WASM_TOOLS=… handover/wasm-paths.sh RATTLE MIR_TO_WASM LIBRARY WORK   # 95 個の突き合わせ（4〜6 分）
```

`GIVEN` は 13 節の `full.sh` に渡すものと同じ。`PYTHON` には `wasmtime` の入った Python が要る。`LIBRARY` は、
`RATTLE` で作った `core` などの出力のフォルダ。

### 18.3 結果

| 何を | 結果 |
|---|---|
| インタプリタの記録との一致（wasmtime） | `tests/BUILD.bazel` の `WASM` と `TRAPS` の 95 個。92 個は、全関数の `calls`・`arms`・`taken`・`cut` が回数まで一致。残る 3 個（`overflow`・`pages`・`heap_program`）は、実行環境の差で違う 8 関数を除いて一致（`wasm_paths.py` の `KNOWN` に関数名と理由） |
| 計装が動作を変えないか | 95 個とも、戻り値と trap の有無が、計装なしとも、インタプリタとも同じ |
| 計装を使わない時の出力 | 変更前のツールとバイト単位で同じ（135 組: `compile-plain` 95、`canister-plain` 17、`--kept` 17、最適化ありは代表の 6） |
| カニスター（PocketIC 15.0.0） | 台帳のブランチ（`wasm-backend-icrc1-proved`）の `cases.txt` から、普通のカニスター 14 個の 414 ケース。計装ありで 410 が合格。落ちる 4 つはメモリの上限の検査（記録の領域で約 4 MB 増える） |
| カニスターの記録の整合 | 1,707 関数の全部で、ループへ戻った回数とそこから始まった回数が等しい。**インタプリタではカニスターを動かせないので、正解との突き合わせはしていない** |
| 数えられない関数 | 0 個。走った 1,760 関数のうち、ダンプの `listed` の上限 256 本を超えるのは 7 個（最大 20,736 本）で、それも数えている |

費用（どれも最適化なしの経路どうしの比較）:

| 何を | 計装なし | 計装あり |
|---|---|---|
| ICRC-1 台帳のモジュール | 447,278 バイト | 750,668 バイト（1.7 倍） |
| 試験プログラム 95 個の合計 | 504,280 バイト | 948,985 バイト（1.9 倍） |
| 台帳の送金 1 回（`ic0.performance_counter`。最後の印字は含まない） | 141 万命令 | 255 万命令（1.8 倍） |
| `journal_heap` に 1 万件書く | 146 万命令 | 643 万命令（4.4 倍） |
| 試験プログラムの実行時間 | | 1.1〜10 倍（小さな関数を呼び続けるものほど重い） |

- 上流の記録にある 137,084 バイト・約 26 万命令は、最適化ありのリリース版の値なので、上の表とは比べられない。
- レビューで直した主な点: ループが回った後の想定外の trap で同じパスを二重に数えた。カニスターの panic で `report` の
  パスが `cut` になった。スタンプが関数の中身を見ておらず、古い記録を別の版のソースで読めた。比較のスクリプトが、
  途中の失敗を見逃して前回の出力で合格と言った。

証明: `handover/prove.sh` で、`tools/wasm:mir_to_wasm`（論理は `whole` = `//compiler:logic`）・`mir_paths`・`interpreter`・
`cli` が `typing` まで通った。契約は変えておらず、`proved = False`・`unproved`・`axioms` も足していない。言えるのは
「ツールに未定義動作が無く、呼び出し先の `requires` を満たす」ことまでで、出てくるモジュールの正しさは上の表が根拠。
ツールの下は 170 クレートあり、最初は 40 分ほどと、`rattle/build/proofs` に 15 GB ほど要る（途中でディスクが一杯になった）。


### 18.4 まだのこと

- 命令数の上限切れ、範囲外アクセス、スタックの終わりで trap したメッセージの記録は、カニスターでは残らない。
- 参照フロントエンド（ステージ 0）が `taken.rt` の変更を受理するかは、まだ試していない（17.2 の `delta-stage1.sh`）。
- Bazel の規則（`defs.bzl`）と `tests/check.sh`・`canisters/check.sh` には、まだ組み込んでいない。

## 19. 第 8 期: パスのグラフ（`graph`）と、どのコードの記録か（`mir_hash`）

目的は 2 つ。一覧できない関数（上限超え、`2^64` 以上で数も出ない関数）でも、アームの網羅とパスの妥当性を判定できるように
すること。もう 1 つは、分母と分子が同じ MIR から出たことを、読む側が確かめられるようにすること。

### 19.1 何が増えたか

- ダンプの関数ごとに `graph`。`graph.starts` は有効な始点の全部と、そこから最初に着く決定。`graph.next[d]` は決定 `d` の
  各アームの行き先で、決定の番号か、終わり（`["return"]`、`["repeat", N]` など。種類とループの番号）。どのパスも通らない
  アームは `null`。**数が飽和しても必ず出る。** これまでの `starts`・`weights`・`paths`・`listed` はそのまま残した。
- クレートと関数に `mir_hash`。関数のものは、id（8 バイト、リトルエンディアン）と、その関数の `.mir` の中のバイト列をつないだ
  SHA-256。**最適化の前の MIR から取る。** クレートのものは、関数のハッシュをダンプの順につないだ SHA-256。
- 記録の 3 経路（インタプリタ、ネイティブの `path_record`、WASM のスタンプ）が、関数ごとに `mir_hash` を書く。
- ネイティブの記録で、同じ id の別のコードが 2 つ走ったら、その関数の `mir_hash` は `null`（どのダンプとも合わない）。
- 書式の説明は `rattle/compiler/mir/paths/README.md` の「The graph」と「Which code a record is of」。ダンプの `version` は
  1 のまま（増えただけなので）。

`main` の横に std が書くアロケータの入口は、どのプログラムでも id が同じで、ハッシュはプログラムごとに違う。だから突き合わせる
時は、id ごとに、読んだダンプのハッシュの集合と比べる。

### 19.2 確かめ方

```sh
handover/graph.py DUMP.json... [--records RECORD.json...]   # graph と starts・weights・paths・listed の整合、記録との照合
```

### 19.3 結果

| 何を | 結果 |
|---|---|
| 2 回ビルドのバイト一致 | 同じ（sha256 `1c988d07…`） |
| `paths.sh`・`taken.sh`・`recorded.sh`・`system_calls.sh` | 合格。期待値の変化は、増えた項目だけ |
| `graph.py` | 食い違い 0（ライブラリと例 18,594 関数、試験の木 7,582 関数、WASM の試験 104 ダンプと 190 記録） |
| ハッシュの検算 | 小さなクレートで、Python の `hashlib` で `.mir` から計算した値と一致 |
| WASM とインタプリタの突き合わせ | 95 個とも一致（`mir_hash` も） |
| 証明（`typing` まで） | `mir_paths`・`interpreter`・`path_record`・`mir_to_wasm`・`cli`。`cli/rattle` はメモリが足りず未確認（第 1 期から同じ。8 節）。契約は弱めておらず、`proved = False`・`unproved`・`axioms` も足していない |

### 19.4 まだのこと

- `handover/coverage.py` は `mir_hash` を突き合わせない（`graph.py` が突き合わせる）。
- 参照フロントエンド（ステージ 0）が `graph.rt`・`hash.rt` を受理するかは試していない（17.2 の `delta-stage1.sh`）。
- Bazel の規則は書いたが、ここでは動かせない。
