# Proof, step A3: notes

The encoder's `encode` gives, for every `Module`, the bytes that a spec of the module gives, and `None` exactly where
the spec has no bytes. Every function that is written in `encoder/src/lib.rt` now has a contract. Only `encoder/`
changes. The body of `encode` is split into one function for each section, which is the first change of a function's
body in the proof steps; no module changes.

The work is on top of step A2 (`NOTES-proof-step-a2.md`), and has taken in `wasm-backend` at `8956df5a4` by merge,
with the upgrades' step 2 and the first proof steps of the Candid decoder. "The merge" below says what that changed
here.

## What is claimed

`encoder/specs/Module.antt`, 286 lines, gives the bytes of a module as a function of its parts:

```antt
binary imports functions table exports memory start kind custom given =
    after (Some header) [
      type_section imports functions,
      import_section imports,
      function_section (length imports) (length functions),
      table_section (length table),
      memory_section (first_pages given memory),
      global_section memory.stack_top,
      export_section exports,
      start_section start,
      element_section table,
      data_count_section kind,
      code_section functions,
      data_section kind memory.data_base memory.«data»,
      custom_sections custom
    ]
```

A part is an `Option (List ℕ)`, bytes that may not exist, and `after` gives `None` as soon as one part is `None`. A
part is `None` in these cases and no other: a length that does not fit the 32 bits that the format gives it (a
section, a function's body, a name, the data); a memory with a negative stack top, or whose size in pages cannot be
calculated in 64 bits, when the module gives no size; and an active data segment whose address does not fit an `i64`.
A section that the module does not need is `Some []`. With `specs/Numbers.antt` and `specs/Instructions.antt` this
file is what has to be read and believed.

In `encoder/src/lib.rt`:

| Function | Clause |
|---|---|
| `encode(module)` | `result ≡ specs.module_binary module.now`, which is `binary` of the module's fields |
| `module_with_table(imports, functions, table, exports, memory)` | `result ≡ specs.binary imports.now functions.now table.now exports.now memory.now None types.Active [] None` |
| `module_with(…)`, `module(functions, export, memory)` | The same with no table; and with no imports and the one export of function 0 |
| `type_section`, `import_section`, `function_section`, `table_section`, `memory_section`, `global_section`, `export_section`, `start_section`, `element_section`, `data_count_section`, `code_section`, `data_section`, `custom_sections` | `specs.outcome result out.new ≡ specs.both (Some out.old) (specs.NAME …)`: if it gives `Some`, the buffer has the spec's bytes of that section more, and it gives `None` exactly if the spec has none |
| `first_pages(given, memory)` | `result ≡ specs.first_pages given memory.now`: the size that the module gives, or else `Memory::pages` |
| `Memory::pages()` | `result ≡ specs.pages self.now` |
| `Function::body()` | `result ≡ specs.body self.now`: the declarations of the locals, the code's bytes as they are, and `end` |
| `section(out, id, contents)`, `length(out, n)` | The same form as a section's, with `specs.section id contents.now` and `specs.size n` |
| `value_types(out, types)`, `count(out, n)` | `out.new ≡ out.old ++ specs.value_types types.now`, `… ++ specs.uleb n` |
| `ValType::byte()` | `result ≡ specs.value_type self` |

**Ending and panics.** All of these end. All but six are `#[total]`, so they never panic either: `module`,
`first_pages` and ten of the thirteen section functions among them. The six say when they can panic, with
`total_if { ⊤ }` and a `panics_only_if`:

| Function | `panics_only_if` |
|---|---|
| `type_section` | `2 ^ 64 ≤ length imports.now + length functions.now` |
| `function_section` | `2 ^ 64 ≤ imports + functions` |
| `export_section` | `2 ^ 64 ≤ length exports.now + 1` |
| `encode`, `module_with`, `module_with_table` | `specs.too_many …`: one of the first and the third |

Each is a sum of counts in a `usize`. The prover knows of a slice only that its length is below 2 ^ 64, so it cannot
rule the sum out, though no memory holds as many items. A `requires` would have ruled it out and put a goal on every
caller; the clause puts none.

## What it is not

- **The specification of WebAssembly.** That `specs/Module.antt` is the binary format is not proved. It rests on
  reading the file, on the encoder's golden tests and on `wasm-tools`, which reads every module of the tests.
- **A second opinion on the code.** The spec was written from the code, section by section, and has its shape. A
  mistake that is in both is not found. What the proof adds to reading the code: the bytes are a function of the
  `Module` and nothing else, the function always ends, it gives `None` in exactly the cases above, and a later
  claim can speak about `specs.binary` without the buffers and loops of the code.
- **A valid module.** Nothing says that an index points at something: an export's function, a table's entry, the start
  function. The spec has bytes for a `Module` with the start function 7 and no functions, which WebAssembly's rules
  do not allow.
- **A reader.** Step A1 has readers for the two LEB128 forms and their round trips. Nothing like it is proved for a
  module: that the bytes give back the parts, or that two different modules have different bytes.
- **The instructions as values.** A function's code is still bytes: `specs.body` takes `it.code.bytes` as they are.
  `BACKEND.md` puts "the instructions and the module as values" in one step; this step has the module only. A type of
  instructions needs `Code::op`, `begin` and `memory` to know that their opcode is one that stands alone, which is a
  `requires` on them, and with it a goal on each of the tool's 295 calls of the three (269, 19 and 7, in
  `src/lower.rt` and `src/kept.rt`). That is the tool's proof and not the encoder's, so it is a step of its own.
  Nothing of it was tried.
- **The tool.** No function of `src/` has a contract. The tool now knows of every module that it writes that the
  bytes are `specs.module_binary` of the `Module` that it built. Nothing says that this `Module` is right for the
  program.
- **The module after `wasm-opt`.** The claim is about what `encode` returns.

## What changed in the code

A proof step must not change what the tool emits, and this one does not: every module is the same bytes ("The
checks"). But it changes bodies of functions, which steps A1 and A2 did not, so the change of `src/lib.rt` wants a
reading of its own:

- `encode` was one function of 150 lines. Its thirteen blocks are now thirteen functions that take the buffer as
  `out`, and `encode` calls them in the same order. Inside a block, `&mut out` became `out`, and the last
  `section(…)?;` became the function's result. A proof of the whole as one function would have had every loop's
  invariant and every early return in one goal; so each section has its own contract.
- The memory's size was read inside the block of the memory section, after two bytes were in that block's own buffer.
  It is read before the call now, in `first_pages`. Both are pure, so the order shows nowhere.
- `module.data == Data::Passive`, twice, is `if let Data::Passive = kind`. The derived `==` of the Rust dialect has
  no contract: the prover knows nothing of its result, and not that it ends.
- The data section's `if … else if …` is three ways that each return. With the ways joined again before the
  function's end, the default tactic left the goal open; with a return on each way it proves all three.
- The function section takes the two counts, where the block read `imports.len()` and `functions.len()`.

## The files

| File | Lines | What |
|---|---|---|
| `specs/Module.antt` | 286, new | The bytes of a module and of each part |
| `specs/Lib.antt` | 3 added | The module, and its names for `specs.NAME` |
| `src/lib.rt` | 211 added, 54 removed | The contracts, and `encode` in thirteen functions and `first_pages` |
| `proofs/Invariants.antt` | 80 added, 3 removed | An invariant for each of the ten loops |
| `proofs/Sections.antt` | 32, new | Three lemmas: one index more in the function section, and one part more in `encode`, in two forms |
| `proofs/Lib.antt` | 46 added, 3 removed | Two answers: the step of the function section's loop, and the last goal of `encode` |

The counts are against step A2's branch after its merge.

## How it went

- **A loop over a slice** has as its state the list of the items that are left. So the invariant is step A1's: what
  is written, followed by the spec's bytes for what is left, is the spec's bytes for the whole. Where an item can
  fail, both sides are bytes that may not exist: `both (Some written) (spec left) ≡ both (Some start) (spec all)`.
  With these the default tactic proves every goal of nine loops, the early returns through `?` included.
- **The import section** counts with `enumerate`. Its state is the list that is left and a count, and the invariant
  also says that the two add up to the number of imports.
- **The function section** counts over `0..functions`, so its spec recurs on a number, and the step needs a lemma that
  the tactic does not find: one index more at the end, `indices-next`, by induction.
- **`encode`** has no loop. Its early returns need no answer. Its last goal does, a chain of thirteen steps, each the
  lemma `written`: the parts so far are the buffer, a section's function gave `Some`, so the parts with that section
  are the new buffer.
- **The trial** ran about fifteen times, 3 to 11 seconds each, before it passed. Several runs stopped on a name
  only: `data` is a reserved word of AnTT, so a field of that name is written `«data»`, and an import was missing.

## The checks

On 4 cores and 15 GiB, from `rattle/`. Before the merge, against `wasm-backend` at `7a9bb2524`: all 228 modules the
same bytes, 305 of 305 tests, `tests/check.sh` with 397 `ok` and the same lines. After the merge, against
`wasm-backend` at `8956df5a4`, which was built alone for this:

| Check | `8956df5a4` | With this step |
|---|---|---|
| `bazel run //tools/wasm/encoder:wasm_encoder.dev` | | passes its trial, in 3 to 11 s |
| `bazel build //tools/wasm/encoder/...` after an edit | | passes, 22 to 46 s, with the tests and their harness's verdict |
| `bazel build //tools/wasm/...` after it | passes | passes, 80 s; it checks `mir_to_wasm_proved` again and builds every module |
| The sha256 of each module (47 of canisters, 193 of tests) | 240 | 240 of 240 the same |
| `bazel test //tools/wasm/...` | 311 of 311 pass | 311 of 311 pass |
| `tools/wasm/tests/check.sh` | 397 `ok`, no `FAILED` | 397 `ok`, no `FAILED`, the same lines |

Of the 311 tests, 32 ran again and 279 came from the cache: their inputs, the modules among them, are the same bytes.

**Not run:** `canisters/check.sh`, `canisters/measure.sh`, `canisters/vectors.sh` and `canisters/vectors-spec.sh`.
This machine has no PocketIC. The modules that they would install are the same bytes as before.

### Planted mistakes

Each was put in alone on the merged state, `bazel build //tools/wasm/encoder:wasm_encoder` was run, and the file was
put back. All 46 are refused, in 12 to 22 s each.

| Where | Mistake, one build each |
|---|---|
| `ValType::byte` | `i32` gets the byte of `i64` |
| `length` | refuses 2 ^ 32 - 1 |
| `section` | the length before the id |
| `value_types` | no count |
| `Memory::pages` | rounds down; the stack is not counted |
| `Function::body` | no `end`; each local declared with the count 2 |
| `type_section` | results before parameters; the count without the imports |
| `import_section` | every import has the type 0; the name before the module |
| `function_section` | the types counted from 0 |
| `table_section` | no room for the null entry |
| `first_pages` | the given size ignored; a given size raised to what the data need |
| `memory_section` | the flag of a 32-bit memory |
| `global_section` | immutable |
| `export_section` | the memory not counted; `MEMORY_EXPORT` is `0x03`; `panics_only_if { ⊥ }` |
| `start_section` | the id of the element section |
| `element_section` | the offset 0 |
| `data_count_section` | written for an active segment |
| `code_section` | a body without its length; `CODE_SECTION` is 11 |
| `data_section` | no check of the address; a passive segment written as an active one; an empty active segment written |
| `custom_sections` | a name without its length |
| `encode` | the element section before the start section; no data count section; a `None` of the code section ignored; version 2 in `HEADER`; the given size never taken; `panics_only_if { ⊥ }` |
| `module` | exports function 1 |
| `module_with` | a table of one entry |
| `module_with_table` | a start function; a size of one page |
| The spec | `i64` as `0x7d`; version 2; the memory's flag `0x05`; the code section before the data count section; lengths up to 2 ^ 32; a given size of 0 not taken |

Of the 46, 38 are refused with "`NAME` has goals that its tactic doesn't prove". The other 8 touch a goal that has a
written answer, the step of the function section's loop or the last goal of `encode`, and are refused because the
answer no longer fits: a fact that it names is gone, or its equation has another form. A goal that is not proved
does not by itself show that the claim is false. Here each claim is false: for some module the bytes differ, or the
code gives `Some` where the spec has no bytes.

A 47th was refused in the same way and is not counted: `encode` ignoring a `None` of `table_section`. It is no
mistake, since the table section has at most 13 bytes and is never too long, and the claim would still hold.

Before the merge 41 had been run on the step as it was on `7a9bb2524`, 40 of these 46 among them, with the same
result.

## The merge

`wasm-backend` at `8956df5a4` came in through step A2's branch, which has the contract of `Code::memory_size`. Two
files had a conflict:

- `specs/Lib.antt`: both sides added to the list of names. It keeps both.
- `src/lib.rt`: the upgrades' step 2 gave `Module` the field `pages`, a first size of the memory that is written as it
  is, and `encode` chose between it and `Memory::pages` inside the block of the memory section. This step had moved
  that block into `memory_section`. The choice is now the function `first_pages` with the spec of the same name,
  `specs.binary` has the size that a module may give as its last argument, and the three `module` functions say
  `None` for it.

The upgrades' own tests of the encoder pass as they are. A kept module, which goes through `encode` with a start
function, passive data, a custom section and `pages` of 64, is covered by the same clause as any other.

## For `BACKEND.md`

What the document says at `8956df5a4` that this step makes out of date, beyond what `NOTES-proof-step-a2.md` lists for
step A2. The mark for the step would be "(proof A3)".

| Where | What it says | What is true with this step |
|---|---|---|
| Section 0, the status | The steps of the proof end with A1, and the marks with "(proof A1)" | Step A3 proves `encode` equal to a spec of the module's bytes, and splits its body into one function for each section. No module changes. A mark for it is missing |
| Section 1, the row "The tool is in the Rust dialect, and proved only to be safe" | "Contracts of their own have only the encoder's two LEB128 writers so far" | Every function written in the encoder's `src/lib.rt` has one. No function of the tool's `src/` has |
| Section 2.5, the cost of the proved crates | "after an edit of the encoder, about 30 seconds for it and its tests", "3 to 9 seconds for its trial" | 22 to 46 seconds, and 3 to 11 for the trial |
| Section 3, the table of parts, the row `encoder/` | "`encode` takes a `Module` that names every part"; `specs/` is "LEB128 and its readers, in `specs/Numbers.antt`"; `proofs/` is "the invariants, the loops' steps and the answers to the goals" | `encode` calls one function for each section, in the format's order, and `first_pages` for the memory's size. `specs/` also has the bytes of a module, in `specs/Module.antt`. `proofs/` also has `Sections.antt`, the lemmas for the sections |
| Section 3, "What the prover checks", the point on contracts | "Contracts of their own have only `unsigned` and `signed`" | Also `encode`: its result is `specs.module_binary` of the `Module`, `None` exactly where the spec has no bytes. The three `module` functions, each section's function and each helper have the like. All end; all never panic but six, which can only where a count reaches 2 ^ 64 and say so with `panics_only_if`. That the spec is the binary format is not proved, and it was written from the code |
| The same, the next point | "No other function has a contract. So nothing is proved about a module that is written" | Of a module that is written it is proved that its bytes are the spec's for the `Module` that the tool built. Nothing is proved about that `Module`: no function of `src/` has a contract. The encoder's derived `clone`, `fmt` and `eq` have none either |
| Section 14, the point on the encoder | "with contracts on the two LEB128 writers so far" | With a contract on every function, and `encode` equal to the spec's binary form |
| Section 14, the point on a kept module | "is built through `encode`: with a start function, one passive segment, the one custom section … and `pages` of 64" | Still true. The clause of `encode` covers it: the start section, the data count section, the passive segment, the custom section and the given size are in `specs.binary` |
| Section 15, the rules | R3: "no contract weakened and no `#[total]` removed" | Nothing to add by hand. A section that is added to `encode`, left out or changed without the spec is refused by the build: among the planted mistakes are a section left out, two in the wrong order and a given size that is not taken |
| Section 18.1, the row "No theorem about a module" | "What is proved is that the tool's sources and the encoder have no undefined behaviour, and that the encoder's LEB128 writers are total and write what their spec gives" | Add: and that a module's bytes are the spec's for the `Module` value that is encoded. Still no theorem that a module keeps a program's meaning |
| Section 18.2, "Proof" | "then the instructions and the module as values with `encode` equal to the spec's binary form" | The module is done. The instructions as values are not: a function's code is bytes in the spec. This file says why, and what comes next |
| Section 19, the table of steps | Has no row for this step | A row "proof A3": `encode` equal to the spec's bytes of a `Module`, every function of the encoder with a contract, `encode` in one function for each section; no module changes; this file |

Not out of date: section 16. This step adds no test, and the counts are those of the document, 311 tests and 397 `ok`
lines.

## What comes next

Two things are open in the encoder, and either can be step A4:

- **The instructions as values.** A type of instructions in the spec with its bytes, `Code` as a list of them, and
  `op`, `begin` and `memory` with a `requires` on the opcode. It is what the lowering's claims will speak about. Its
  cost is in the tool: 295 calls get a goal. Whether the tool's tactic closes a goal about a constant opcode by itself
  decides the cost, and one trial on `mir_to_wasm_proved.dev` would show it.
- **A reader for the module.** A function of the spec that reads `binary` back into the parts, with the round trip, as
  step A1 has for numbers. It would be the first check of `specs/Module.antt` that is not a reading of the file, since
  a reader written from the format's text and not from the encoder can disagree with it.

After them, in the order of `BACKEND.md`: the instruction sequences of the operators, and a core fragment of the
lowering. `NOTES-proof-step-a2.md` has what a contract on a sequence costs in the tool.
