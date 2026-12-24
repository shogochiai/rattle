# The runner

The runner plays a file of cases against canisters in PocketIC; the comment at the top of [`src/main.rs`](src/main.rs)
has the forms of a case, and `../check.sh` and `../measure.sh` run it. These notes are on how it compares a reply with a
pattern, `$ANY` standing for any value, on how it splits a line, and on the words of an upgrade that keeps the memory.

## A text never stands for `$ANY`

The runner writes each `$ANY` of an expected reply as the text `"\00$ANY"` before it parses the reply, and `fits`
takes that text for any value. A pattern could spell the same text itself, `"\00$ANY"` or `"\u{0}$ANY"`, and it was
then a wildcard too: `("\00$ANY", $ANY)` fitted `("wrong", 7 : nat)`. Now `matches_pattern` parses the pattern
twice. The first time each `$ANY` is written as another text, `"\00$NOT_ANY"`, so a text equal to the stand-in can only
be one the author wrote, wherever the `$ANY`s stand: the pattern is then refused. The second time each `$ANY` is the
stand-in, and the texts equal to it must be as many as the `$ANY`s; where fewer, a `$ANY` stood where no value can, in
a field's or a variant's name or as a blob's bytes, and the pattern is refused with a message that says so. A first
version only counted, and a `$ANY` in a label's place could balance a written stand-in:
`(record { $ANY = 1 : nat }, "\00$ANY")` fitted `(record { "\00$ANY" = 1 : nat }, 42 : nat)`.

Refusing rather than comparing such a text as the text it is: a stand-in that no text can spell would need a value
outside Candid's text form. The text is a NUL character then `$ANY`, which no case needs; an error says so plainly,
and a case that wants it can write it another way. A pattern without `$ANY` is compared as written, so there the text
is an ordinary one. Tests: that pattern, the `\u{0}` spelling, one inside a record, the label and blob corners,
a `$ANY` in a field name's place alone, and the wildcard tests as before.

## Bytes in a pattern, and what follows a word

**A `vec` pattern and a blob.** A reply's `vec nat8` is decoded to a blob, and `fits` had no rule for a `vec` pattern
against one: `(vec { $ANY; $ANY })` did not fit `(blob "ab")`. It now fits byte by byte. `(vec { 97 : nat8; $ANY })`
even stopped the runner: `fits` compared the two as printed, and `candid` prints a `vec` that starts with a `nat8` as a
blob and panics at an element that is something else. A pattern that has parts (`opt`, `vec`, `record`, `variant`) is
now never printed; against a value of another kind it doesn't fit. A pattern without `$ANY` is compared as printed, so
there a `vec` that starts with a `nat8` and has an element that is none is refused with an error. No reply has one.

**What follows a word.** `words` and `reject_text` skipped the byte after a word without looking at it. After a `)`
that need not be a space: `(x)é` panicked, and the `y` of `(x)y` was lost. Now only a space is skipped, and anything
else starts the next word. The line is split there, not refused, because the text of a `reject` may have it:
`query c f - reject 5 (x)é` expects the text `(x)é`. Elsewhere the extra word usually makes a line that is no case,
which fails: `query c f (x)y reply (1 : nat)`.

## An upgrade that keeps the memory

Step 0 of the upgrades that keep a canister's state. The Internet Computer hands a canister's Wasm memory to the new
module only when the upgrade asks for it, with `wasm_memory_persistence = keep` among the flags of `install_code`, and
only to a module with the custom section `icp:private enhanced-orthogonal-persistence`. The runner could not ask.

**`keep` and `replace`.** An `upgrade` case takes one of the two words after its argument, and sets the flag to it.
With neither the flag is not set, as before, and the call is the one that the case made before. The words of a case
come in one order, `[keep | replace] [skip_pre_upgrade] [refused TEXT]`, each at most once: one order is one way to
write a case, and `refused` stays last because its text is the rest of the line. A word out of its place makes a line
that is no case, and the runner now says so before it upgrades anything. It used to upgrade first and look at the
last words after: `upgrade c m - skip_pre_upgrade keep` would then have upgraded without `keep`, another upgrade than
the author meant, and the cases after it would have met a canister in a state that no line explains.

**`refused *`.** `*` alone is any message, as it is in a `reject` case. `refused` without a text already passed for
any message, since every message contains the empty text; that is unchanged.

**`status ID module MODULE`.** It passes when the hash of the installed module in the canister's status is the SHA-256
of `MODULE.wasm` in the directory of modules. An upgrade that is refused leaves the module that was there, and one
between two modules with the same methods can't be told from its replies alone; this case tells. The hash needs the
crate `sha2`, which `pocket-ic` already depends on, in the version that `Cargo.lock` already had: the lock file has one
line more, and nothing new is downloaded.

**What the cases show.** [`../kept.wat`](../kept.wat) and [`../kept_b.wat`](../kept_b.wat) are two modules written by
hand with that section, and the section `kept` of [`../cases.txt`](../cases.txt) upgrades between them and
`handmade`. [`../wrong-cases.txt`](../wrong-cases.txt) has cases that are wrong, and `../check.sh` compares what the
runner prints for them with [`../wrong-expected.txt`](../wrong-expected.txt): a `status` that names another module, an
upgrade that is refused where the case expects none or another text, one that succeeds where the case expects a
refusal, and the words in another order. The unit test `upgrade_flags_come_in_one_order` is on the order alone.
