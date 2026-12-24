#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# The instruction counts of section 9.2 of `SPEC-step-5.md`. It builds four modules of `generic` and of `library`: plain
# (`canister-plain`), plain after `wasm-opt -O3 --optimize-instructions`, the default path (`canister`) without
# wasm-opt, and the default path after the same `wasm-opt`, the release build. It plays the queries of
# `measure-cases.txt` on each build of `generic` and `cost` on each build of `library`, checks every result of `generic`
# against what it computes from the argument, and prints a table. It fails on a wrong result, and unless the release
# build's sort of the descending and of the shuffled 64 bytes takes at most a fifth of the plain count after `wasm-opt`.
# Then the rows of section 9.3 of `SPEC-step-6.md`, what the heap costs: the canisters `buffer` and `journal` in the
# same four builds, with instruction counts from inside the message and memory sizes from `memory` cases. They have
# no guard; each `memory` case is bounded by ten times what was measured. Last, task T10 of step 6: `journal_heap`,
# `journal` with the allocator that reuses memory, in the same four builds. It fails unless the memory after the
# third `fill` 100,000 and `clear` is the memory after the first, and the memory after the third `churn` 10 is the
# memory after the first. Step 7 adds three rounds of `spread` 20, which unmap blocks: the memory after the third is
# that after the first; and the memory after the first `fill` is at most `MEMORY_HEAP_FILLED`.
# Run it from `rattle/`, with `POCKET_IC_BIN` naming the PocketIC server and wasm-tools, wasm-opt and Cargo on the
# `PATH`.

set -uo pipefail

if [ -z "${POCKET_IC_BIN:-}" ]; then
  echo "FAILED: POCKET_IC_BIN is not set: it has to name the PocketIC server"
  exit 1
fi
here=tools/wasm/canisters
# The flags of `wasm-opt`: `-O3`, then `optimize-instructions` once more at that level, since `-O3` can end with a
# negated comparison that only that pass folds (`bench/README.md`, on `collatz`); the features that the modules use;
# and nothing that lets it assume that a trap never happens.
WASM_OPT_FLAGS=(-O3 --optimize-instructions --enable-memory64 --enable-bulk-memory)
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$HOME/.cache/rattle-wasm-runner}
bazel build --ui_event_filters=-info,-stdout,-stderr --noshow_progress //tools/wasm/canisters:all || exit 1
cargo build --quiet --release --manifest-path "$here/runner/Cargo.toml" || exit 1

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
KINDS="plain plain-opt default release"
for kind in $KINDS; do mkdir "$scratch/$kind"; done
failed=0

for name in generic library buffer journal journal_heap; do
  cp "bazel-bin/$here/${name}_plain_wasm.wasm" "$scratch/plain/$name.wasm" || failed=1
  cp "bazel-bin/$here/${name}_wasm.wasm" "$scratch/default/$name.wasm" || failed=1
  chmod u+w "$scratch/plain/$name.wasm" "$scratch/default/$name.wasm"
  wasm-opt "${WASM_OPT_FLAGS[@]}" "$scratch/plain/$name.wasm" -o "$scratch/plain-opt/$name.wasm" \
    || failed=1
  wasm-opt "${WASM_OPT_FLAGS[@]}" "$scratch/default/$name.wasm" -o "$scratch/release/$name.wasm" \
    || failed=1
done
# Each of the twenty modules is there and valid.
for kind in $KINDS; do
  for name in generic library buffer journal journal_heap; do
    if [ ! -f "$scratch/$kind/$name.wasm" ]; then
      echo "FAILED: the $kind module of $name is not there"
      failed=1
    else
      wasm-tools validate "$scratch/$kind/$name.wasm" || failed=1
    fi
  done
done

for kind in $KINDS; do
  cases="$scratch/$kind.cases"
  printf 'install generic generic -\ninstall library library -\n' > "$cases"
  while read -r method name argument; do
    echo "query generic $method $argument reply *" >> "$cases"
  done < <(grep -v '^#' "$here/measure-cases.txt")
  echo "query library cost - reply *" >> "$cases"
  "$CARGO_TARGET_DIR/release/runner" "$cases" "$scratch/$kind" > "$scratch/$kind.txt" || failed=1
done

python3 -I - "$scratch" "$here/measure-cases.txt" << 'PY' || failed=1
import sys

scratch, inputs = sys.argv[1:]
CASES = [line.split() for line in open(inputs) if line.strip() and not line.startswith("#")]
KINDS = ["plain", "plain-opt", "default", "release"]
# The inputs whose instructions for each swap are shown, and whose release count the guard bounds.
MOST_SWAPS = {"descending", "random"}


def argument(hexed):
    return b"" if hexed == "-" else bytes.fromhex(hexed)


def expected(method, data):
    if method == "sort":
        return bytes(sorted(data))
    if method in ("sum", "sum_loop"):
        return sum(data).to_bytes(8, "little")
    return bytes([max(data)]) if data else b""


def swaps(data):
    return sum(1 for i in range(len(data)) for j in range(i + 1, len(data)) if data[i] > data[j])


bad = False
counts = {}
for kind in KINDS:
    lines = [line.split() for line in open(f"{scratch}/{kind}.txt")]
    for words in lines:
        if not words or words[0] != "ok":
            print(f"FAILED {kind}: {' '.join(words)}")
            bad = True
    queries = [words for words in lines if len(words) > 4 and words[2] == "query"]
    if len(queries) != len(CASES) + 1:
        print(f"FAILED {kind}: {len(queries)} replies for {len(CASES) + 1} queries")
        bad = True
        continue
    for (method, name, hexed), words in zip(CASES, queries):
        raw = bytes.fromhex(words[-1])
        want = expected(method, argument(hexed))
        if words[4] != method or words[5] != hexed or len(raw) < 8 or raw[8:] != want:
            print(f"FAILED result ({kind}): {method} {name}: {raw[8:].hex()} instead of {want.hex()}")
            bad = True
            continue
        counts[kind, method, name] = int.from_bytes(raw[:8], "little")
    cost = queries[-1]
    if cost[4] == "cost":
        counts[kind, "cost", "-"] = int.from_bytes(bytes.fromhex(cost[-1])[:8], "little")

show = lambda n: f"{n:,}" if n is not None else "-"
print("| Method | Input | Swaps | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release | Release / plain after wasm-opt | Plain per swap | Release per swap |")
print("|---|---|---|---|---|---|---|---|---|---|")
for method, name, hexed in CASES + [["cost", "-", "-"]]:
    cells = [counts.get((kind, method, name)) for kind in KINDS]
    n = swaps(argument(hexed)) if method == "sort" else None
    ratio = f"{cells[3] / cells[1]:.2f}" if cells[1] and cells[3] is not None else "-"
    per = lambda c: f"{c / n:.1f}" if method == "sort" and name in MOST_SWAPS and n and c is not None else "-"
    label = "`cost` (whole message)" if method == "cost" else f"`{method}`"
    print(f"| {label} | {name if method != 'cost' else '64 bytes, fixed'} | {show(n)} | {show(cells[0])} | "
          f"{show(cells[1])} | {show(cells[2])} | {show(cells[3])} | {ratio} | {per(cells[1])} | {per(cells[3])} |")

for name in sorted(MOST_SWAPS):
    plain, release = counts.get(("plain-opt", "sort", name)), counts.get(("release", "sort", name))
    if plain is None or release is None or 5 * release > plain:
        print(f"FAILED measure: the release build's sort of the {name} bytes takes {show(release)} instructions, "
              f"more than a fifth of {show(plain)}")
        bad = True
sys.exit(1 if bad else 0)
PY

# Section 9.3 of `SPEC-step-6.md`: what the heap costs. The bounds of the `memory` cases, in bytes: ten times the
# largest size that any of the four builds had when this step measured them.
MEMORY_INSTALLED=12132860
MEMORY_FILLED=17375740
MEMORY_CHURNED=25240060
descending=$(grep '^sort descending ' "$here/measure-cases.txt" | cut -d' ' -f3)
for kind in $KINDS; do
  cases="$scratch/$kind.heap"
  {
    echo "install b buffer -"
    echo "query b sorted_count $descending reply *"
    echo "query b boxes_count 0100000000000000 reply *"
    echo "query b boxes_count e903000000000000 reply *"
    echo "query b squares_count e803000000000000 reply *"
    echo "query b squares_count a086010000000000 reply *"
    echo "install j journal -"
    echo "memory j max $MEMORY_INSTALLED"
    echo "update j fill_count a086010000000000 reply *"
    echo "memory j max $MEMORY_FILLED"
    echo "update j clear - reply *"
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      echo "update j fill a086010000000000 reply *"
      echo "update j clear - reply *"
    done
    echo "memory j max $MEMORY_FILLED"
    echo "install c journal -"
    echo "memory c max $MEMORY_INSTALLED"
    echo "update c churn 0a00000000000000 reply *"
    echo "memory c max $MEMORY_CHURNED"
  } > "$cases"
  "$CARGO_TARGET_DIR/release/runner" "$cases" "$scratch/$kind" > "$scratch/$kind.heap.txt" || failed=1
done

python3 -I - "$scratch" << 'PY' || failed=1
import sys

scratch = sys.argv[1]
KINDS = ["plain", "plain-opt", "default", "release"]
# The rows: a label, the case's line number in the heap cases, and the result that the reply has after its count.
le = lambda n: n.to_bytes(8, "little")
ROWS = [
    ("`buffer` `sorted`, 64 descending bytes", 2, le(64) + bytes(range(1, 65))),
    ("`buffer` `boxes`, n = 1", 3, le(0)),
    ("`buffer` `boxes`, n = 1,001", 4, le(500_500)),
    ("`buffer` `squares`, n = 1,000", 5, le(332_833_500)),
    ("`buffer` `squares`, n = 100,000", 6, le(333_328_333_350_000)),
    ("`journal` `fill`, n = 100,000 into an empty log", 9, le(100_000)),
]
MEMORY = [
    ("`journal` memory after install", 8),
    ("`journal` memory after `fill` 100,000", 10),
    ("`journal` memory after 10 times `fill` 100,000 and `clear`", 32),
    ("`journal` memory before `churn` 10", 34),
    ("`journal` memory after `churn` 10", 36),
]
bad = False
counts, sizes, cost = {}, {}, {}
for kind in KINDS:
    lines = {}
    for line in open(f"{scratch}/{kind}.heap.txt"):
        words = line.split()
        if not words or words[0] != "ok":
            print(f"FAILED heap ({kind}): {line.strip()}")
            bad = True
            continue
        lines[int(words[1].rstrip(":"))] = words
    for label, number, want in ROWS:
        words = lines.get(number)
        raw = bytes.fromhex(words[-1]) if words and words[-2] == "got" else b""
        if len(raw) < 8 or raw[8:] != want:
            print(f"FAILED result ({kind}): {label}: {raw[8:].hex()} instead of {want.hex()}")
            bad = True
            continue
        counts[kind, label] = int.from_bytes(raw[:8], "little")
    churn = lines.get(35)
    if not churn or churn[-1] != le(10 * (99_999 % 251)).hex():
        print(f"FAILED result ({kind}): churn")
        bad = True
    for label, number in MEMORY:
        words = lines.get(number)
        if words and words[-2] == "got":
            sizes[kind, label] = int(words[-1])
    for line in open(f"{scratch}/{kind}.txt"):
        words = line.split()
        if len(words) > 4 and words[4] == "cost" and words[-2] == "got":
            cost[kind] = int.from_bytes(bytes.fromhex(words[-1])[:8], "little")

show = lambda n: f"{n:,}" if n is not None else "-"
print()
print("| What the heap costs | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release |")
print("|---|---|---|---|---|")
for label, _, _ in ROWS:
    print(f"| {label} | " + " | ".join(show(counts.get((kind, label))) for kind in KINDS) + " |")
    if label.startswith("`buffer` `sorted`"):
        print("| `library` `cost`, the same sort without a heap or an argument | "
              + " | ".join(show(cost.get(kind)) for kind in KINDS) + " |")
for label, _ in MEMORY:
    print(f"| {label}, bytes | " + " | ".join(show(sizes.get((kind, label))) for kind in KINDS) + " |")
sys.exit(1 if bad else 0)
PY

# Task T10 of step 6: `journal_heap` reuses memory. The bound of its `memory` cases, in bytes: ten times the largest
# size that any of the four builds had when this task measured them.
MEMORY_REUSED=295666930
# Step 7: the memory after the first `fill` 100,000, in bytes: the largest of the four builds when step 7 measured it,
# plus 2,097,152. Each try that fails to align a segment costs 2 MiB or more.
MEMORY_HEAP_FILLED=8600932
for kind in $KINDS; do
  cases="$scratch/$kind.reuse"
  {
    echo "install h journal_heap -"
    echo "memory h max $MEMORY_REUSED"
    for round in 1 2 3; do
      echo "update h fill_count a086010000000000 reply *"
      echo "update h clear - reply *"
      echo "memory h max $MEMORY_REUSED"
    done
    for round in 1 2 3; do
      echo "update h churn 0a00000000000000 reply *"
      echo "memory h max $MEMORY_REUSED"
    done
    for round in 1 2 3; do
      echo "update h spread 1400000000000000 reply *"
      echo "memory h max $MEMORY_REUSED"
    done
  } > "$cases"
  "$CARGO_TARGET_DIR/release/runner" "$cases" "$scratch/$kind" > "$scratch/$kind.reuse.txt" || failed=1
done

python3 -I - "$scratch" "$MEMORY_HEAP_FILLED" << 'PY' || failed=1
import sys

scratch = sys.argv[1]
filled_bound = int(sys.argv[2])
KINDS = ["plain", "plain-opt", "default", "release"]
le = lambda n: n.to_bytes(8, "little")
# The line numbers of the `fill_count` cases, of the `memory` cases after each `fill` and `clear`, of the `churn`
# cases and of the `memory` cases after each `churn`; then of the `spread` cases and the `memory` cases after them.
FILLS, FILLED, CHURNS, CHURNED = [3, 6, 9], [5, 8, 11], [12, 14, 16], [13, 15, 17]
SPREADS, SPREAD = [18, 20, 22], [19, 21, 23]
bad = False
counts, sizes = {}, {}
for kind in KINDS:
    lines = {}
    for line in open(f"{scratch}/{kind}.reuse.txt"):
        words = line.split()
        if not words or words[0] != "ok":
            print(f"FAILED reuse ({kind}): {line.strip()}")
            bad = True
            continue
        lines[int(words[1].rstrip(":"))] = words
    for round, number in enumerate(FILLS, 1):
        words = lines.get(number)
        raw = bytes.fromhex(words[-1]) if words and words[-2] == "got" else b""
        if len(raw) < 8 or raw[8:] != le(100_000):
            print(f"FAILED result ({kind}): `journal_heap` `fill` {round}: {raw[8:].hex()}")
            bad = True
            continue
        counts[kind, round] = int.from_bytes(raw[:8], "little")
    for number in CHURNS:
        words = lines.get(number)
        if not words or words[-1] != le(10 * (99_999 % 251)).hex():
            print(f"FAILED result ({kind}): `journal_heap` `churn`")
            bad = True
    for number in SPREADS:
        words = lines.get(number)
        if not words or words[-1] != le(sum(k % 251 + 1 for k in range(20))).hex():
            print(f"FAILED result ({kind}): `journal_heap` `spread`")
            bad = True
    for number in [2] + FILLED + CHURNED + SPREAD:
        words = lines.get(number)
        if words and words[-2] == "got":
            sizes[kind, number] = int(words[-1])
    first_fill = sizes.get((kind, FILLED[0]))
    if first_fill is None or first_fill > filled_bound:
        print(f"FAILED memory ({kind}): {first_fill} after the first `fill`, above {filled_bound}")
        bad = True
    for what, (first, _, third) in [("`fill` and `clear`", FILLED), ("`churn`", CHURNED), ("`spread`", SPREAD)]:
        if sizes.get((kind, first)) is None or sizes.get((kind, first)) != sizes.get((kind, third)):
            print(f"FAILED reuse ({kind}): the memory after the third {what} is {sizes.get((kind, third))}, "
                  f"after the first {sizes.get((kind, first))}")
            bad = True

show = lambda n: f"{n:,}" if n is not None else "-"
print()
print("| `journal_heap`, with `heap::Heap` | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release |")
print("|---|---|---|---|---|")
for round in (1, 2, 3):
    print(f"| `fill` 100,000 into an empty log, round {round} | "
          + " | ".join(show(counts.get((kind, round))) for kind in KINDS) + " |")
for label, number in [("after install", 2)] \
        + [(f"after `fill` 100,000 and `clear`, round {r}", n) for r, n in enumerate(FILLED, 1)] \
        + [(f"after `churn` 10, round {r}", n) for r, n in enumerate(CHURNED, 1)] \
        + [(f"after `spread` 20, round {r}", n) for r, n in enumerate(SPREAD, 1)]:
    print(f"| Memory {label}, bytes | " + " | ".join(show(sizes.get((kind, number))) for kind in KINDS) + " |")
sys.exit(1 if bad else 0)
PY

if [ $failed = 0 ]; then
  echo "ok measure"
fi
exit $failed
