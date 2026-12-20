# 上流に知らせる文面: `Keys::finds_all` と u64::MAX

anthropics/rattle の issue として、利用者が自分のアカウントで出す。このセッションには上流に書く権限が無い
（同じ名前の fork が付いているので、上流を足せない）。GitHub の新しい issue のページ
（https://github.com/anthropics/rattle/issues/new）に、下の題と本文を貼る。

- 上流の main は、2026-12-20 の時点で 3237c1496 のまま（`git ls-remote`）。なので、ここで読んだ encoding、
  resolve、types のソースは上流と同じ。
- 同じ報告は無かった。公開の issue と PR を finds_all、IdCollision、keys.rt で検索すると 0 件。"same hash" に
  当たった 2 件（#113、#13）は、描いた画像のハッシュと、再現可能なビルドの話だった。
- 文面の主張は、2 体のエージェントがソースと実行で確かめた。影響の段落は、その指摘で直した。初めの文面は
  「ライブラリが IdCollision で拒まれる」と書いていたが、`.ok()?` がそれを `None` にするので、誤りだった。
- 再現の 4 行は、上流の `compiler/encoding/tests/src/lib.rt` の `mod tests` に足して、インタプリタで通った。
  必ず落ちる対照（`finds_all()` が true だと表明する）は落ちた。

## 題

```text
encoding: `Keys::finds_all` is false whenever a key is `u64::MAX`
```

## 本文

````markdown
`Keys::finds_all` (`rattle/compiler/encoding/src/keys.rt:180`) is documented as "Whether the keys are distinct, and a search finds each one", but it returns `false` whenever a key is `u64::MAX`, though `find` and `position` find that key:

```rattle
let keys = Keys::new(Keys::columns(&[u64::MAX], 2));
assert_eq!((keys.find(u64::MAX), keys.position(u64::MAX)), ((0, 1), Some(0)));
assert!(!keys.finds_all()); // the doc says `true` for these keys
assert!(Keys::new(Keys::columns(&[u64::MAX - 1], 2)).finds_all());
```

With the sources of `main` (3237c14), this passes in `mod tests` of `rattle/compiler/encoding/tests/src/lib.rt`. I ran it under `rattle interpret` with a small harness that runs just this test, not through Bazel.

**Cause.** `key == u64::MAX` (line 192) keeps `least = key + 1` (line 195) from overflowing:

https://github.com/anthropics/rattle/blob/3237c1496bb7566637d2bacf51c67d8c984d4e56/rattle/compiler/encoding/src/keys.rt#L190-L196

It isn't unsound: the contract `result ≡ true → FindsAll` only says what `true` means. But `FindsAll` (`encoding/specs/Keys.antt:51`) holds for these keys.

**Effect.** None that shows today, as far as I can tell from the code (I haven't reproduced it end to end). Both callers use `finds_all` only to choose a faster way, and only on the ids that `core` and `std` keep in their files (`Interface::paths_in_place`). In `resolve`, `StoredPaths::agree_with` (`resolve/src/definitions/paths/stored.rt:157`) runs only from `Loaded::with_parts`, whose `.ok()?` (`resolve/src/resolver/loaded.rt:113`) turns the `IdCollision` into `None`, so the build goes on without the shared start. In `types`, `Below::finds_files` (`types/src/items/layered.rt:50`) falls back to `finds_each`. A caller that relied on the doc to refuse a file would refuse a valid one.

**Possible fix.** Compare each key with the one before it, rather than with `key + 1`; or say in the doc that a key of `u64::MAX` makes it `false`.

I know the README says Rattle isn't maintained or accepting contributions, so this is only a note in case it helps. No reply is needed; feel free to close it.

_Found and written up with Claude Code._
````
