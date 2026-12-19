# 引き継ぎ書: Rattle コンパイラへの `--dumppaths` 追加

ブランチ `claude/dumppaths`（`shogochiai/rattle`、起点は `anthropics/rattle` の `3237c1496 Initial release`）。
このファイルと `handover/` は引き継ぎ用で、本体の変更とは別コミットにしてある。

## 1. 目的

Idris2 の `--dumppaths-json` 相当の機能を Rattle に入れる。つまり、各関数の「パス責務」
（パスカバレッジの分母）を、コンパイラ由来の情報として JSON で書き出す。

## 2. 状態（随時更新）

| 項目 | 状態 |
|---|---|
| リポジトリ調査（CLI / MIR / ブートストラップ / 証明規約） | 進行中 |
| 設計 | 下の 4 節。MIR の意味論の確認待ちが数点 |
| 実装 | 未着手 |
| ステージ 0（AnTT のビルド） | 実行中 |
| ステージ 1（`mir` ステップを持つ `bootstrap` コンパイラ） | 未着手 |
| 実機テスト | 未着手 |
| コンパイラ自身の証明（`//compiler:proved`） | この環境では実行不可（6 節） |

## 3. 調査でわかった重要事項

- **Rattle の MIR は CFG ではない。** BasicBlock / Terminator / SwitchInt は存在しない。
  `rattle/compiler/mir/src/body.rt` の `Statement` は構造化 IR で、制御は
  `Cond(test, then, else)`、`Switch(test, arms, otherwise)`、`Block(body)`、`Loop(body)`、
  `Exit(n)`（外側の Block の末尾か Loop の先頭へ。0 が最内）、`Return`、`Abort(kind)`、
  `Unreachable`、`Label(k)`（コルーチンの再開点）で表す。パス列挙はこの木の上で行う。
- **MIR に Span は無い。** 文にも関数にもソース位置が付いていない。関数は名前（`base::Name`）と
  `ItemId` で識別する。分岐は「関数内での出現順の番号」で識別するしかない。
- **境界チェックは MIR に無い。** Rattle 本体では `+`、`[i]`、`as` は実行時チェックではなく
  証明ゴールになる（`skills/rattle/SKILL.md`）。「証明で消えた分岐」に当たるのは `Unreachable` 文。
- **コンパイラは Rattle 製でセルフホスト。** 変更をテストするには自分でブートストラップが要る。
  公開バイナリは無い。フルブートストラップは 12 コア / 32 GiB で 4〜6 時間。
- CLI は `rattle STEP --crate-name NAME --output FILE [OPTION]... INPUT...` の形で、
  ステップごとに 1 プロセス。`mir ROOT` ステップがクレートの MIR を書く
  （`rattle/compiler/cli/src/steps.rt` の `mir`）。引数は `rattle/compiler/cli/src/arguments.rt`。
- ステージ 1 の `bootstrap` バイナリ（証明器なし）にも `mir` ステップがある。だから
  `--dumppaths` を `cli` クレート側（`mir` ステップ）に入れれば、ステージ 1 だけでテストできる。
- 計数プロファイル用の `tools/profile/counting.patch` と `tools/tracer` が既にある（分子側の参考）。
  MIR をそのまま実行する `interpret` ステップもあり、分子（実行時ヒット）を MIR の番号で
  取るならここが最有力。

## 4. 設計（確定前）

- オプション: `rattle mir ... --dumppaths FILE`（`mir` ステップの副出力。`interface` ステップの
  `--codegen-output` が前例）。上限は `--max-paths COUNT`。
- 解析は読み取り専用。MIR にも検証済みバックエンドにも触れない。新クレート
  `rattle/compiler/mir/paths`（依存は `mir`、`base`、`std` 程度）に置き、`cli` から呼ぶ。
- **分岐責務**: 関数内の `Cond` / `Switch` を出現順に番号付けし、各アームを 1 責務とする。
  常に全件出す（線形サイズ）。本体が `Unreachable` だけのアームには印を付ける
  （Idris2 の `impossible` に相当）。
- **パス責務**: Ball–Larus 式の非巡回パス。始点は関数入口・各ループ先頭（2 周目以降）・
  コルーチンの各 `Label`。終点は `Return` / `Abort` / `Unreachable` / ループの後退辺（`repeat`）。
  実行はこれらのパスの列に一意に分解できるので、分子の数え方が曖昧にならない。
- 関数ごとのパス数は列挙せずに数える（飽和 u64）。上限以下なら全パスを列挙し、超えたら
  数だけ出す（利用側は分岐責務にフォールバック）。
- `Unreachable` で終わるパスは `"end": "unreachable"` として残す。verdict がある場合に限り
  「証明済み到達不能」と読める。`mir` ステップ自体は何も証明しない。

## 5. 環境の作り方（新しいセッションで）

```sh
handover/env.sh      # nightly-2026-08-15 + musl ターゲット、スワップ 24G（root 権限が要る）
handover/stage0.sh   # AnTT をビルド。4 コアで約 25 分
handover/stage1.sh   # ステージ 1。rattle/build/stage1/bootstrap ができる。数時間
```

- この作業をした環境は 4 コア / 15.7 GiB。ステージ 1 は `std` の名前解決で 17 GB 使うので
  スワップが必須。`JOBS=3`（1 ジョブ最大 4 GiB）。
- Bazel は入っていない。`bootstrap.sh` と `bootstrap/steps.sh` は Bazel 無しで動く。
- `rattle/build/` は `.gitignore` 済み。

## 6. この環境でできないこと

- ステージ 2 以降（証明器入りの `rattle`）のビルドと `bazel test //compiler:proved`。
  32 GiB と Bazel と長時間が要る。新しいコードの証明ゴールは未確認のまま残る見込み。

## 7. 次にやること

2 節の表の上から順。詳細は作業が進むたびにここへ追記する。
