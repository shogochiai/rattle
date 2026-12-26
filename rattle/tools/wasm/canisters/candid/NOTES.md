# The Candid crate

`candid` decodes a message's argument and encodes a reply in Candid, for the canisters of this package. It is proved: no
input makes it trap or loop, what it writes for a value is that value's Candid form, and a message it wrote is read
back as the same values, if it is at most 16 MiB long and within the decoder's budget: four values for each byte and
1,024 more, which a list of 2,000 `null`s exceeds. [`../../README.md`](../../README.md) says how to use it, and [`../candid_demo.rt`](../candid_demo.rt) is a
canister that does; its cases are in [`../cases.txt`](../cases.txt).

| Where | What |
|---|---|
| `src/lib.rt` | the code and its contracts |
| `specs/Lib.antt` | what a message's bytes are, and what the getters give |
| `proofs/` | the proofs |
| `round_trip/` | a crate of its own that joins the contracts: write, then read back |

`encode` succeeds exactly where the values have a Candid form, and refuses all others ("What the encoder refuses").

**What isn't proved.** That a message is at most 16 MiB long and its cost within the decoder's budget are hypotheses of
`round_trip`, and it has no others but that the values have a Candid form. Which
error a refusal gives is in the code, not the contracts. The crate reads and writes no floats, and takes a `nat` or an
`int` only if it fits in 64 bits.

That a message with another table of types than the expected one is read correctly isn't proved either: types in another
order or unused, extra or missing fields, a `nat` for an `int`, a value that doesn't fit its `opt`. The contracts of
`Decoder` give the values only for a message written with the expected table, as `encode` writes it. For any other they
say that it doesn't trap or loop; what it is read as is only tested, against Candid's conformance vectors.

The crate was written with an ICRC-1 ledger, on another branch, and the sections follow its steps there, named S4a to
S4b3 (S4 of the proof of that ledger). "Bites" are mistakes planted in the code or a proof, one at a time, to see that
the proofs refuse them.

## Proved total (S4a)

The crate is marked `#![total]`, with `//library/alloc` as its only dep and a twin `candid.unproved` without proofs, to
compare modules; `:candid` in `../BUILD.bazel` is an alias of it. Total means that no input, of any length or content, makes
a function trap, panic, overflow, index out of bounds or loop for ever: each loop has a measure, each recursive
function a size, and every `+`, `-`, `<<`, `as` and index is a goal that is proved. The claim is only that; what the
decoder gives and what the encoder writes is S4b, from the next section on. The crate has no axiom, no `unsafe` and no unproved part.

**What it took.** 38 loops, in 80 functions, each with an invariant (most say that the counter stays at most its bound) and a
measure; sizes for the five recursive functions, which all count the depth down from `MAX_DEPTH`: `skip` and
`put_value` 65 − depth, and `decode`, `decode_opt` and `attempt`, which call one another in that order at one depth
and `attempt` calls `decode` one level deeper, 3 × (65 − depth) + 2, + 1 and + 0. Four contracts on private
functions: `byte` ensures that a byte it gives moved `at` by one within the input, and kept the input
(`skip_number`'s measure is the bytes left); `fixed_size` ensures at most 8; `put_little_endian` requires a size of
at most 8; `decode_opt` and `attempt` require a depth of at most 64, which `decode` has checked before it calls
them. The default tactic proves every goal of S4a.

**What changed in the code**, each giving the same answer for every input:

- Sums of an index and an offset that nothing bounds (`first + k` of a record's or variant's fields in `find`,
  `item` and seven callers of `field_at`, which now takes the two apart; `i + k` in `is_utf8`) use `checked_add`. A
  sum past `usize::MAX` gave an index out of every vector, so `None` or `NoSuchValue` as before.
- Bit casts between `u64` and `i64` use `cast_signed` and `cast_unsigned`, which `as` stood for; an `as` is a goal
  that the value fits. `!(n as u64)` of a negative `n` is `(!n) as u64`, the same number. `as u8` of a wider value
  takes `& 0xff` first.
- `writable` and `code` are one function, `type_code`: `code` cast a table's index to `i64`, which needn't fit, and
  every caller ran `writable` just before it. An index above `i64::MAX` is refused with `NoSuchValue`; no table has
  that many entries.
- The two closures of `map_err(|_| Error::BadType)` are two methods, `wire_shape` and `wire_field`.
- `add_fields`' insertion sort starts at `first`, not `first + 1`: the first pass moves nothing, and `len + 1`
  can't be shown to fit. `arguments` reads `self.arguments.len()` once before its second loop. The sign extension
  of `int8` to `int32` tests `bits > 0` before `bits - 1`; `fixed_size` gives at least 1 there, which its contract
  doesn't say.

### The proofs bite (S4a)

| Change | Refused at |
|---|---|
| `find` indexes `first + k` again | `impl-Types-find`: `first + k` may overflow |
| `skip` without its depth check | `impl-Decoder-skip`: its size doesn't go down |
| `put_unsigned` shifts by 0 instead of 7 | `put_unsigned`: the measure doesn't go down |
| `signed` gives `value as i64` | `impl-Decoder-signed`: the cast needn't fit |
| `wire_shape` unwraps instead of answering `BadType` | `impl-Decoder-wire_shape`: `#![total]` |

## The numbers read back (S4b1)

The first step of S4b, decode(encode(v)) = v: every reader of a number inverts its writer. `specs/Lib.antt` says what
the bytes are, and the contracts say that the writers append exactly them and that the readers, at a position where
they are, give the number back and move past them:

| Bytes (`specs/Lib.antt`) | Writer ensures | Reader ensures, if `drop at input` starts with them |
|---|---|---|
| `uleb n`: unsigned LEB128 | `put_unsigned`: `out.new ≡ out.old ++ uleb value` | `unsigned`: `Ok v` for every `v < 2 ^ 64`; `size`: `Ok n` for a count `n ≤ length input` |
| `sleb z`: signed LEB128, by the sign | `put_signed`: `out.new ≡ out.old ++ sleb value` | `signed`: `Ok z` for every `z` in `i64` (`fits64`) |
| `le size n`: `size` bytes, least significant first | `put_little_endian`: `out.new ≡ out.old ++ le size value` | `little_endian`: `Ok v` for every `v < 2 ^ (8 size)`, `0 < size ≤ 8` |
| `uleb (length bs) ++ bs` | `put_bytes` | `size`, then `take` and `part`; `counted-bytes` joins them |

Each reader also ensures `at` moves on by the length of the bytes, and the input stays. `byte()` now says which byte it
gives (`ensures reads`), `take()` and `part()` what they give.

What it took: 924 lines of AnTT, 59 lemmas in `lemmas/Leb.antt` and `lemmas/Sleb.antt` and 18 answers to goals in
`proofs/Lib.antt`, and new invariants for the loops of `put_unsigned`, `put_signed`, `put_little_endian`,
`put_bytes`, `unsigned`, `signed` and `little_endian`. The readers' invariants hold the number still to read
(`v / 2 ^ shift`, `floor_div z (2 ^ shift)`) and what the bits read so far come to (`value + v / 2 ^ shift * 2 ^ shift ≡
v`, `value ≡ modulo z (2 ^ shift)`, `value ≡ v / 2 ^ (8 i)`). Signed LEB128 is the long one: the first byte of `sleb z` is
`modulo z 128` for both signs, one byte takes `modulo` and `floor_div` from `s` bits to `s + 7`
(`mod-split`: `m % 2 ^ (s + 7) ≡ m % 2 ^ s + m / 2 ^ s % 128 * 2 ^ s`), the last byte sets the bits above it to ones
when the number is negative, and at shift 63 only the sign is left.

No code changed in this step: only contracts, a `0 < size` hypothesis in `little_endian`'s (`take(0)` past the end refuses, and every
fixed size is 1 to 8 bytes), and a count's bound `n ≤ length input` in `size`'s. No axiom.

The proofs bite. Each of these is refused:

| Change | Refused in |
|---|---|
| `uleb` stops below 127, not 128 | `put_unsigned` |
| `sleb_pos` stops below 65, not 64 | `put_signed` |
| `le` takes the second byte first | `put_little_endian` |
| `unsigned` refuses a top bit of 1 at shift 63 (`low > 0`) | `unsigned`, on the bit |
| `signed` extends the sign only below shift 63, not 64 | `signed`, at shift 56 to 63 |
| `signed` puts the sign at bit 62 | `signed` |
| `little_endian` shifts by 7 | `little_endian` |
| `put_bytes` skips the first byte | `put_bytes` |

(the two code bites on `unsigned` and `signed` with their goals' names carried over, so that the proof, not a name,
refuses them)

## Tables and values read back (S4b2)

The second step of S4b: a whole message is read back. `specs/Lib.antt` says what a message's bytes are, from the
table of types and the values as trees over node indices:

- `enc fuel types ty values node`: the bytes of the value at `node`, and its cost (the values the decoder makes for
  it), by the shape of `ty`, in this step for a principal, a blob (`vec nat8`), an option and a record; the sections
  below add the other kinds. Where `enc` is `None`, the contracts below, which hold under `enc … ≡ Some` or
  `args_from … ≡ Some`, say nothing;
- `header_bytes types args`: `DIDL`, the table's entries (`entries_from`, with each record's or variant's fields by
  `fields_from`) and the arguments' codes (`codes_from`);
- `args_from types args values nodes`: the arguments' bytes, each by `enc 65`.

The writers ensure they write exactly these: `put_value` writes `enc`'s bytes, and `encode` gives
`Ok (header_bytes ++ args_from)`. The readers ensure, at a position where these bytes are, that they read them back:

| Reader | Ensures, if the bytes are there |
|---|---|
| `decode` | on a wire type equal to the wanted one, a node whose value `enc` writes as the same bytes, at the same cost, within the budget; the values only grow |
| `type_ref`, `fields`, `header` | on a `Readable` table: the table and the argument types as they were written |
| `Decoder::new` | a decoder past the header, holding them; a budget of 4 values a byte plus 1024, for inputs up to 16 MiB |
| `arguments` | when the wire's types are the expected ones: nodes written as the same argument bytes, and no byte left |

`Readable` says what the decoder's checks need of a table: each record's and variant's fields follow those of the
entries before it, and their ids rise and have 32 bits. The builders keep a table `Readable`: `opt`, `vec` and `blob`
always, `record` and `variant` when the ids they are given are distinct, since `add_fields` now ensures that it
appends the fields sorted (the insertion sort is proved: every field up to `k` but the moving one rises, and the
moving one is below those after it; `lemmas/Sort.antt` has what a swap does). `hash` ensures it computes `hash_of`,
and `field` that it makes the field so named. That the names of a canister's own records hash to distinct ids is for that
canister to show; `specs.nodup` and `Distinct` are there for it.

`round_trip` in `candid/round_trip/` joins the contracts: values written by `encode` and read
back by `Decoder::new` and `arguments` are written as the same bytes, at the same cost (for messages up to 16 MiB within
the budget). That the getters give the same values is the section on the getters. It is a crate of its own: in `candid` it gave
`encode`, `Decoder::new` and `arguments` a second caller, which changed what the compiler inlines in a canister that
calls them once. No canister depends on it.

**What is not covered.** The budget, `cost ≤ length * 4 + 1024`, is a hypothesis of `round_trip`, not shown from the
message.

**What it took.** 4,909 lines of AnTT and contracts: 66 lemmas, most in `lemmas/Header.antt`, `Sort.antt` and
`Build.antt`, more in `Tables.antt`, 93 answers to goals in `proofs/Lib.antt`, and 46 new contracts. No axiom.

**What changed in the code:** nothing in `candid` but contracts; `round_trip` is new code in its own crate. Hypotheses
in the contracts, each a fact of every use: the table is `Readable` (no longer asked: "Which tables `encode` takes"), the ids a record is given are distinct, the
message is at most 16 MiB and its cost within the budget, and `decode` is called on equal wire and wanted types.

The proofs bite. Each of these is refused:

| Change | Refused in |
|---|---|
| `add_fields` sorts down (`<` for `>`) | `add_fields` |
| `add_fields` never moves a field to `first` | `add_fields` |
| `hash` multiplies by 224 | `hash` |
| `id_at` gives 1 past the end | `id_at` |
| `Decoder::new` leaves out the 1024 spare values | `Decoder::new` |
| `header` checks for `DIDM` | `header` |
| `arguments` decodes at depth 1 | `arguments` |

## Null, bool and the numbers read back (S4b3a)

The first part of S4b3. `enc` now also gives the bytes of null, a bool and every integer type, by `prim_bytes`:

| Type | Bytes | If |
|---|---|---|
| `null` | none | |
| `bool` | 0 or 1 | |
| `nat` | `uleb n` | `n < 2^64`, as every `Nat` the table holds |
| `int` | `sleb z` | `z` fits 64 bits |
| `nat8` to `nat64` | `le size n` | `n` fits `size` bytes |
| `int8` to `int64` | the low `size` bytes of `z`'s two's complement | `z` fits `size` bytes, signed |

A value out of range has no bytes, as `put_value` refuses it. Each costs the decoder one value.

- `put_value` writes these bytes, in each case of its match.
- `primitive_value` has a second contract, `prim`: where these bytes are and the wire's type is the wanted one, it reads them back as a node holding the same value, past exactly those bytes. For `int8` to `int32` that proves the sign extension: the bits above the sign are filled when it is set (`proofs/Fixed.antt`, by size, since `omega` takes powers as literals).
- `decode` gives, for these types as for the others, a node that `enc` writes as the same bytes at the same cost, so `round_trip` covers every value made of them, principals, blobs, options and records.

New contracts on unchanged code: `Values::null`, `boolean`, `nat` and `int` say what node they add; `fixed_size` gives `size_of` the type; `largest` is `2^(8 · size) − 1`; `little_endian` keeps the decoder's other fields.

The proofs bite. Each of these is refused:

| Change | Refused in |
|---|---|
| `put_value` writes a bool as 1 for false | `put_value` |
| `put_value` refuses `n = largest(size)` | `put_value` |
| `put_value` writes an extra byte after an `int` | `put_value` |
| `primitive_value` reads 0 as true | `primitive_value` |
| `primitive_value` takes the sign from the wrong bit | `primitive_value` |
| `primitive_value` fills from one bit too high | `primitive_value` |
| `largest` is one less | `largest` |
| `fixed_size` of `nat16` is 4 | `fixed_size` |

## Variants (S4b3, second part)

`enc` now gives a variant's bytes: the case's index (`uleb`), then its field's value, at a cost of one more than the value's. A case past the variant's count, or one whose field the table lacks, has no bytes.

- `put_value` is proved to write these bytes.
- `decode` reads them back. Where the message's type is the wanted one, it reads the index, finds the case among the wanted fields by its id, reads the value as that field's type, and adds a node `Variant(case, value)` that `enc` writes as the same bytes at the same cost. So `round_trip` covers values with variants in them.
- Finding the case needs the variant's field ids in order, as for a record's fields. `WellFormed` now asks this of variants too; `Readable`, which `Types::record` and `Types::variant` keep, already gave it, so `round_trip`'s hypotheses are unchanged.
- To read the index as a `usize`, `size` has a second contract, `word`: an index below `2^usize_bits` is read whole. The index is below the variant's count, which is a `usize`.
- New contract on unchanged code: `Values::variant` says what node it adds.

The proofs bite. Each of these is refused:

| Change | Refused in |
|---|---|
| `put_value` writes the case's index plus one | `put_value` |
| `put_value` writes the value as the first case's type | `put_value` |
| `decode` gives every value case 0 | `decode` |
| `decode` refuses the last case | `decode` |
| `decode` looks for the case among all but the last field | `decode` |

## Text and UTF-8 (S4b3, third part)

`enc` now gives a text's bytes: its length (`uleb`), then the bytes, at a cost of one, where the bytes are UTF-8. A text whose bytes aren't UTF-8 has none.

- **UTF-8.** `specs.utf8` follows Unicode's table of well-formed byte sequences (Table 3-7): `lead` gives, for a first byte, how many bytes follow and the bounds of the second, and `follows` checks those. `is_utf8` is proved to answer exactly `utf8` (`proofs/Utf8.antt`, and its loops' invariants in `proofs/Invariants.antt`).
- `put_value` is proved to write a text's bytes.
- `primitive_value` has a third contract, `text`: where the length and UTF-8 bytes are, it reads them back as a text node whose bytes are those. `decode` uses it, so `round_trip` covers values with texts in them.
- New contract on unchanged code: `is_utf8`.

Bites: each of these is refused, but one:

| Change | Refused in |
|---|---|
| `is_utf8` lets `0xED` be followed by `0xA0`–`0xBF` (surrogates) | `is_utf8` |
| `is_utf8` lets `0xC0` and `0xC1` start a character (overlong) | `is_utf8` |
| `is_utf8` lets `0xF4` be followed by `0x90`–`0xBF` (past U+10FFFF) | `is_utf8` |
| `is_utf8` checks one continuation byte too few | `is_utf8` |
| `is_utf8` steps one byte at a time | `is_utf8` |
| `is_utf8` applies the second byte's bounds to the third | `is_utf8` |
| `primitive_value` makes a text a blob | `primitive_value` |
| `put_value` doesn't check that a text is UTF-8 | **accepted**, then |

The last was a limit of `put_value`'s contract, which then spoke only of values that `enc` writes. A later contract
closes it: see "What the encoder refuses".

## Lists (S4b3, fourth part)

`enc` now gives a list's bytes, a `vec T` that isn't a blob: its count (`uleb`), then each item's bytes in turn, at a
cost of one and the items' costs (`specs.enc_items`). A list whose item type is `nat8` has none: the decoder reads a
`vec nat8` as a blob, never as a list, so no list of `nat8` reads back as one. `put_value` wrote such a list all the
same; it now refuses it ("What the encoder refuses").

- `put_value` is proved to write a list's bytes. Its loop's invariant: what it has written, then what `enc_items`
  gives for the items from `k` on, is the whole value.
- `decode` is proved to read a list back. Its loop's invariant: the items before `k` are read (`specs.ItemsRead`: each
  item node encodes, in the values so far, to the original item's bytes), and what is left of the input is the other
  items' bytes. Then `Values::list` appends the node, and the items encode alike in the new values.
- The count fits: each item costs one at least, so a list's count is below its cost, and so below the budget, which
  is a `usize`. `decode`'s check of the count against the budget never refuses a list that `enc` encodes.
- New contract on unchanged code: `Values::list`, as `Values::record`'s.
- Every proof that splits on how `enc_value` encodes (`Matches`) has a ninth case, a list.

Bites: each of these is refused.

| Change | Refused in |
|---|---|
| `put_value` writes half the count | `put_value` |
| `put_value` writes item 0 at every place | `put_value` |
| `put_value` writes each item twice | `put_value` |
| `put_value` writes nothing for a list of two | `put_value` |
| `decode` reads one item too few | `decode` |
| `decode` makes the items a record | `decode` |
| `Values::list` records a count of 0 | `Values::list` |

## Reserved (S4b3, fifth part)

`enc` now gives a `reserved`'s bytes: none, whatever its value, at a cost of two. Two, because the decoder spends one
in `decode` and one more in `skip`, which it calls to pass over the wire's value; under `decode`'s hypotheses the
wire's type is `reserved` too, so `skip` reads nothing.

- `put_value` is proved to write nothing for a `reserved`.
- `decode` is proved to read it back as a `reserved` node, which encodes to the same: no bytes, a cost of two.
- New contract on unchanged code: `skip`'s `reserved`, for a wire type whose shape is `reserved`: it reads nothing and
  spends one. Its proof needed no lemma.
- Every proof that splits on how `enc_value` encodes (`Matches`) has a tenth case, `reserved`; `prim-back` takes one
  more hypothesis, that the type isn't `reserved`.

Bites: `skip` reading a byte for a `reserved` is refused in `skip`, and `put_value` writing a byte for one is refused
in `put_value`. `decode` calling `skip` twice is refused too, but at a name in the proof that moved, so that bite
says little.

## Empty (S4b3, sixth part)

`empty` has no values, so `enc` has no bytes for it, and that is exact rather than a gap: there is nothing to round
trip. What there is to prove is the other side, that the decoder never makes a value of it.

- New contract `empty` on `decode`: where the wanted type's shape is `empty`, the result is an error.
- New contract `empty` on `primitive_value`, which it rests on: for a wanted `empty`, the result is an error.
- Both are proved with no lemma. In an `opt`, an `empty` still reads as null; that is `decode_opt`, and unchanged.

Bites: `primitive_value` making a null for an `empty` is refused in `primitive_value`; `decode` passing the wire's type
for the wanted one to `primitive_value` fails `decode`'s `empty` goal, among others. Letting a mismatched type through to
`primitive_value`'s `match` is accepted, rightly: its `empty` arm refuses too.

## The floats, refused (S4b3, seventh part)

This library reads and writes no `float32` or `float64`: there is no float value, `type_code` has no code for them,
and the decoder answers `Unsupported`. The refusal is proved, rather than floats added: no canister
here uses them. So `enc` has no bytes for a float, and now:

- New contract `float` on `decode`: where the wanted type is a float, the result is an error.
- New contract `float` on `primitive_value`, which it rests on, and on `put_value`: the encoder refuses one too.
- All three are proved with no lemma. That the type table refuses them was already proved: `type_code` gives none.

Every kind of value is now covered, by a round trip or by a proved refusal.

Bites, each failing its `float` goal: `primitive_value` making a null for a `float32`; `put_value` writing nothing
for a `float64`; `decode` passing the wire's type for the wanted one to `primitive_value`.

## The getters (S4b3, last part)

`round_trip` says that values written and read back are written as the same bytes, and that they are the same values, as
far as the getters can tell.

- Each getter has a contract that says what it gives for a node: `as_bool`, `as_nat`, `as_int`, `as_opt`, `count` and
  `as_variant` (`as_bytes`, `item` and `get` had theirs). `field` gives the item in the place of the field so named, and
  `Types::case` the place of the case so named, where the ids rise. The builders `text`, `blob`, `principal` and `none`
  say what they add, as the others did. All are proved with no lemma.
- `Same` says that two nodes of a type give the same through the getters, down to their last parts: numbers, truth
  values and bytes are equal; both options are there or neither; lists and records have the same count, and variants
  the same case, with parts that are `Same`. Of a `reserved` it says nothing, as it has no value to tell.
- `enc-same` (`lemmas/Same.antt`): two values of one type written as the same bytes are `Same`. It is proved for bytes
  with anything after them, as a value's bytes have to end where they end: `uleb`, `sleb` and fixed-size numbers are
  each shown to be read in one way only.
- `Decoder::arguments` has a new contract `same`: under the hypotheses of `reads`, each argument read back is `Same` as
  the one written. `round_trip` has it too. It is `arguments`' contract because one crate can't use another's proofs.

Bites, one in each of seven functions, all refused: `as_bool` negating, `as_nat` giving 0, `as_opt` giving nothing for
a null, `count` giving the first index, `as_variant` swapping its two numbers, `field` giving the first item, and `blob`
starting at 0. A false step planted in `enc-same`, the two variants' items swapped, is refused too.

## `record_named` (S4b3)

`record_named` builds a record from fields given by name, in any order, so a canister needn't know the
fields' sorted places. Its contract is `fills`: where the names given are the record's fields, each once (`Fills`),
it gives a new record, and the item in each field's place is the node given under that field's name (`Filled`).

Names are compared by their hash, as Candid does, so two names with one hash count as one. A node can't be the greatest
`usize`, the mark of an empty slot; no node is, as memory can't hold that many, but the contract asks it, since a node
is only a number here. A caller may so use `unwrap_or(usize::MAX)` for a
build that failed: the record around it is then refused.

`fills` says nothing of names that don't fit: that a missing or unknown one is refused is in the code, not the contract.

Bites, all refused: storing the entry's place instead of its node, storing it at the entry's place instead of the
field's, taking 0 for the mark of an empty slot, reading the first entry each time, and two slots for each field. The
unchanged code passes the same trial.

## Every empty `vec` is a blob

The decoder read an empty `vec` as a blob only when its element type was `empty`. Candid's coercion of values says
more: vectors coerce pointwise, so an empty `vec T` coerces to every `vec` type, `vec nat8`, a blob, among them. It
is a rule about the value, not subtyping of the types: `vec bool` isn't a subtype of `vec nat8`. Now an expected `vec nat8` takes a
`vec nat8`, or an empty `vec` of any type, as a blob of length 0 (`inner == Type::Nat8 && (have == Type::Nat8 ||
count == 0)`). A `vec T` with items is still a blob only if `T` is `nat8`; in an `opt` it is then null.

- Cases: `reverse` of an empty `vec bool`, `vec nat`, `vec int`, `vec record { .. }` and `vec empty` gives a blob of
  length 0; of `vec { true }` it is refused.
- Proofs: one changed. In `decode`'s case of a `vec` (`proofs/Lib.antt`), the branch where the test fails had
  three ways, now two: the test has one disjunct fewer. Nothing else changed.

## What the encoder refuses

The contracts of `encode` and `put_value` said what they write where the spec has bytes, and nothing where it has none,
so a missing check would have passed the proofs. Each now has the converse too, `only`: when `encode` succeeds, there
is a type and a node for each argument, the types and the values have a Candid form, and the message is that form. So
`encode` refuses exactly what has none:

- a text that isn't UTF-8, a principal of more than 29 bytes, a number out of its type's range;
- a value of another shape than its type, a record with another number of fields, a case that the variant hasn't;
- a node, an item or a type that isn't there, and values nested more than 64 deep;
- a list at `vec nat8`;
- a table of types with a record or a variant that has one id twice (the next section).

**The list is a change of the code.** `put_value` wrote a list of `nat`s at `vec nat8`, and the decoder read it back as
a blob: a value that goes out as one kind and comes back as another. It now gives `Mismatch`: a `vec nat8` is built
with `blob`. No canister here builds such a list, so no case has one; the proof holds this refusal.

How it is proved:

- `specs.Written o` says that `o` is `Some`. `proofs/Refusals.antt` has, for each part of a message, that the whole is
  `Written` if its parts are.
- Each loop's invariant has one more part: if what is left is `Written`, the whole is. At the loop's end nothing is
  left, which takes no bytes and so is `Written`.
- `as_bytes` and `type_code` have the converse too, and `part` that the bytes it gives are inside.

Bites. Each keeps the check and makes its test wrong, and is refused; the unchanged code with another comment passes
the same trial.

| Change | Refused in |
|---|---|
| the check for `vec nat8` asks for `nat16` | `put_value` |
| the UTF-8 test turned round | `put_value` |
| principals of up to 30 bytes | `put_value` |
| any `nat8` to `nat64` up to 2^64 | `put_value` |
| an `int8` to `int64` up to the unsigned range | `put_value` |
| negative numbers down to twice the range | `put_value` |
| the variant's case may be one too many | `put_value` |
| a record may have more fields than its type | `put_value` |
| more nodes than types | `encode` |
| `part` gives the bytes there are, if fewer than asked | `part` |

For the second and third the proof was changed to the new name of the fact that the test gives, so that it is the claim
that fails, not the name.

The cases hold some of the refusals as well: the demo's `encode` method hands the encoder values that it must refuse (a
lone `0xFF`, a surrogate, an overlong `0xC0 0xAF`; 30 bytes; 256 at `nat8`, 2^32 at `nat32`; 128 and -129 at `int8`,
2^31 at `int32`) and values at the edge that it must encode (a valid text, 29 bytes, 255 at `nat8`, -128 at `int8`).

## Which tables `encode` takes

The decoder refuses a record or a variant whose ids don't rise, as Candid asks. `Types::record` and `variant` sort
the fields they are given, but two of one id, `position(0, ...)` twice or two names of one hash (`name_save_send` and
`name_left_tag`), stay two, and `encode` wrote a message that no decoder takes. It now gives `BadType`. It checks two
things in its loop over the table:

- each record's or variant's ids rise;
- the layout: the fields of each start where those of the entries before it end, and none is left over. The builders
  make no other, and `Types`' fields are private, so this refuses nothing that a caller can build. It is there for the
  proof. It gives `BadType` too.

`specs.laid` is that test in the spec, and `header_bytes` has bytes only where it holds; `header_parts` is what it was
before. So `encode` still succeeds exactly where the spec has bytes. `lemmas/Table.antt` proves that `laid` and
`Readable`, what the decoder's proofs ask, are the same (`laid-readable`, `readable-laid`).

**`Readable` is gone from the contracts a caller sees.** `round_trip` and `Decoder::new` asked for it, and now follow
it from the header having bytes. `Decoder::new` also gives `WellFormed`, which `arguments` asks for. The builders keep
a table `Tabled` (`laid` holds), `record` and `variant` still if the ids they are given are distinct: that is now only
what a caller needs to show that `encode` won't refuse, not to trust what it wrote.

Bites, each refused in `encode`; the unchanged code with another comment passes the same trial: equal ids pass; an id
of 0 refused, or one next to the last; fields that start late, or early; the running count halved; fields left over;
the test for left-over fields turned round. The demo's `encode` method has three cases: two fields 0, two names of one
hash, both refused, and the fields 1 and 0, encoded in their order.

## `func`, `service` and types of later versions, skipped

The decoder refused any message with such a type in its table, even one that nothing used. It now reads the entry and
skips its values, as Candid asks: `Entry::Foreign` and `Shape::Foreign` stand for the three kinds.

- **In the table.** A function's types must be in the table, it has at most one annotation, `query`, `oneway` or
  `composite_query`, and a `oneway` function no results. A service's names are UTF-8 and rise, byte by byte, and each
  method is a function; as its entry may come later, `header` collects the methods' indices and `functions` checks them
  after the last entry. A type of a later version has a code below -24 and says how long it is. Anything else is
  `BadType`. No type of a later version has to be refused for its kind: the length is always there. A code of more than
  64 bits is a number out of range, which is this library's limit.
- **Values.** A service is a principal, a function a principal and a name, a value of a later type a count of bytes, a
  count of references and the bytes. An opaque reference, a first byte of 0, is `BadValue`, as for a `principal`.
- **Where a `principal` is expected**, a service gives its principal: Candid has `service` below `principal`. Without
  it an `opt principal` would quietly become `null`.
- **Expected by a method**, these types are still not supported: `Types` can't build one. `encode` answers
  `Unsupported` for a table with one, and the spec has no bytes for it.

**Proved**: that none of this traps or loops, and that a message written by `encode` is read back as before, which no
contract had to change for. `functions` has the one new contract, that it accepts when there are no methods. What the
new code reads isn't proved; the cases of `candid_demo` and the conformance vectors test it.

Eleven faults planted in it, one at a time, are each caught by those cases, and the code with another comment passes: a
`oneway` function with a result taken; `composite_query` refused; names in any order, or two equal ones, or not UTF-8,
taken; the methods' types not checked, or a service taken for one; a service not read as a principal; a function
without its name; a later type's bytes left; and code -24 taken for a later type. The vectors catch seven of them.

## Contracts for the proofs of a canister

What the ledger's proof asks of this crate beside the round trip. Only contracts and proofs: no code changed.

| On | Ensures |
|---|---|
| `Types::record`, `Types::variant` | the new fields are `sorted` of the ones given: in the order of their ids, equal ids in the order they came in |
| every builder of `Values`, and `record_named`'s `Ok` | the node is below 2^64 - 1, which `Fills` asks of a value |
| `position`, `Values::new`, `Error::text` | what they give: the field, no values, `error_text` |

- `sorted` computes on closed lists, so a caller can look up a field of its own table by `refl`. `proofs/Order.antt`
  proves that the loops of `add_fields` give it: a field that moves down past larger ids is `insert`.
- The node's bound needs no check in the code. `Vec`'s length has a bound by its items' size, and the prover knows it
  after the `push`.
- Another crate's proofs can't import `proofs/`, so the lemmas about `enc`, `Readable` and `Tabled` are now in
  `lemmas/`, imported as `Rattle.candid.specs.Lemmas.Tables` and so on. `Distinct.antt` is new there: `nodup` fields are
  `Distinct`.

Refused, one at a time: a sort that swaps equal ids too; an `insert` that puts a field before those of its id; another
text for an error; a bound of 1,000 on the nodes.

## What any message means, specified (F1)

The contracts above speak of messages that `encode` writes. `specs/Message.antt` says what any message gives a receiver,
whatever its table and however its numbers are padded: the first step towards proving that the decoder reads other
encoders' messages. It has three parts, after the functions of the formal
model in Candid's repository:

- `read_message`: the header and the values at the message's own types, as trees (`Tree`), or `None`;
- `fit_args`: these values at the types that the receiver expects. `Misfit` turns into `null` at an `opt`, and
  `Undefined` doesn't;
- `HoldsAll`: the nodes of a `Values` hold these trees. A list of `nat8` may be a `Blob` or a `List`.

`received` is the first two together. It differs from the model in form:

- A record's or variant's fields go by their places in the type, as in `Values`, not by their ids.
- `reserved`, a missing option and `null` are three trees, where the model has one value, since the decoder gives three
  different nodes.
- Reading and fitting have fuel, a number of levels, where the model has relations. `received-more`
  (`proofs/Message.antt`) proves that a message which gives trees gives the same ones with more fuel.
- At an option without an end, `type T = opt T`, a `nat` fits at no fuel (`endless-undefined`). The decoder refuses
  it by its depth limit.
- The types that the crate can't express, `func`, `service` and later ones, can be sent but not expected.

It reads what the decoder refuses: numbers of any size and any padding, and floats, as their bytes.

`../vectors-spec.sh` checks it against the conformance vectors in Candid's repository: each vector becomes an equation
that the proof checker computes, 2,104 with a value and 6,329 refused, in 6 s. All hold. Of the others, 2,522 expect a
type that the crate doesn't have, and 433 are ones that Candid calls costly and gives no answer for. The vectors aren't in
this repository, so `proofs/Message.antt` has examples of its own, fourteen messages accepted or refused, which every build computes.

Faults planted in the specification, one at a time:

| Change | Vectors | Own examples |
|---|---|---|
| the sign of an `int` starts at 65, not 64 | refused | refused |
| an `opt` turns `Undefined` into `null` | refused | refused |
| a missing `nat` counts as `null` | refused | refused |
| a variant keeps the message's case number | refused | refused |
| bytes after the last argument are allowed | refused | refused |
| a `nat` doesn't fit an `int` | refused | refused |
| a record may have one id twice | refused | refused |
| a service's method may have a type that isn't a function | **pass** | refused |
| only a comment, as a control | pass | pass |

The service's method needs its own example because no vector has such a message. What `Holds` says is
tested by one example only; the vectors don't reach it.

## Numbers and primitive values, read as specified (F2)

The first readers of the decoder are proved against that specification, for every input and not only for `encode`'s:
`byte`, `take`, `unsigned`, `signed`, `size`, `skip_number`, `little_endian`, `skip_text`, `skip_principal` and
`primitive_value`. Two relations say it (`specs/Message.antt`, last part):

- `Means result r rest`: with `Ok v`, the specification reads `v` and leaves `rest`, the input from the new place on. With
  an error, it reads nothing, or the error is one of a limit: `Range`, `TooDeep`, `TooMany`, `Unsupported`. The error is
  never `Mismatch` or `Missing`, which an `opt` turns into `null`.
- `Gives` is the same for a value at an expected type. Its node holds what was read and fitted. `Mismatch` comes only
  for a value that is a `Misfit`, or where nothing can be read.

So a number may be padded: `unsigned` gives its value or `Range`, and `skip_number` skips any. At a limit the contract says
only that the error is `Range`, not when: a decoder that gave `Range` for every number would satisfy these clauses. The older
clauses exclude that for `encode`'s bytes. `within` says that the place never passes the input's end.

No code changed. The proofs are in `proofs/Meaning.antt` and `lemmas/Numbers.antt`. The definitions that both
specifications need are in `specs/Basics.antt` now; `specs/Lib.antt` still exports them. Contracts name the specification
as `specs.message`.

Planted faults that the checker refuses, by a proof that no longer holds:

| Change | Where |
|---|---|
| bits above the 64th are dropped, not refused | `unsigned` |
| the flag of more bytes is another bit | `skip_number` |
| a `bool` of 2 is `true` | `primitive_value` |
| a `nat` over 2^63 at an `int` gives `Mismatch` | `primitive_value` |
| a wrong type gives `BadType` | `primitive_value` |
| a skipped text isn't checked | `skip_text` |
| a principal of 30 bytes; another first byte; text that isn't UTF-8; a sign from 63 on | the specification |

## The header, read as specified (F3)

For every message, `Decoder::new` reads the table and the argument types that the specification reads (`read_header`), and
stops at the same byte. Where it gives an error, the specification reads no header, or the error is one of a limit. That
covers `type_ref`, `fields`, `type_refs`, `foreign`, `functions`, `comes_before`, `header` and `new`: the table of `opt`,
`vec`, `record`, `variant`, `func`, `service` and types of later versions, the order of fields and of methods, the
annotations of a function, and that each method of a service is a function of the table.

- `Reads result r P rest` (`specs/Message.antt`) is `Means` for a function that gives something else than what `r` reads:
  `P` says how the two go together. `fields` gives a range of the table's fields, `foreign` a kind and more methods.
- `fields` and `header` give up early where more entries are announced than bytes are left. That is no limit of its own:
  each entry takes a byte at least (`ids-long`, `types-long`, `entries-long` in `lemmas/Reading.antt`), so the
  specification reads nothing there either.
- As before, the contract doesn't say when an error is one of a limit. The next sections cover `skip` and
  `decode`; `arguments` has no such contract yet.

No code changed. The proofs are in `proofs/Headers.antt`, in `proofs/Lib.antt` for the loops that already had one, and in
`lemmas/Reading.antt`.

Planted faults that the checker refuses, by a proof that no longer holds:

| Change | Where |
|---|---|
| the length of the name before isn't kept; a method's index is another number | `foreign` |
| annotation 4 instead of 3; the code of `principal` read as a later type | `foreign` |
| the id before isn't kept; a wrong field gives `Mismatch` | `fields` |
| a variant is kept as a record | `header` |
| an empty name comes before an empty one; equal ids; `oneway` with results; a later type from another code; methods of any entry; another magic; a `vec` read as an `opt` | the specification |

## Values skipped as specified (F4)

For every message, `skip` passes over the value that the specification reads (`read_value`), and stops at the same byte.
Where it gives an error, the specification reads no value there, or the error is one of a limit. That covers every type a
message can have, at the 65 levels that the decoder allows.

- `Skips result r rest` (`specs/Message.antt`): `Ok` is that `r` reads some value and leaves `rest`. An error may be one
  that an `opt` turns into `null`, as `Mismatch` for a value of type `empty`: the specification reads nothing there, and
  `attempt`, which skips the value again, gets the same error.
- The loops over a vector's items and a record's fields keep what is left after the whole value the same as what is left
  after the rest of the items (`rest_of`), so they don't name the values already passed.
- A signed number is skipped as an unsigned one: both end at the same byte (`sleb-rest`).
- `wire_shape` and `wire_field` ensure exactly what the table has, or `BadType`; `spend`'s error is one of a limit.

The contract doesn't say when an error is one of a limit, and not that the value fits the type a receiver expects: the
next section has that for `decode`, `decode_opt` and `attempt`.

No code changed. The proofs are in `proofs/Skips.antt` and `lemmas/Skipping.antt`.

Planted faults that the checker refuses, by a proof that no longer holds:

| Change | Where |
|---|---|
| a variant's case, or a record's field, is always the first; a vector's first item isn't skipped; a later type's references aren't skipped | `skip` |
| an empty budget gives `BadValue` | `spend` |
| a `bool` may be 2; a `func` without a method's name; a `service` read as a text; an `opt` without its value; a later type without its references; `empty` has a value; a record read from its second field on | the specification |

## Values read as specified (F5, F6)

For every message, the node that `decode` gives holds the value that the specification reads and fits to the expected type
(`read_value`, then `fit`), and `decode` stops at the same byte. Where `decode` gives an error, one of these holds: the
specification reads no value; or the error is one of a limit; or it is `Mismatch` or `Missing`, and the value that the
specification reads doesn't fit. So where the specification has a value, the decoder gives that value or an error of a
limit. `decode_opt`, `attempt` and `default` have the same contract at their part.

- `Gives` (`specs/Message.antt`) says this. `Stands` does for `default`, where a field is missing.
- The contract is about a receiver's table that is `Sound` (`specs/Lib.antt`): each type in it names types that the table
  has, and the ids of a record's or variant's fields rise. The table of the message is `WellFormed`. Both are
  hypotheses here. The next section shows the second, and gives a caller what it needs for the first.
- `attempt` turns only `Mismatch` and `Missing` into `null`. With either, the specification may also read no value; then
  `skip`, which comes next, fails too, and `attempt` gives its error.
- The decoder allows 65 levels, and after an `opt` that doesn't fit it skips the value one level deeper than it read it. So
  the contract takes one level of fuel more than `skip`'s.
- A record's fields come in the message's order, and stand in the slots of the expected ones. The loop over them keeps
  what each slot holds (`Slots` in `lemmas/Fitting.antt`), and the loop after it what is still missing (`Filling`).
- A blob is read in one piece where the specification reads as many `nat8` (`blob-read` in `lemmas/Shapes.antt`).
  Where the receiver expects one, `fit` gives a `Tree.Blob`: see "An expected blob is a blob".
- `find` ensures exactly the place that the specification finds.

Not covered (`arguments` is in the next section):

- When an error is one of a limit: a decoder that gave `TooMany` for every message would keep this contract. The
  contracts for messages that `encode` writes, and the vectors, exclude that.
- That `attempt` gives back the nodes and the budget of a value that didn't fit. The contract holds without either.

No code changed. The proofs are in `proofs/Decodes.antt` and `proofs/Options.antt`, in `proofs/Lib.antt` for the loops that
already had one, and in `lemmas/Fitting.antt`, `lemmas/Holding.antt` and `lemmas/Shapes.antt`.

Planted faults that the checker refuses, by a proof that no longer holds:

| Change | Where |
|---|---|
| the position isn't put back after a misfit | `attempt` |
| an empty `opt` gives `reserved`; a value of another type isn't put in an `opt` | `decode_opt` |
| a wrong blob length; a node goes to the first slot; the first field's default for each missing one; the message's case number; an unknown case gives `BadValue`; every field has the first one's type | `decode` |
| a missing `null` gives `Absent` | `default` |
| the field after the one with the id | `find` |
| a misfit in an `opt` isn't `null`; an `opt` drops its value; a missing `null` is a misfit; the message's case number; a record's fields from the second on; a service doesn't fit a principal; a `nat` at an `int` stays a `nat`; a value at `reserved` is kept | the specification |

These are refused too, but at a name or a case in the proofs that moved, so they say less: every error in an `opt` gives
`null`; `Missing` doesn't; the values aren't cut back; a service at a principal is a mismatch; a list of one item of any type is
a blob; an unexpected field isn't skipped. A change of a comment passes, in the code and in the specification.

## A whole message read as specified (F7)

For every message, the nodes that `arguments` gives hold the trees that the specification has for the receiver
(`received`: the header, each argument read and fitted, defaults for missing ones, extra ones skipped, and no byte left
over). Where it gives an error, the specification has no trees, or the error is one of a limit.

- `Decoder::new` ensures that it gives the header that the specification reads, or an error where there is none or at a
  limit. `Decoder::arguments` ensures `Takes` of `taken`, which is `received` from the arguments on (`specs/Message.antt`).
  `takes-received` in `lemmas/Taking.antt` joins the two for a caller.
- `new` now ensures too that the message's table is `WellFormed`: no caller has to show anything about a table that comes
  in a message.
- The receiver's table still has to be `Sound`, and the expected types ones that it has. That is a hypothesis because it
  isn't so for every table that `Types` can build: a caller can name an entry that isn't there, use an id twice, or name
  an entry that it adds later, as a recursive type does.

What a caller has to show it (`lemmas/Sound.antt`):

- `tabled-sound`: a table that is `Tabled` and `Closed` is `Sound`. The builders keep it `Tabled`, a record or variant
  if its ids differ.
- Each builder also keeps the table `Closed`, if the types that it is given are ones that the table has after it.
- A table whose entries name one another is `Closed` only once it is whole. For one that is written out, `closes` tests
  that by computing, and `closes-closed` takes `refl`. `list-sound` there does this for `opt record { nat; list }`.

The two loops of `arguments` keep `Left`: the trees so far, and what the rest of the message gives after them, are the
whole.

Not covered: when an error is one of a limit, as above. No canister's proof uses these contracts yet.

No code changed. `proofs/Table.antt` is now `lemmas/Table.antt`, as callers need its lemmas. The answers are in
`proofs/Arguments.antt`, and in `proofs/Lib.antt` for the first loop.

Refused, by a proof that no longer holds: bytes left over accepted; the last extra argument not skipped; an argument read
as the expected type; the first argument read each time. In the specification: bytes left over accepted; no error of a
limit; trees for a refused message; the expected types taken for the sent ones; a `closes` that passes an unknown type, or
doesn't look at a `vec`'s. Refused too, but at a name that moved, so they say less: an error for a missing argument, and one
for an extra argument. A change of a comment passes, in the code and in the specification.

## An expected blob is a blob

Where a receiver expects a `vec nat8`, the node that it gets is a `Blob`, at any depth: also in an `opt` or a record.
Before, the contracts allowed a `List` node there too, so a caller that reads only a blob's bytes couldn't show that it reads
every blob that was sent.

- `fit` gives `Tree.Blob p` at an expected `vec nat8`, and `Tree.Vec` at every other `vec` (`as_list` in
  `specs/Message.antt`). Only a `Blob` node with the bytes `p` holds the first, and only a `List` node the second. A blob as
  it was sent is still a `Tree.Vec` of numbers: `read_value` doesn't know what is expected.
- The type decides, not the items: an empty list, of any type, is an empty blob at `vec nat8` and a list at `vec nat`.
- `decode` reads item by item only where the expected type isn't `nat8`, or where it is and a list with items has another
  type. In the second case no item fits, so the loop never ends with a value (`stays-list` in `lemmas/Shapes.antt`).
- `../vectors-spec.sh` expects `Tree.Blob` at every `vec nat8` of the vectors.

No code changed. Refused, by a proof that no longer holds: a text node for a blob; a blob that starts at another byte.
Refused too, but at a name or a case that moved, so they say less: an empty list of another type that stays a list; an
empty blob as a list; an empty list as a blob at any type. In the specification: an expected blob that stays a list; a blob at `vec nat16`; a blob without its bytes; a
blob held by a text. A change of a comment passes, in both.

## Checks

No contract or proof changes a module: at each step the ledger's module over `candid.unproved` was the same bytes, on
the default path and the plain one. Proving the crate total (S4a) changed code: a transfer of the ledger then took about
4,700 instructions fewer, and its module was 200 bytes larger.

`../vectors.sh` reads the messages of the conformance vectors in Candid's repository with this decoder, 8,746 of
11,388, in 11 s. No message is read as another value than the vector's, and none is read that has to be refused. The
others ask for a `func`, a `service` or a type of a later version. `../vectors-expected.txt` has the counts. The decoder
refuses 136 messages that Candid reads: with a float where one is expected (116); with a number that takes more than 64
bits, or more bytes than those need (19); and one that reaches the depth limit before it fails to fit an `opt`. Before
the types below were read it refused 188 more.

On this branch, with `wasm-backend` at 8956df5a4 merged and each stage's wall time: `bazel test //tools/wasm/...` 311 pass
(9 s, most of them cached); then at the same time `tests/check.sh` 397 ok (34 s) and `canisters/check.sh` 2179 ok (96 s).

The demo's modules before `wasm-opt`, by the changes of the code:

| Change | Default path | Plain path |
|---|---|---|
| before | 305,690 | 265,069 |
| a list at `vec nat8` refused | 306,446 | 265,203 |
| the table checked | 307,226 | 265,584 |
| three more cases in the demo itself | 308,362 | 266,672 |
| `func`, `service` and later types skipped, and the demo's `who` | 322,299 | 273,996 |

## For `BACKEND.md`

It has what this crate's first readers and `vectors-spec.sh` need. New on this branch:

- The whole decoder is proved against the specification of a message, not only its first readers: values (F5, F6), and
  `Decoder::new` and `arguments` for a whole message (F7). A caller has to show that its own type table is `Sound`; the
  crate has the lemmas for that. When an error is one of a limit is not covered.
- No canister's proof in `wasm-backend` uses this yet.
