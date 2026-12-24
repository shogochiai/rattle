#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Checks the specification of a Candid message (`candid/specs/Message.antt`) against Candid's conformance vectors: for
# each vector, that `received` computes its value, or that the message is refused. The equations go to a package
# `candid/spec_vectors`, which is there only while this runs. `vectors.sh` says what `CANDID_REPOSITORY` names. Run it from
# `rattle/`; it needs Python 3 on the `PATH`.

set -uo pipefail

commit=b1b2447
# How many vectors have a value and how many are refused, so that none is left out unseen.
expected=$'2104 a value\n6329 refused'

if [ -z "${CANDID_REPOSITORY:-}" ]; then
  echo "FAILED: CANDID_REPOSITORY is not set: it has to name a clone of dfinity/candid at commit $commit"
  exit 1
fi
head=$(git -C "$CANDID_REPOSITORY" rev-parse HEAD) || exit 1
if ! changed=$(git -C "$CANDID_REPOSITORY" status --porcelain conformance); then
  echo "FAILED: git can't say whether the conformance vectors in CANDID_REPOSITORY are changed"
  exit 1
fi
if [[ $head != $commit* ]] || [ -n "$changed" ]; then
  echo "FAILED: the clone in CANDID_REPOSITORY is at commit $head, not $commit, or its vectors are changed"
  exit 1
fi

package=tools/wasm/canisters/candid/spec_vectors
if [ -e "$package" ]; then
  echo "FAILED: $package is there already: another run, or one that was cut off, made it"
  exit 1
fi
trap 'rm -rf "$package"' EXIT
counts=$(python3 -B tools/wasm/canisters/vectors_spec.py "$CANDID_REPOSITORY/conformance" "$package") || exit 1
echo "$counts"
if [ "$(grep -v '^[0-9]* not written: ' <<< "$counts")" != "$expected" ]; then
  echo "FAILED vectors of the specification: other counts than expected: $expected"
  exit 1
fi
if ! bazel build "//$package:spec_vectors"; then
  echo "FAILED vectors of the specification"
  exit 1
fi
echo "ok vectors of the specification"
