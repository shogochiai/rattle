# SPDX-License-Identifier: Apache-2.0

"""Runs `main` of a module that `mir_to_wasm compile-paths` wrote, and writes what it counted as the lines that
`mir_to_wasm paths` reads. A trap is an outcome like any other: what was counted before it is there.

    python3 run_paths.py MODULE LINES

It prints `returned N` or `trapped`. It needs the package `wasmtime`. `../PATHS.md` has the memory that it reads."""

import struct
import sys

import wasmtime

MAGIC = 0x687461706C746172
PATH_SIZE, CALL_SIZE = 32, 24


def checksum(lines):
    """The checksum of lines, each as its letter and its three numbers. `mix_line` in `../src/paths.rt` is the same."""
    total = 0
    for kind, *numbers in lines:
        for number in (ord(kind), *numbers):
            total = (total ^ number) * 0xD6E8FEB86659FD93 % 2**64
            total ^= total >> 32
    return total


def start(module):
    """An instance of a module, in a store of its own."""
    config = wasmtime.Config()
    config.wasm_memory64 = True
    store = wasmtime.Store(wasmtime.Engine(config))
    with open(module, "rb") as file:
        return store, wasmtime.Instance(store, wasmtime.Module(store.engine, file.read()), []).exports(store)


def run(store, exports):
    """What `main` returns, or `None` if it traps."""
    try:
        return exports["main"](store)
    except wasmtime.Trap:
        return None


def lines(store, exports):
    """What the module has counted so far."""
    memory, header = exports["memory"], exports["rattle_paths"](store)

    def words(at, count):
        return struct.unpack(f"<{count}Q", memory.read(store, at, at + 8 * count))

    magic, stamp, counted, lost, top, paths, calls, end = words(header, 8)
    if magic != MAGIC:
        sys.exit("error: the module has no counts where it says")

    # A run is like one message of a canister: the reader needs to see that it has all of the lines.
    found = [("b", 0, 0, 0)]
    for place in range(counted):
        found.append(("t", *words(paths + place * PATH_SIZE, 3)))
    if lost:
        found.append(("m", 0, 0, lost))
    # The calls that a trap left open, but for those that are on no path.
    for at in range(calls, min(top, end), CALL_SIZE):
        row, number, last = words(at, 3)
        if row:
            found.append(("c", row - 1, number, last))
    if top > end:
        found.append(("m", 1, 0, (top - end) // CALL_SIZE))
    found.append(("e", 0, checksum(found), len(found) - 1))
    return [f"rattle-paths {stamp:016x} {kind} {a:016x} {b:016x} {c:016x}" for kind, a, b, c in found]


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    store, exports = start(sys.argv[1])
    result = run(store, exports)
    with open(sys.argv[2], "w") as file:
        file.write("".join(line + "\n" for line in lines(store, exports)))
    print("trapped" if result is None else f"returned {result}")
