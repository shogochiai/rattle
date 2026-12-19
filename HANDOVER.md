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
| コンパイラ自身の証明（`//compiler:proved`） | 全体は実行不可（8 節）。**新しいコードの分は手動で確認済み**（13 節: `mir_paths` と `interpreter` は `typing` まで通過） |
| 第 2 期: 改名、証明の確認、分子（`interpret --record-paths`）、ソース位置 | 13 節 |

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
  - `src/run.rt`: 本体を書かれた順に 1 回なめて「次の文に届くパス数」を運ぶエンジン。数える用と
    1 本たどる用を兼ねる。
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
- **数え上げと列挙の突き合わせ**: 列挙した本数が数えた本数と違えば `error: internal: ...` で止まる。

## 5. アルゴリズムの検算（Python 模型）

`handover/model.py` は `run.rt` の逐語的な移植と、継続つきのプログラム点を総当たりする参照実装。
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
ブートストラップの順で `mir_paths` は 75 番目（`driver` の次、`cli` の前）なので、74 番目までの出力は
両方の木で同じになる（ソースハッシュのクレートだけ別）。

```sh
P=/home/user/anthropics/rattle/rattle          # 素の木の rattle フォルダ
handover/delta-stage1.sh $P prepare   # 素の木の名前解決が driver まで済んだら。作業フォルダとキャッシュを写す
handover/delta-stage1.sh $P front     # 変更したクレートだけ、構文・名前解決・MIR を参照フロントエンドに通す（8 分）
handover/delta-stage1.sh $P redo      # ソースを直したら。変更したクレートの出力を消す（そのあと front）
handover/delta-stage1.sh $P finish    # 素の木の MIR が全部済んだら。取り込んで組み立てる（54 分）
```

`front` が通れば「参照フロントエンドは新しいコードを受理する」と言える（スキップされた項目があれば失敗する）。
素の木のほうは MIR が済んだ時点で止めた（素の木のバイナリは要らないので、組み立てを省いた）。

### 出力の検査

```sh
python3 handover/check_dump.py FILE.json...   # ダンプの中の、別々に計算した値どうしを突き合わせる
handover/dump-all.sh COMPILER                  # コンパイラ自身の全クレートをダンプして、上の検査にかける
```

## 7. 利用者の元メモとの違い（報告用）

- 「MIR は BasicBlock と Terminator の CFG」→ 違う。構造化 IR。フックは MIR で正しいが、
  列挙は木の上でやる。
- 「各基本ブロックに Span がある」→ MIR には無い。ソース位置が要るなら型付き本体
  （`rattle/compiler/body`、`Session::try_typed_bodies`）から出す必要がある。今回は未実装。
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

1. Bazel と 32 GiB のある環境で `bazel test //compiler/mir/paths:mir_paths_test //compiler/cli:cli_test`
   を回し、証明ゴールが残れば直す（コンパイラが、貼るべきレコードや答えを表示する）。
   `lib.rt` の `(*key).to_string()` は `typeck/src/checker/literals.rt` に同じ形の前例がある。
2. `cli` の `specs/Allows.antt` に `("steps::write_paths", calls_named [ "close", "openat", "write" ]),`
   を足せるか試す（今は `steps` 全体の `unrestricted` に含まれていて、何も証明されていない。レビューの提案）。
3. 上流に出すなら: オプション名をハイフン入り（`--dump-paths`）にするか相談、新規ファイルの著作権行、
   `HANDOVER.md` と `handover/` を外す。
4. 余力があれば: 関数ごとのソース位置（`Session::written`）、型付き本体からの分岐ごとの Span、
   `interpret` ステップでの実行時ヒット（分子）、契約を読んで「panic しない関数の `diverges` パス」を除く。

## 10. 証明について分かっていること（未検証）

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
| 完全版コンパイラ（証明器と `interpret` 入りの `rattle`） | **この環境で作れる。** `handover/full.sh GIVEN` → `rattle/build/dumppaths/rattle`（差分ビルドなら 1 分） |
| 1. 証明: `mir_paths`・`interpreter`・`cli` | **済（最新のソースで）。** 3 クレートとも `theorem --trial` の未証明ゴール 0、`contracts` → `theorem` → `typing` が通る（`*_test` 相当）。手書きの証明・spec の変更は無し。Allows に `("places::of_unit", unrestricted)` を 1 行足した（13.7） |
| 1. 証明: `cli/rattle`（バイナリ本体。`interpret.rt` と `main.rt` の数行） | **未確認。** 21.5 GB 要るので回せない。ただし呼んでいる `mir_paths::Taken::finish` の契約が `interpreter.contracts.below` で渡ってくることは確かめた（13.3） |
| 3. 分子の記録 | **済。** `rattle interpret --record-paths FILE.json [--record-paths-limit COUNT]` |
| 3. 記録の検証 | **済。** `tests/taken.sh`（3 本のプログラム＋歩数切れ。期待値は手計算と一致）、テストプログラムの一括検査（13.5）、敵対的レビュー 3 本（13.8） |
| 4. ソース位置 | **済。** 判断ごとの `at`（`path:line:column`）・`from`・`macros`、関数ごとの `at`（13.7）。全 210 クレートで判断の 98.07% に位置が付く |
| `#[test]` の分子 | **道具を用意した。** コンパイラは変えずに、テストを 1 つ選んで走らせるルートを作り、テストごとに `interpret` する（`handover/record-tests.sh`、13.5） |
| 参照フロントエンド（ステージ 0）が第 2 期のソースを受理するか | **済。** 変わった 8 クレートの 236 バッチを MIR まで通し、スキップ 0（`delta-stage1.sh front`）。ソースは 15:25 時点（以後の変更はコメントと `--help` の文字列だけ。最終版で再実行する予定） |

### 13.2 完全版コンパイラの作り方と、バイナリの世代の注意

```sh
cp rattle/build/dumppaths/bootstrap /tmp/given          # 第 1 期の第 2 世代コンパイラの写し
handover/full.sh /tmp/given                             # rattle/build/dumppaths/rattle（初回は 210 クレート）
IMAGE=no JOBS=3 handover/full.sh /tmp/given             # ソースを直したあとの作り直し（1 分半）
```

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
- **`mir_paths` に 2 ファイル**:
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
  コルーチンの再開・呼ばれない関数）と `falls.rt`（呼び出しの中で panic）を記録つきで走らせ、テストクレート自身の
  関数の記録を期待値と比べる。期待値は手計算と一致。ほかに: 記録の有無で結果が変わらない、通ったパスがすべて
  同じ実行で作ったダンプの列挙に入っている、上限 0 でも回数が変わらない、始められない実行は古い記録を残さない、
  オプションの誤用 5 種。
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

- **記録が乗るのは `interpret --record-paths` の時だけ。** コンパイルした実行ファイルにも、オプション無しの
  `interpret` にも乗らない（オプション無しの `interpret` は、記録を入れる前のコンパイラと比べて 0.95〜1.02 倍で、
  誤差の範囲。記録の有無で分かれるのは「記録中か」の判定 1 つと、アーム番号の保存だけ）。
- 記録ありの `interpret` は、記録なしの 1.08〜1.32 倍（レビューの実測。呼び出しが多い fib(25) で 1.12〜1.17、
  判断だけの密なループで 1.30〜1.32、ソートと HashMap の混ぜ物で 1.08、`tests/programs/orders/scalars` で
  283.0 秒 → 309.2 秒 = 1.093）。別のレビューでは 144 万回呼ぶプログラムで +14〜17%、小さいプログラムでは
  固定費は見えない（0.51 秒どうし）。
- 静かな状態での最終の測定値は 13.9 に書く。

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
  （判断の位置を取り違えることはない）。
- **速さのための工夫**: 判断を持つ関数（と、それを中に書いた項目）だけを検査し直す。残りの関数は
  `Session::written` で項目の頭の位置だけを付ける。クロージャや async の部品は、名前の `::` を外側へ
  たどって、自分の項目を持つ最も内側の関数の位置を使う。最適化の前後で、210 クレート中 207 のダンプが
  バイト単位で同じ、違う 3 つは間に編集したファイルの行番号の差だけだった。
- **全 210 クレート（`full.sh` が作る `rattle` の全部）での結果**: 関数 78,679、判断 131,612、
  位置付き 129,069（**98.07%**）。`from` の内訳は switch 64,087・branch 64,733・drop 2,791。
  位置が無いのは、derive が作ったメソッドの判断 2,542（`from` だけある）と、組み込みの `generated_*`
  関数（74 個。型付き本体が無い）。並びが合わなかった関数は 1 つ（`generated_c65642c2f618fe00`）。
  `check_dump.py` のエラー 0。
- **コスト**: `mir` ステップの CPU 時間（3 回の最小）。`core` で 13.57 秒 → 20.97 秒（1.55 倍）。最適化の前は
  2.25 倍、位置を出す前の版（ダンプだけ）は 1.03 倍。時間は検査し直す型検査に使われている（gdb で確認）。
  最終版での他のクレートの数値は 13.9。
- **テスト**: `tests/paths.sh` に `tests/spots/`（`spots.rt` と、モジュールのファイル `inner.rt`。マクロの中の
  判断、`drop` の位置、コルーチンの `resume` / `poll` / `state`、クロージャ、derive）。期待値 `spots.json` は
  実機の出力で、位置は手で確かめた（列は文字で数える、`&&` の両辺、マクロに渡した式と規則が書いた式、`?`、
  数える `for` の範囲、引数の `drop` が本体の `{`、`async fn` の `state` がその頭）。
- **証明**: `cli` の `specs/Allows.antt` に `("places::of_unit", unrestricted)` を 1 行足した。`of_unit` は
  セッションに項目を検査し直させ、スレッドのプールを使うので、呼び出し元の `steps` と同じ扱いにした。
  それ以外の新しい関数はモジュールの既定（`allocations`）のままで証明が通る。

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
  書き方だと「出力どうし・入力との重なり」の検査をすり抜ける。これは `--output` や `--dump-paths` も
  元から同じで、直すなら全部の出力をまとめて直すべきもの。

