#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Runs each test program's WebAssembly module in wasmtime, and checks it against expected.txt and traps.txt, in four
# builds. The release build comes first, without a mark: the module of `compile`, which runs the compiler's MIR
# optimizer, after `wasm-opt -O3 --optimize-instructions`. Then the same module without wasm-opt, marked ` (no
# wasm-opt)`, and the module of `compile-plain`, without the MIR optimizer, before and after wasm-opt, marked ` (plain)`
# and ` (plain, wasm-opt)`. Run it from `rattle/`. It runs outside Bazel's sandbox, so that it finds wasm-tools,
# wasmtime and wasm-opt.

set -uo pipefail

if ! command -v wasm-opt > /dev/null; then
  echo "FAILED: wasm-opt is not on the PATH: it is part of Binaryen"
  exit 1
fi

bazel build //tools/wasm/tests:all || exit 1

out=bazel-bin/tools/wasm/tests
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
failed=0

# The flags of `wasm-opt`: `-O3`, then `optimize-instructions` once more at that level, since `-O3` can end with a
# negated comparison that only that pass folds (`bench/README.md`, on `collatz`); the features that the modules use;
# and nothing that lets it assume that a trap never happens.
WASM_OPT_FLAGS=(-O3 --optimize-instructions --enable-memory64 --enable-bulk-memory)

# check_result NAME LABEL MODULE EXPECTED: the module returns EXPECTED from `main`, or traps with `unreachable` if
# EXPECTED is `trap`.
check_result() {
  local name=$1 label=$2 module=$3 expected=$4
  if ! wasm-tools validate "$module" 2> "$scratch/errors"; then
    echo "FAILED $name: invalid module: $(head -n 1 "$scratch/errors")"
    failed=1
    return
  fi
  wasmtime run --invoke main "$module" > "$scratch/output" 2> "$scratch/errors"
  local status=$?
  if [ "$expected" = trap ]; then
    if [ $status = 0 ]; then
      echo "FAILED $name: returned $(cat "$scratch/output") instead of trapping"
      failed=1
      return
    elif ! grep -q -F unreachable "$scratch/errors"; then
      echo "FAILED $name: failed without the unreachable trap: $(grep -v -i warning "$scratch/errors" | head -n 1)"
      failed=1
      return
    fi
  elif [ $status != 0 ]; then
    echo "FAILED $name: exited with $status: $(grep -v -i warning "$scratch/errors" | head -n 1)"
    failed=1
    return
  elif [ "$(cat "$scratch/output")" != "$expected" ]; then
    echo "FAILED $name: printed $(cat "$scratch/output") instead of $expected"
    failed=1
    return
  fi
  echo "ok $label"
}

# check_trap NAME LABEL MODULE TEXT: a trap passes when wasmtime fails and says the expected text, such as
# `unreachable` for the stack check.
check_trap() {
  local name=$1 label=$2 module=$3 text=$4
  if ! wasm-tools validate "$module" 2> "$scratch/errors"; then
    echo "FAILED $name: invalid module: $(head -n 1 "$scratch/errors")"
    failed=1
    return
  fi
  wasmtime run --invoke main "$module" > "$scratch/output" 2> "$scratch/errors"
  if [ $? = 0 ]; then
    echo "FAILED $name: returned $(cat "$scratch/output") instead of trapping"
    failed=1
  elif ! grep -q -F "$text" "$scratch/errors"; then
    echo "FAILED $name: trapped without saying $text: $(grep -v -i warning "$scratch/errors" | head -n 1)"
    failed=1
  else
    echo "ok $label"
  fi
}

# staged NAME LABEL MODULE: the module is there; if it isn't, the build lost it, and that fails.
staged() {
  if [ -f "$3" ]; then
    return 0
  fi
  echo "FAILED $2: the module $1.wasm is not there"
  failed=1
  return 1
}

# run_pass DIR MARK: each module DIR/NAME.wasm, with the label NAME followed by MARK. Every name of expected.txt and
# traps.txt is tested, or fails.
run_pass() {
  local dir=$1 mark=$2
  while read -r name expected; do
    staged "$name" "$name$mark" "$dir/$name.wasm" \
      && check_result "$name$mark" "$name$mark" "$dir/$name.wasm" "$expected"
  done < "$out/expected.txt"
  while read -r name text; do
    staged "$name" "$name$mark" "$dir/$name.wasm" && check_trap "$name$mark" "$name$mark" "$dir/$name.wasm" "$text"
  done < "$out/traps.txt"
}

# collect SUFFIX DIR: copies each built module `NAME${SUFFIX}.wasm` to DIR/NAME.wasm. The loop runs in this shell, so
# that a copy that fails sets `failed`.
collect() {
  local suffix=$1 dir=$2 name
  mkdir -p "$dir"
  while read -r name _; do
    if ! cp "$out/${name}${suffix}.wasm" "$dir/$name.wasm" 2> "$scratch/errors"; then
      echo "FAILED $name: can't stage ${name}${suffix}.wasm: $(head -n 1 "$scratch/errors")"
      failed=1
    fi
  done < <(cat "$out/expected.txt" "$out/traps.txt")
}

# optimise FROM TO MARK: each module of FROM after `wasm-opt`, in TO. A module that wasm-opt refuses fails.
optimise() {
  local from=$1 to=$2 mark=$3
  mkdir -p "$to"
  for module in "$from"/*.wasm; do
    local name
    name=$(basename "$module" .wasm)
    if ! wasm-opt "${WASM_OPT_FLAGS[@]}" "$module" -o "$to/$name.wasm" 2> "$scratch/errors"; then
      echo "FAILED $name$mark: wasm-opt refused it: $(head -n 1 "$scratch/errors")"
      failed=1
    elif [ ! -f "$to/$name.wasm" ]; then
      echo "FAILED $name$mark: wasm-opt wrote no module"
      failed=1
    fi
  done
}

collect _wasm "$scratch/default"
collect _plain_wasm "$scratch/plain"
optimise "$scratch/default" "$scratch/release" ""
optimise "$scratch/plain" "$scratch/plain-opt" " (plain, wasm-opt)"

# The release build.
run_pass "$scratch/release" ""

# The default path without wasm-opt.
run_pass "$scratch/default" " (no wasm-opt)"

tool=bazel-bin/tools/wasm/mir_to_wasm

# A crate's MIR files, and then the page runtime's that are not among them, as the rules of `defs.bzl` pass them.
crate_mir_files() {
  bazel cquery --output=starlark --starlark:expr='" ".join([f.path for f in providers(target)["//bazel:rules.bzl%CrateInfo"].mir.to_list()])' "$1" 2> /dev/null
}
mir_of() {
  local own
  own=$(crate_mir_files //tools/wasm/tests:$1)
  [ -n "$own" ] || return 0
  { echo "$own"; crate_mir_files //tools/wasm/runtime:wasm_runtime; } | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' '
}

# The first line of a dump counts the instances. They count what this tool instantiates, so they are on the plain path:
# on the default path the compiler's optimizer has already inlined and dropped most of them.
while read -r name count; do
  first=$("$tool" dump-plain "$name" $(mir_of "$name") 2> /dev/null | head -n 1)
  case "$first" in
    "instances: $count of "*) echo "ok instances ($name)" ;;
    *)
      echo "FAILED instances: $name: $first instead of $count instances"
      failed=1
      ;;
  esac
done < "$out/instances.txt"

# The same input gives the same bytes, on both paths.
for program in primes statics closure; do
  mir=$(mir_of "$program")
  for path in default plain; do
    if [ $path = default ]; then
      command=compile mark="" built="$out/${program}_wasm.wasm"
    else
      command=compile-plain mark=", plain" built="$out/${program}_plain_wasm.wasm"
    fi
    if [ -n "$mir" ] && "$tool" $command $program "$scratch/first.wasm" $mir \
      && "$tool" $command $program "$scratch/second.wasm" $mir && cmp -s "$scratch/first.wasm" "$scratch/second.wasm" \
      && cmp -s "$scratch/first.wasm" "$built"; then
      echo "ok determinism ($program$mark)"
    else
      echo "FAILED determinism ($program$mark): two runs of $command didn't give the bytes of the built module"
      failed=1
    fi
  done
done

# A helper target of a crate names the same crate: `gcd.baseline` has the module of `gcd`, on both paths.
for suffix in _wasm _plain_wasm; do
  mark=$([ $suffix = _wasm ] || echo ", plain")
  if cmp -s "$out/gcd_baseline$suffix.wasm" "$out/gcd$suffix.wasm"; then
    echo "ok crate name (gcd.baseline$mark)"
  else
    echo "FAILED crate name$mark: the module of gcd.baseline differs from that of gcd"
    failed=1
  fi
done

# The plain path, before and after wasm-opt.
run_pass "$scratch/plain" " (plain)"
run_pass "$scratch/plain-opt" " (plain, wasm-opt)"

# check_parts LABEL MODULE: the module has a start function, `memory.init`, data that is passive and none that is
# active, and the two custom sections of `encoded.rt` with their bytes.
check_parts() {
  local label=$1 module=$2 text part
  if ! text=$(wasm-tools print "$module" 2> "$scratch/errors"); then
    echo "FAILED $label: can't print the module: $(head -n 1 "$scratch/errors")"
    failed=1
    return
  fi
  if grep -q -E '^ *\(data \(;[0-9]+;\) \(' <<< "$text"; then
    echo "FAILED $label: the module has an active data segment"
    failed=1
    return
  fi
  for part in '^ *\(start [0-9]+\)$' '^ *memory\.init [0-9]+$' '^ *\(data \(;[0-9]+;\) "' \
    '^ *\(@custom "icp:private enhanced-orthogonal-persistence" (\([a-z ]+\) )?""\)$' \
    '^ *\(@custom "note" (\([a-z ]+\) )?"\\01\\02\\03"\)$'; do
    if ! grep -q -E -- "$part" <<< "$text"; then
      echo "FAILED $label: nothing in the module matches $part"
      failed=1
      return
    fi
  done
  echo "ok $label"
}

# A module from the encoder alone, which `encoded.rt` writes (step 1 of the upgrades): a start function, a passive data
# segment, `memory.init` and two custom sections. It gives 47 only if the start function ran and the segment is
# passive. `wasm-opt` has to keep all of it: a module that keeps its memory across an upgrade needs each part.
encoded="$out/encoded.wasm"
if staged encoded encoded "$encoded"; then
  check_result encoded encoded "$encoded" 47
  check_parts "encoded parts" "$encoded"
  # The same module as text, `encoded.wat`: `wasm-tools parse` gives the encoder's bytes.
  if wasm-tools parse tools/wasm/tests/encoded.wat -o "$scratch/encoded-text.wasm" 2> "$scratch/errors" \
    && cmp -s "$scratch/encoded-text.wasm" "$encoded"; then
    echo "ok encoded bytes"
  else
    echo "FAILED encoded bytes: wasm-tools parse of encoded.wat doesn't give them: $(head -n 1 "$scratch/errors")"
    failed=1
  fi
  if wasm-opt "${WASM_OPT_FLAGS[@]}" "$encoded" -o "$scratch/encoded-opt.wasm" 2> "$scratch/errors"; then
    check_result "encoded (wasm-opt)" "encoded (wasm-opt)" "$scratch/encoded-opt.wasm" 47
    check_parts "encoded parts (wasm-opt)" "$scratch/encoded-opt.wasm"
  else
    echo "FAILED encoded (wasm-opt): wasm-opt refused it: $(head -n 1 "$scratch/errors")"
    failed=1
  fi
fi

exit $failed
