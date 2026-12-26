# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

"""Runs Candid's conformance vectors through the canister `candid_vectors`, for `vectors.sh`.

`vectors.py CONFORMANCE RUNNER SCRATCH`: the directory `conformance` of Candid's repository, the runner's program, and
a directory whose `modules` holds the canister. It prints how many messages came out how, and on stderr each that was
read as another value or that had to be refused; then it exits with status 1.
"""

import collections
import json
import os
import pathlib
import struct
import subprocess
import sys

# The types with codes from -1 down.
NAMES = (
    "null bool nat int nat8 nat16 nat32 nat64 int8 int16 int32 int64 float32 float64 text reserved empty"
).split()
CODES = {name: -(i + 1) for i, name in enumerate(NAMES)}
CODES["principal"] = -24
OPT, VEC, RECORD, VARIANT, FUNC, SERVICE = -18, -19, -20, -21, -22, -23
ANNOTATIONS = {"query": 1, "oneway": 2, "composite_query": 3}
FILES = ["decode-small", "handwritten", "test-did", "coerce-small"]
# The outcomes that fail the check.
ANOTHER_VALUE = "FAILED: read as another value"
SHOULD_REFUSE = "FAILED: read, and has to be refused"


class NotRun(Exception):
    """The vector can't be given to the canister."""


def unsigned(n):
    out = b""
    while True:
        n, low = n >> 7, n & 127
        if n == 0:
            return out + bytes([low])
        out += bytes([low | 128])


def signed(n):
    out = b""
    while True:
        n, low = n >> 7, n & 127
        if (n == 0 and low < 64) or (n == -1 and low >= 64):
            return out + bytes([low])
        out += bytes([low | 128])


def counted(items):
    return unsigned(len(items)) + b"".join(items)


def sized(data):
    return unsigned(len(data)) + data


def reference(ty):
    return signed(CODES[ty] if isinstance(ty, str) else ty)


def by_id(fields):
    return sorted(fields, key=lambda field: field[0])


def entry(kind, body):
    """An entry of a message's table."""
    if kind in ("opt", "vec"):
        return signed(OPT if kind == "opt" else VEC) + reference(body)
    if kind in ("record", "variant"):
        fields = [unsigned(id) + reference(ty) for id, ty in by_id(body)]
        return signed(RECORD if kind == "record" else VARIANT) + counted(fields)
    if kind == "func":
        lists = [counted([reference(ty) for ty in body[part]]) for part in ("parameters", "results")]
        return signed(FUNC) + b"".join(lists) + sized(bytes(ANNOTATIONS[a] for a in body["annotations"]))
    if kind == "service":
        methods = sorted((name.encode(), ty) for name, ty in body)
        return signed(SERVICE) + counted([sized(name) + reference(ty) for name, ty in methods])
    if kind == "future":
        return signed(body[0]) + sized(bytes.fromhex(body[1]))
    raise NotRun(f"a table with {kind}")


def principal(text):
    return b"\1" + sized(bytes.fromhex(text))


def primitive(ty, value):
    if ty in ("null", "reserved"):
        return b""
    if ty == "bool":
        return bytes([value])
    if ty == "empty":
        raise NotRun("a value of empty")
    ((_, value),) = value.items()
    if ty == "nat":
        return unsigned(int(value))
    if ty == "int":
        return signed(int(value))
    if ty == "text":
        return sized(value.encode())
    if ty == "principal":
        return principal(value)
    if ty.startswith("float"):
        return bytes.fromhex(value)[::-1]
    size = int(ty.removeprefix("nat").removeprefix("int")) // 8
    return (int(value) % (1 << 8 * size)).to_bytes(size, "little")


def encoded(table, ty, value):
    """The bytes of a value."""
    if isinstance(ty, str):
        return primitive(ty, value)
    ((kind, body),) = table[ty].items()
    if kind == "opt":
        return b"\0" if value is None else b"\1" + encoded(table, body, value["opt"])
    if kind == "vec":
        return counted([encoded(table, body, item) for item in value["vec"]])
    if kind == "record":
        values = dict(value["record"])
        return b"".join(encoded(table, ty, values[id]) for id, ty in by_id(body))
    if kind == "variant":
        id, inner = value["variant"]
        case = [field[0] for field in by_id(body)].index(id)
        return unsigned(case) + encoded(table, by_id(body)[case][1], inner)
    if kind == "service":
        return principal(value["service"])
    if kind == "func":
        service, method = value["func"]
        return b"\1" + principal(service) + sized(method.encode())
    if kind == "future":
        return b"\0\0"
    raise NotRun(f"a value of {kind}")


def message(table, roots, values):
    entries = [entry(*item) for part in table for item in part.items()]
    body = b"".join(encoded(table, ty, value) for ty, value in zip(roots, values, strict=True))
    return b"DIDL" + counted(entries) + counted([reference(ty) for ty in roots]) + body


def asked(table, roots):
    """The expected types, as `candid_vectors.rt` reads them."""

    def code(ty):
        return struct.pack("<H", 65536 + CODES[ty] if isinstance(ty, str) else ty)

    out = struct.pack("<H", len(table))
    for part in table:
        ((kind, body),) = part.items()
        if kind in ("opt", "vec"):
            out += bytes([0 if kind == "opt" else 1]) + code(body)
        elif kind in ("record", "variant"):
            out += bytes([2 if kind == "record" else 3]) + struct.pack("<H", len(body))
            out += b"".join(struct.pack("<I", id) + code(ty) for id, ty in body)
        else:
            raise NotRun(f"{kind} expected")
    return out + struct.pack("<H", len(roots)) + b"".join(code(ty) for ty in roots)


def vectors(conformance):
    """Each vector: its name, the expected table and types, the message, and the values, "reject" or "costly"."""
    for file in FILES:
        for vector in json.loads((conformance / "vectors" / f"{file}.json").read_text())["vectors"]:
            expect = vector["expect"]
            name = f"{file}: {vector['id']}"
            if vector["kind"] == "decode":
                to = vector["types"]
                values = expect if isinstance(expect, str) else expect["values"]
                yield name, to["table"], to["roots"], bytes.fromhex(vector["bytes"]), values
            elif vector["kind"] == "coerce":
                source, to = vector["from"], vector["to"]
                sent = message(source["table"], [source["root"]], [vector["value"]])
                yield name, to["table"], [to["root"]], sent, expect if isinstance(expect, str) else [expect["value"]]
    for i, case in enumerate(json.loads((conformance / "differential" / "cases.json").read_text())):
        answer, to = case["answer"], case["receiver"]
        if isinstance(answer, dict) and "values" in answer:
            expect = answer["values"]
        elif isinstance(answer, dict) and answer.get("rejection") == "tooManyValues":
            expect = "costly"
        else:
            expect = "reject"
        yield f"differential: {i}", to["table"], to["roots"], bytes.fromhex(case["message"]), expect


def run(runner, scratch, arguments):
    """The canister's replies: bytes, or a reject's message."""
    parts = min(6, 2 * (os.cpu_count() or 1))
    started = []
    for part in range(parts):
        cases = scratch / f"cases-{part}.txt"
        lines = [f"query v vector {argument.hex()} reply -\n" for argument in arguments[part::parts]]
        cases.write_text("install v candid_vectors -\n" + "".join(lines))
        output = open(scratch / f"replies-{part}.txt", "w+")
        started.append((subprocess.Popen([runner, cases, scratch / "modules"], stdout=output), output))
    replies = [None] * len(arguments)
    for part, (process, output) in enumerate(started):
        process.wait()
        output.seek(0)
        got = [line.rstrip("\n") for line in output if "query v vector " in line]
        if len(got) != len(arguments[part::parts]):
            sys.exit(f"the runner gave {len(got)} replies to {len(arguments[part::parts])} calls")
        replies[part::parts] = [reply(line) for line in got]
    return replies


def reply(line):
    outcome = line.split(" reply -", 1)[1].strip()
    if outcome == "":
        return b""
    if outcome.startswith("got reply "):
        return bytes.fromhex(outcome.removeprefix("got reply "))
    marker = "got reject 4 candid: "
    if not outcome.startswith(marker):
        sys.exit(f"the canister gave no answer of the decoder: {line[:200]} ... {outcome[:200]}")
    return outcome.removeprefix(marker)


def judge(expect, got):
    if expect == "costly":
        return "costly, so either is allowed: " + ("refused" if isinstance(got, str) else "read")
    if expect == "reject":
        return "agree: both refuse" if isinstance(got, str) else SHOULD_REFUSE
    if isinstance(got, str):
        return f"refused, and Candid reads it: {got}"
    return "agree: the same value" if got == expect else ANOTHER_VALUE


def main():
    conformance, runner, scratch = (pathlib.Path(argument) for argument in sys.argv[1:])
    counts = collections.Counter()
    names, arguments, expected = [], [], []
    for name, table, roots, sent, expect in vectors(conformance):
        try:
            argument = asked(table, roots) + sent
            wanted = expect if isinstance(expect, str) else message(table, roots, expect)
        except NotRun as reason:
            counts[f"not run: {reason}"] += 1
            continue
        names.append(name)
        arguments.append(argument)
        expected.append(wanted)
    failed = False
    for name, argument, expect, got in zip(names, arguments, expected, run(runner, scratch, arguments), strict=True):
        outcome = judge(expect, got)
        counts[outcome] += 1
        if outcome in (ANOTHER_VALUE, SHOULD_REFUSE):
            failed = True
            print(f"{outcome}: {name}: {argument.hex()} gave {got.hex()}", file=sys.stderr)
    for outcome in sorted(counts):
        print(f"{counts[outcome]} {outcome}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
