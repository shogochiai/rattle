# SPDX-License-Identifier: Apache-2.0

"""Sends messages to a module that `mir_to_wasm canister-paths` wrote, and writes the log that `mir_to_wasm
paths-canister` reads. It stands in for the Internet Computer: a message that traps leaves the memory as it was, and
so does each query.

    python3 run_canister.py MODULE LOG EXPORT...

EXPORT is `canister_init` or another function that the module exports, such as `canister_update add`. For each it
prints whether it returned or trapped. It needs the package `wasmtime`. No message has an argument."""

import sys

import wasmtime


class Host:
    """A canister between its messages."""

    def __init__(self, module):
        config = wasmtime.Config()
        config.wasm_memory64 = True
        self.engine = wasmtime.Engine(config)
        with open(module, "rb") as file:
            self.module = wasmtime.Module(self.engine, file.read())
        self.memory = None
        self.log = []

    def send(self, export):
        """Runs one message, and says whether it returned."""
        # An instance of its own, since a trap also has to give back the stack, which a global has.
        store = wasmtime.Store(self.engine)
        memory = None

        def text(start, size):
            return bytes(memory.read(store, start, start + size))

        def debug_print(start, size):
            self.log.append(b"[Canister aaaaa-aa] " + text(start, size))

        def trap(start, size):
            raise RuntimeError(text(start, size))

        def performance_counter(kind):
            if kind > 2:
                raise RuntimeError("no such counter")
            return 0

        functions = {
            "trap": trap,
            "debug_print": debug_print,
            "performance_counter": performance_counter,
            "msg_arg_data_size": lambda: 0,
            "msg_arg_data_copy": lambda target, offset, size: None,
            "msg_reply_data_append": lambda start, size: None,
            "msg_reply": lambda: None,
            "msg_reject": lambda start, size: None,
        }
        imports = [wasmtime.Func(store, each.type, functions[each.name]) for each in self.module.imports]
        exports = wasmtime.Instance(store, self.module, imports).exports(store)
        memory = exports["memory"]
        # An install and an upgrade start with a new memory.
        if self.memory is not None and export not in ("canister_init", "canister_post_upgrade"):
            missing = len(self.memory) // 65536 - memory.size(store)
            if missing > 0:
                memory.grow(store, missing)
            memory.write(store, self.memory, 0)
        try:
            exports[export](store)
        except (wasmtime.Trap, wasmtime.WasmtimeError, RuntimeError):
            return False
        if not export.startswith("canister_query"):
            self.memory = bytes(memory.read(store, 0, memory.data_len(store)))
        return True


if __name__ == "__main__":
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    host = Host(sys.argv[1])
    for export in sys.argv[3:]:
        print(export, "returned" if host.send(export) else "trapped")
    with open(sys.argv[2], "wb") as file:
        file.write(b"".join(line + b"\n" for line in host.log))
