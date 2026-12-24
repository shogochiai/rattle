# Upgrades that keep state, step 1: the encoder's new parts

The encoder can now write the four things that a module needs to keep its memory across an upgrade: a start
function, a passive data segment with its data count section, `memory.init`, and custom sections. The tool does not
use them yet, so no module that it builds has changed.

## Where the step stands

The line of work is a canister that keeps its main memory across an upgrade (`wasm_memory_persistence = keep`), with
persistent statics matched by name. The steps, in order:

| Step | What |
|---|---|
| 0 | The runner: `keep` and `replace` on an `upgrade` case, a refusal with any text, a `status` case |
| 1 | The encoder: custom section, passive data and data count, `memory.init`, start section. **This step** |
| 2 | `--kept`, strict: two areas of memory, a start function, a record with one stamp over the writable statics |
| 3 | Statics matched by name: an address table, statics added and dropped |
| 4 | The author declares what persists |
| 5 | A fingerprint of each persistent type, and a check of the pointers in it |
| 6 | The ledger keeps its memory |
| 7 | The four `ic0.stable64_*` imports, a writer and a reader |

Step 0 was built after this step, on the same branch: [`NOTES-upgrades-step-0.md`](NOTES-upgrades-step-0.md). Step 1
does not need it.

## What changed

All of it is in the crate `wasm_encoder`.

- `Module` holds every part of a module: the five that `module_with_table` takes, and `start`, `data` and `custom`.
  `encode(&Module)` gives the bytes. `module_with_table` is now `encode` of a `Module` with no start function, active
  data and no custom section, and `module` and `module_with` call it as before. The tool still calls
  `module_with_table`.
- `start: Option<u32>` is a function's index, imports included. It becomes the start section, number 8, between the
  export section and the element section. The engine calls that function when it has instantiated the module. The
  encoder does not check the index or the function's type.
- `data: Data` says how the data of `Memory` reaches the memory.
  - `Data::Active` is what there was: one active segment at `data_base`, and no data section without data.
  - `Data::Passive` writes one passive segment, which has no address: the engine places nothing, and the module's
    code copies from the segment. The segment is there even without data, so that `memory.init` is always valid.
    The data count section, number 12, comes with it, after the element section and before the code section: a
    module whose code names a data segment is not valid without it.
- `Code::memory_init()` is `memory.init` from data segment 0 into memory 0. On a 64-bit memory it takes the target as
  an `i64`, then the offset in the segment and the length as `i32`.
- `custom: &[Custom]` are custom sections, each a name and bytes. They come last, in the order given.
- `Memory::pages` is as it was. With passive data, `data_base` only says how large the memory has to be.

Not there, because nothing needs it yet: `data.drop`, more than one data segment, a custom section before the last
standard section, and a minimum memory size other than what the data and the stack need.

## Tests

**The encoder's unit tests**: 15, of which 4 are new.

- `golden_module_with_start` holds a module of 177 bytes with every new part, byte for byte.
- `parts_of_a_module`: without a new part the bytes are those of `module_with_table`. A start function adds three
  bytes just before the code section, and nothing else. Passive data adds the data count section there, and the data
  section loses the six bytes of its address. Custom sections follow everything else, in the order given.
- `order_with_a_table`: with a table, the order is start, element, data count, code. Passive data without bytes is
  still one segment; active data without bytes is no section.
- `memory_init_instruction`: the four bytes `fc 08 00 00`.

**A run outside the encoder.** `tests/encoded.rt` is a small native program that writes the golden module to a file,
and the rule `encoded_wasm` runs it. `tests/check.sh` has five new lines for that module, as written and after
`wasm-opt` with the release flags:

- `ok encoded` and `ok encoded (wasm-opt)`: `wasm-tools validate` accepts it, and `wasmtime run --invoke main` gives
  47. The start function copies bytes 1 and 2 of the segment `07 2a 05 09` to 8 bytes after the data's base, and
  `main` adds those two and the byte at the base: 42 + 5 + 0. Without the start function it gives 0. With an active
  segment the start function traps, because the engine drops an active segment once it has placed it.
- `ok encoded parts` and `ok encoded parts (wasm-opt)`: the text of the module has a start function, `memory.init`,
  a data segment without an address and none with one, and both custom sections with their bytes.
- `ok encoded bytes`: `tests/encoded.wat` is the same module as text, and `wasm-tools parse` gives the encoder's 177
  bytes for it. So another encoder agrees on every byte of the new parts.

`wasm-opt` 133 keeps all of it. The one thing it takes away is the global, which this module never reads: 177 bytes
become 166.

**The new checks fail where they should.**

- Six changes to the encoder, one at a time, each made unit tests fail: the start section under number 9; no data
  count section; the data count section after the code; the passive segment written with kind 0; `memory.init` with
  second byte 9; a custom section without its name's length.
- `check_parts` fails on a module of the tool (`statics`: "the module has an active data segment"; `primes`: no start
  function) and on four variants of the golden module written as text: other bytes in `note`, no start section, no
  `icp:private` section, active data.
- On the encoder as it was, with the tests of this step, neither check builds: `bazel test` of the encoder and
  `tests/check.sh` both stop at ``error: nothing named `Custom` is in scope``, and the same for `Data`, `Module` and
  `encode`.
- On the whole tree as it was, with only `tests/check.sh` of this step: 392 ok lines, then
  `FAILED encoded: the module encoded.wasm is not there`, and status 1. A copy of `encoded.wasm` that an earlier
  build had left in `bazel-bin` was deleted first: the script takes a module that is there for one that was just
  built.

## What this does not show

- No canister uses the new parts, so PocketIC has seen none of the encoder's bytes for them. What PocketIC 15.0.0 does
  with a start function, passive data, `memory.init` and the custom section was measured before this step, on
  modules written as text, for the design report of this line of work. That report is not in the repository. Step 2
  brings the first canister with these parts, and its cases.
- `wasm-opt` kept one small passive segment whole. A large one with long runs of zeros may be split into several
  segments, with `memory.fill` between the copies. That keeps the meaning, and step 2 has to check it on a real
  module.

## Same bytes

`bazel build //tools/wasm/...` builds 227 modules on this branch: the 226 of the branch's base (`wasm-backend` at
880a53442) and `encoded.wasm`. All 226 have the bytes they had at the base.

The 222 dumps (`dump` and `dump-plain` of the 95 programs, `dump-canister` and `dump-canister-plain` of the 16
canisters) were taken with the tool of the base and with the tool of this branch. All are the same text, and none
prints an error.

## Checks at the tip

| Check | Result |
|---|---|
| `bazel test //tools/wasm/...` | 305 pass. The 26 that depend on the tool or the encoder ran again; the others came from Bazel's cache |
| `tests/check.sh` | 397 ok, 0 failed: the 392 of the base and the five `encoded` lines |
| `canisters/check.sh` | 1310 ok, 0 failed, as at the base |
| `canisters/measure.sh` | not run |

Tools: `wasm-tools` 1.264.0, `wasmtime` 51.0.2, `wasm-opt` 133, PocketIC 15.0.0.

Size: 95 lines more in the encoder, and about 350 lines of tests: 168 of unit tests, the program `encoded.rt`, its
text form, its rule, and the new part of `check.sh`.

## For `BACKEND.md`

- **Section 14.** The encoder can write three more sections, and only when a `Module` asks: start (8), after the
  export section; data count (12), between the element and the code section, only with passive data; custom (0),
  last. With passive data, the data section holds one passive segment, also when the data is empty. The sentence
  "There is no start section, no data-count section and no custom section" is still true of every module that the
  tool builds.
- **Section 14,** on what the modules use beyond Wasm 1.0: `memory.init` is in the encoder. No module of the tool has
  it yet.
- **Section 16.4.** `tests/check.sh` also checks `encoded.wasm`, a module from the encoder alone: valid, 47 from
  `main`, and every new part there, as written and after `wasm-opt`; and the same bytes as `wasm-tools parse` gives
  for `encoded.wat`.
- **Section 16.4,** on a module that is missing: a script only sees whether the file is there. A module that an
  earlier build left in `bazel-bin` passes for one of this build. This was so before the step.
- **Section 16.5.** The counts are 305, 397 and 1310.
