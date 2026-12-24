#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Runs Candid's conformance vectors through the decoder of `candid/`: each message is read at the types that its vector
# expects, by the canister `candid_vectors` in PocketIC, encoded again, and compared with the value that the vector
# gives. A message read as another value, or read where the vector says that it has to be refused, fails the check, and
# so do counts other than those of `vectors-expected.txt`: how many agree, how many the decoder refuses that Candid
# reads, by its error, and how many aren't run, by the reason.
#
# The vectors aren't part of this repository. `CANDID_REPOSITORY` names a clone of Candid's, `dfinity/candid`, at the
# commit below, and `POCKET_IC_BIN` the PocketIC server. Run it from `rattle/`; it needs Cargo and Python 3 on the
# `PATH`. With `--update` it writes the counts to `vectors-expected.txt`.

set -uo pipefail

commit=b1b2447

if [ -z "${CANDID_REPOSITORY:-}" ]; then
  echo "FAILED: CANDID_REPOSITORY is not set: it has to name a clone of dfinity/candid at commit $commit"
  exit 1
fi
if [ -z "${POCKET_IC_BIN:-}" ]; then
  echo "FAILED: POCKET_IC_BIN is not set: it has to name the PocketIC server"
  exit 1
fi
head=$(git -C "$CANDID_REPOSITORY" rev-parse HEAD) || exit 1
if [[ $head != $commit* ]]; then
  echo "FAILED: the clone in CANDID_REPOSITORY is at commit $head, not $commit"
  exit 1
fi
if ! changed=$(git -C "$CANDID_REPOSITORY" status --porcelain conformance); then
  echo "FAILED: git can't say whether the conformance vectors in CANDID_REPOSITORY are changed"
  exit 1
fi
if [ -n "$changed" ]; then
  echo "FAILED: the conformance vectors in CANDID_REPOSITORY are changed"
  exit 1
fi

here=tools/wasm/canisters
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$HOME/.cache/rattle-wasm-runner}
bazel build "//$here:candid_vectors_wasm" || exit 1
cargo build --quiet --release --manifest-path "$here/runner/Cargo.toml" || exit 1

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/modules"
cp "bazel-bin/$here/candid_vectors_wasm.wasm" "$scratch/modules/candid_vectors.wasm" || exit 1
python3 -I "$here/vectors.py" "$CANDID_REPOSITORY/conformance" "$CARGO_TARGET_DIR/release/runner" "$scratch" \
  > "$scratch/counts"
status=$?
cat "$scratch/counts"
if [ $status != 0 ]; then
  echo "FAILED vectors"
  exit 1
fi
if [ "${1:-}" = --update ]; then
  cp "$scratch/counts" "$here/vectors-expected.txt"
fi
if ! diff "$here/vectors-expected.txt" "$scratch/counts"; then
  echo "FAILED vectors: the counts aren't those of $here/vectors-expected.txt"
  exit 1
fi
echo "ok vectors"
