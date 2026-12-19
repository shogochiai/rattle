# 引き継ぎ書: Rattle コンパイラへの `--dumppaths` 追加

ブランチ `claude/dumppaths`（`shogochiai/rattle`、起点は `anthropics/rattle` の `3237c1496 Initial release`）。
このファイルと `handover/` は引き継ぎ用。本体の変更は別コミット。

## 1. 目的

Idris2 の `--dumppaths-json` 相当の機能を Rattle に入れる。つまり、各関数の「パス責務」
（パスカバレッジの分母）を、コンパイラ由来の情報として JSON で書き出す。

## 2. 状態（随時更新）

| 項目 | 状態 |
|---|---|
| リポジトリ調査 | 済（3 節） |
| 設計 | 済（4 節）。書式は `rattle/compiler/mir/paths/README.md` |
| 実装 | 書き終えた。**まだ一度もコンパイルしていない**（ステージ 1 待ち） |
| アルゴリズムの検算 | 済。Python 模型を総当たりの参照実装と 27 万件の乱数で突き合わせて一致（5 節） |
| ステージ 0（AnTT のビルド） | 済。4 コアで 16 分 |
| ステージ 1（素の `bootstrap` コンパイラ） | 実行中。構文 5 分、名前解決 約 40 分、その後 MIR と組み立て |
| 変更入りコンパイラのビルドと実機テスト | 未着手（6 節の手順） |
| テストの期待値 `tests/shapes.json` | 未作成。実機の出力を手で検算してから置く |
| コンパイラ自身の証明（`//compiler:proved`） | この環境では実行不可（8 節） |

## 3. 調査でわかった重要事項

- **Rattle の MIR は CFG ではない。** BasicBlock / Terminator / SwitchInt は無い。
  `rattle/compiler/mir/src/body.rt` の `Statement` は構造化 IR で、制御は `Cond`、`Switch`、
  `Block`、`Loop`、`Exit(n)`、`Return`、`Abort`、`Unreachable`、`Label(k)` で表す。
  `Exit(n)` は外側の `Block` / `Loop` だけを数え（0 が最内）、`Block` なら末尾へ、`Loop` なら
  先頭へ飛ぶ。`Loop` の本体の終わりは先頭へ戻る。意味は
  `rattle/compiler/interpreter/src/denotation/frame.rt` と `rattle/logic/semantics` で確認した。
- **MIR に Span は無い。** 関数は名前と `ItemId`（パスの FNV ハッシュ。ビルド間で安定）で、
  分岐は「関数内での出現順の番号」で識別する。
- **境界チェックは実行時テストではなく証明ゴール。** lowering は `Cond(i < len, [], [Unreachable])`
  を書く。網羅的な `match` の「その他」も `[Unreachable]`。証明済みプログラムでは `Unreachable` は
  決して実行されない（UB なので）。だから「証明で到達不能と決まったアーム」は
  **先頭が `Unreachable` のアーム**として MIR から読み取れる。
- **戻らない呼び出し**（panic、exit）は、型 `{never}`（`ItemId::root("{never}")`）のローカルへの
  普通の `Call` で、直後に `Unreachable` が来る。これは「到達不能」ではなく「ここで発散」。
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

- **オプション**: `rattle mir ... --dumppaths FILE.json`（副出力）と `--dumppaths-limit COUNT`（既定 256）。
  `rattle/compiler/cli/src/arguments.rt`、`steps.rt`（`mir` と `write_paths`）、`cli/BUILD.bazel`。
- **新クレート** `rattle/compiler/mir/paths`（Bazel ラベル `//compiler/mir/paths:mir_paths`）。
  - `src/run.rt`: 本体を書かれた順に 1 回なめて「次の文に届くパス数」を運ぶエンジン。数える用と
    1 本たどる用を兼ねる。
  - `src/lib.rt`: `Dump::new / add / finish`。関数ごとの JSON を組み立てる。
  - `src/json.rt`: 文字列エスケープなど。
  - `README.md`: パスの定義と JSON の書式。
  - `proofs/Lib.antt`、`specs/Lib.antt`、`specs/Allows.antt`: 他の小クレートと同じ最小構成。
  - `tests/`: `logic_test` 用の `paths.sh`、`shapes.rt`（期待値 `shapes.json` は未作成）。
- 登録: `rattle/compiler/BUILD.bazel` の `proved` と `lemmas_test` の `data`、`rattle/RELATED_WORK.md`。
- **パスの定義**: Ball–Larus の非巡回パス。始点は関数入口（コルーチンなら各ラベル）と、
  「次の周回に届くパスがあるループ」の先頭。終点は `return` / `abort` / `diverges`（戻らない呼び出し）/
  `unreachable` / `repeat`（ループ先頭への後退辺）/ `fault`（壊れた MIR。常に 0 のはず）。
- **到達不能の印**: 分岐ごとに `unreachable`（先頭が `Unreachable` のアーム）、`always`（定数条件が
  必ず取るアーム）、`dead`（どのパスも届かない分岐）。関数ごとに `arms`（全アーム数）と
  `branches`（取りうるアーム数）。
- **数え上げと列挙の突き合わせ**: 列挙した本数が数えた本数と違えば `error: internal: ...` で止まる。

## 5. アルゴリズムの検算（Python 模型）

`handover/model.py` は `run.rt` の逐語的な移植と、継続つきのプログラム点を総当たりする参照実装。
乱数で作った構造化本体（不正な `Exit`、重複ラベル、定数条件、発散呼び出しを含む）について、
パスの一覧・終わり方ごとの本数・周回するループ・死んだ分岐が一致することを確かめる。

```sh
python3 handover/model.py 1 20000    # 種と本数。「ok: ...」と出れば一致
```

## 6. 環境の作り方と、ビルド・テストの手順

```sh
handover/env.sh      # nightly-2026-08-15 + musl ターゲット、スワップ 24G（root 権限が要る）
handover/stage0.sh   # AnTT をビルド。4 コアで 16 分
handover/stage1.sh   # ステージ 1。rattle/build/stage1/bootstrap ができる。数時間
```

- この作業をした環境は 4 コア / 15.7 GiB。`JOBS=3`（1 ジョブ最大 4 GiB）。スワップ 24G を足した。
- Bazel は入っていない。`bootstrap.sh` と `bootstrap/steps.sh` は Bazel 無しで動く。
- `rattle/build/` は `.gitignore` 済み。
- **変更の無い木**（`anthropics/rattle` の素のクローン）でステージ 1 を作り、そのバイナリで
  **変更入りの木**の `compiler/cli/bootstrap` をクレートごとにコンパイルしてリンクする、という手順を
  想定している（`handover/rebuild.sh` を参照。ステージ 1 ができてから書く）。

## 7. 利用者の元メモとの違い（報告用）

- 「MIR は BasicBlock と Terminator の CFG」→ 違う。構造化 IR。フックは MIR で正しいが、
  列挙は木の上でやる。
- 「各基本ブロックに Span がある」→ MIR には無い。ソース位置が要るなら型付き本体
  （`rattle/compiler/body`、`Session::try_typed_bodies`）から出す必要がある。今回は未実装。
- 「証明で消えた分岐を proved_unreachable にする」→ 証明の結果を読む必要は無かった。
  lowering が証明ゴールを `Unreachable` として MIR に書くので、MIR だけで分かる。
  ただし「panic しないと証明された関数の panic パス」は契約を見ないと分からず、`diverges` のまま。

## 8. この環境でできないこと

- ステージ 2 以降（証明器入りの `rattle`）のビルドと `bazel test //compiler:proved`。
  32 GiB と Bazel と長時間が要る。**新しいコードの証明ゴールは未確認。** `mir_paths` と `cli` は
  `#![never_panics]` なので、演算子・添字・`unwrap` を使わない書き方にしてあるが、ループの不変条件の
  レコードなどが要ると言われる可能性はある。

## 9. 次にやること

1. ステージ 1 の完成を待つ（`handover/stage1.sh` は中断しても続きから再開する）。
2. 変更入りコンパイラをビルドする。コンパイルエラーが出たら直す。
3. `rattle/compiler/mir/paths/tests/shapes.rt` に `mir --dumppaths` をかけ、出力を手で検算して
   `shapes.json` として置く。`paths.sh` を通す。
4. コンパイラ自身のクレート（`core`、`std`、`mir` など）にかけて、落ちないこと・数え上げと列挙が
   合うことを確かめる。
5. 参照フロントエンド（ステージ 0）が新しいコードを受け付けるか確かめる（`bootstrap.sh` が通るために必要）。
6. 余力があれば: 関数ごとのソース位置（`Session::written`）、型付き本体からの分岐ごとの Span、
   `interpret` ステップでの実行時ヒット（分子）。
