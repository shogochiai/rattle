# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

"""Writes Candid's conformance vectors as equations about the specification, for `vectors-spec.sh`.

`vectors_spec.py CONFORMANCE PACKAGE`: the directory `conformance` of Candid's repository, and the directory of the
Bazel package to write: a crate whose proofs state, for each vector, that `received` of its message is its value, or
`None` if it has to be refused. The checker computes both sides. It prints how many it wrote, and how many not.
"""

import collections
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).parent))

from vectors import NotRun, by_id, vectors

# Levels of nesting: enough for every vector that has a value.
FUEL = 100
# Equations in a file, so that the files are checked at the same time.
PER_FILE = 150
LICENSE = " Copyright 2026 Anthropic PBC\n{0} SPDX-License-Identifier: Apache-2.0\n\n"
HEADER = """\
from RattleGenerated.Prelude use refl, List, [], ◌∷◌, Some, None, true, false, ◌≡◌
from RattleIntegers.Integer use negsuc, pos
from Rattle.candid.types use Entry, Field, Types, «Type»
from Rattle.candid.specs.Message use received, Tree, Trees

"""
BUILD = """\
load("//bazel:rules.bzl", "rattle_library")

rattle_library(
    name = "spec_vectors",
    deps = ["//library/alloc", "//tools/wasm/canisters/candid"],
)
"""


def listed(items):
    return f"[ {', '.join(map(str, items))} ]" if items else "[]"


def type_term(ty):
    return f"(«Type».At {ty})" if isinstance(ty, int) else f"«Type».{ty.capitalize()}"


def types_term(table):
    """The expected table as a `Types`, laid out as its builders do."""
    entries, fields = [], []
    for part in table:
        ((kind, body),) = part.items()
        if kind in ("opt", "vec"):
            entries.append(f"Entry.{kind.capitalize()} {type_term(body)}")
        elif kind in ("record", "variant"):
            entries.append(f"Entry.{kind.capitalize()} {len(fields)} {len(body)}")
            fields += [f"record {{ id = {id}; ty = {type_term(ty)} }}" for id, ty in by_id(body)]
        else:
            raise NotRun(f"{kind} expected")
    return f"(record {{ entries = {listed(entries)}; fields = {listed(fields)} }})"


def trees_term(trees):
    term = "Trees.End"
    for tree in reversed(trees):
        term = f"(Trees.More {tree} {term})"
    return term


def primitive_term(ty, value):
    if ty in ("null", "reserved"):
        return f"Tree.{ty.capitalize()}"
    if ty == "bool":
        return f"(Tree.Boolean {'true' if value else 'false'})"
    ((_, value),) = value.items()
    if ty == "text":
        return f"(Tree.Text {listed(value.encode())})"
    if ty == "principal":
        return f"(Tree.Principal {listed(bytes.fromhex(value))})"
    if ty.startswith("float"):
        return f"(Tree.Float {listed(bytes.fromhex(value)[::-1])})"
    number = int(value)
    if ty.startswith("nat"):
        return f"(Tree.Nat {number})"
    return f"(Tree.Int ({f'pos {number}' if number >= 0 else f'negsuc {-number - 1}'}))"


def tree_term(table, ty, value):
    if isinstance(ty, str):
        return primitive_term(ty, value)
    ((kind, body),) = table[ty].items()
    if kind == "opt":
        return "Tree.Absent" if value is None else f"(Tree.Present {tree_term(table, body, value['opt'])})"
    if kind == "vec":
        if body == "nat8":
            return f"(Tree.Blob {listed([int(item['nat8']) for item in value['vec']])})"
        return f"(Tree.Vec {trees_term([tree_term(table, body, item) for item in value['vec']])})"
    if kind == "record":
        values = dict(value["record"])
        return f"(Tree.Record {trees_term([tree_term(table, inner, values[id]) for id, inner in by_id(body)])})"
    id, inner = value["variant"]
    case = [field[0] for field in by_id(body)].index(id)
    return f"(Tree.Variant {case} {tree_term(table, by_id(body)[case][1], inner)})"


def main():
    conformance, package = (pathlib.Path(argument) for argument in sys.argv[1:])
    counts = collections.Counter()
    equations = []
    for name, table, roots, message, expect in vectors(conformance):
        if expect == "costly":
            counts["not written: costly, so Candid's model gives no answer"] += 1
            continue
        try:
            types = types_term(table)
        except NotRun as reason:
            counts[f"not written: {reason}"] += 1
            continue
        if expect == "reject":
            outcome = "None"
        else:
            outcome = "Some " + trees_term([tree_term(table, *pair) for pair in zip(roots, expect, strict=True)])
        counts["refused" if expect == "reject" else "a value"] += 1
        expected = listed([type_term(ty) for ty in roots])
        number = len(equations)
        equations.append(
            f"-- {name}\nvector{number} : received {FUEL} {listed(message)} {types} {expected} ≡ {outcome}\n"
            f"vector{number} = refl\n"
        )
    (package / "src").mkdir(parents=True)
    (package / "proofs").mkdir()
    (package / "BUILD.bazel").write_text("#" + LICENSE.format("#") + BUILD)
    (package / "src" / "lib.rt").write_text(
        "//" + LICENSE.format("//") + "//! Holds the equations in `proofs/`.\n\n#![total]\n\npub fn nothing() {}\n"
    )
    files = [equations[i : i + PER_FILE] for i in range(0, len(equations), PER_FILE)]
    for i, part in enumerate(files):
        (package / "proofs" / f"Vectors{i}.antt").write_text("--" + LICENSE.format("--") + HEADER + "\n".join(part))
    (package / "proofs" / "Lib.antt").write_text(
        "--" + LICENSE.format("--") + "from RattleGenerated.Prelude use ThisTarget\n"
        + "".join(f"mod Vectors{i}\n" for i in range(len(files)))
        + "mod proofs ⦃this_target : ThisTarget⦄ where\n\n"
        + "pub from Rattle.core.specs.Lemmas.Auto use auto as default_tactic\n"
    )
    for outcome in sorted(counts):
        print(f"{counts[outcome]} {outcome}")


if __name__ == "__main__":
    main()
