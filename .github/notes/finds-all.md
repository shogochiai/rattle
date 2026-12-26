# `Keys::finds_all` is false whenever a key is `u64::MAX`

A bug in Rattle's own code, found by writing tests for the paths that nothing had taken. It is written as an issue for Open Rattle, whose `main` has the same lines at `ef697fe`.

`Keys::finds_all` (`rattle/compiler/encoding/src/keys.rt:180`) is documented as "Whether the keys are distinct, and a search finds each one", but it returns `false` whenever a key is `u64::MAX`, though `find` and `position` find that key:

```rattle
let keys = Keys::new(Keys::columns(&[u64::MAX], 2));
assert_eq!((keys.find(u64::MAX), keys.position(u64::MAX)), ((0, 1), Some(0)));
assert!(!keys.finds_all()); // the doc says `true` for these keys
assert!(Keys::new(Keys::columns(&[u64::MAX - 1], 2)).finds_all());
```

With the sources of Anthropic's `main` (3237c14), this passes in `mod tests` of `rattle/compiler/encoding/tests/src/lib.rt`. I ran it under `rattle interpret` with a small harness that runs just this test, not through Bazel.

**Cause.** `key == u64::MAX` (line 192) keeps `least = key + 1` (line 195) from overflowing:

https://github.com/openrattleorg/rattle/blob/ef697fea267507c8edb82de43815672470221b30/rattle/compiler/encoding/src/keys.rt#L190-L196

It isn't unsound: the contract `result ≡ true → FindsAll` only says what `true` means. But `FindsAll` (`encoding/specs/Keys.antt:51`) holds for these keys.

**Effect.** None that shows today, as far as I can tell from the code (I haven't reproduced it end to end). Both callers use `finds_all` only to choose a faster way, and only on the ids that `core` and `std` keep in their files (`Interface::paths_in_place`). In `resolve`, `StoredPaths::agree_with` (`resolve/src/definitions/paths/stored.rt:157`) runs only from `Loaded::with_parts`, whose `.ok()?` (`resolve/src/resolver/loaded.rt:113`) turns the `IdCollision` into `None`, so the build goes on without the shared start. In `types`, `Below::finds_files` (`types/src/items/layered.rt:50`) falls back to `finds_each`. A caller that relied on the doc to refuse a file would refuse a valid one.

**Possible fix.** Compare each key with the one before it, rather than with `key + 1`; or say in the doc that a key of `u64::MAX` makes it `false`.
