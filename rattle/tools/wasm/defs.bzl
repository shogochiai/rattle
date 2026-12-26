# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

"""Rules that turn a program's or a canister's MIR into a WebAssembly module."""

load("//bazel:rules.bzl", "CrateInfo")

def _crate_name(program):
    """The crate of a program target: a crate's helper targets, such as `gcd.baseline`, add a dot and a suffix."""
    return program.label.name.partition(".")[0]

def _with_runtime(ctx, crate):
    """The crate's MIR files, then those of the page runtime that are not among them (`BRIEF-step-7.md` 4.5)."""
    mir = crate[CrateInfo].mir.to_list()
    if not getattr(ctx.attr, "with_runtime", True):
        return mir
    there = {file.path: True for file in mir}
    return mir + [file for file in ctx.attr._runtime[CrateInfo].mir.to_list() if file.path not in there]

_RUNTIME = attr.label(default = "//tools/wasm/runtime:wasm_runtime", providers = [CrateInfo])

def _wasm_module_impl(ctx):
    mir = _with_runtime(ctx, ctx.attr.program)
    out = ctx.actions.declare_file(ctx.label.name + ".wasm")
    arguments = ctx.actions.args()
    arguments.add("compile" if ctx.attr.optimized else "compile-plain")
    arguments.add(_crate_name(ctx.attr.program))
    arguments.add(out)
    arguments.add_all(mir)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [arguments],
        inputs = mir,
        outputs = [out],
        mnemonic = "MirToWasm",
        progress_message = "Writing the WebAssembly module of %s" % ctx.attr.program.label,
    )
    return [DefaultInfo(files = depset([out]))]

wasm_module = rule(
    doc = "The WebAssembly module of a program, which exports its `main` as `main`.",
    implementation = _wasm_module_impl,
    attrs = {
        "optimized": attr.bool(
            default = True,
            doc = "Whether the tool runs the compiler's MIR optimizer first, `compile`, or not, `compile-plain`.",
        ),
        "program": attr.label(providers = [CrateInfo], mandatory = True),
        "_runtime": _RUNTIME,
        "_tool": attr.label(default = "//tools/wasm:mir_to_wasm", executable = True, cfg = "exec"),
    },
)

def _canister_module_impl(ctx):
    mir = _with_runtime(ctx, ctx.attr.canister)
    out = ctx.actions.declare_file(ctx.label.name + ".wasm")
    arguments = ctx.actions.args()
    arguments.add("canister" if ctx.attr.optimized else "canister-plain")
    if ctx.attr.kept:
        arguments.add("--kept")
    arguments.add(out)
    arguments.add_all(mir)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [arguments],
        inputs = mir,
        outputs = [out],
        mnemonic = "MirToWasm",
        progress_message = "Writing the WebAssembly module of the canister %s" % ctx.attr.canister.label,
    )
    return [DefaultInfo(files = depset([out]))]

canister_module = rule(
    doc = "The WebAssembly module of a canister: a library crate whose `extern \"C\"` exports are its methods.",
    implementation = _canister_module_impl,
    attrs = {
        "canister": attr.label(providers = [CrateInfo], mandatory = True),
        "kept": attr.bool(
            default = False,
            doc = "Whether the module keeps its memory across an upgrade, `--kept`.",
        ),
        "optimized": attr.bool(
            default = True,
            doc = "Whether the tool runs the compiler's MIR optimizer first, `canister`, or not, `canister-plain`.",
        ),
        "_runtime": _RUNTIME,
        "_tool": attr.label(default = "//tools/wasm:mir_to_wasm", executable = True, cfg = "exec"),
    },
)

def _refusal_script(ctx, mir, words):
    """The test script: the tool fails, writes nothing, and says the error as one whole line."""
    words = [ctx.executable._tool.short_path] + words + [file.short_path for file in mir]
    text = """#!/bin/sh
{command} 2> $TEST_TMPDIR/errors
status=$?
cat $TEST_TMPDIR/errors
[ $status != 0 ] && [ ! -e $TEST_TMPDIR/out.wasm ] && grep -qxF '{error}' $TEST_TMPDIR/errors
""".format(command = " ".join(words), error = ctx.attr.error.replace("'", "'\\''"))
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(script, text, is_executable = True)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles([ctx.executable._tool] + mir))]

def _wasm_refusal_test_impl(ctx):
    mir = _with_runtime(ctx, ctx.attr.program)
    command = "compile" if ctx.attr.optimized else "compile-plain"
    return _refusal_script(ctx, mir, [command, _crate_name(ctx.attr.program), "$TEST_TMPDIR/out.wasm"])

_wasm_refusal_test = rule(
    implementation = _wasm_refusal_test_impl,
    attrs = {
        "error": attr.string(doc = "Text that the tool's errors have to contain.", mandatory = True),
        "optimized": attr.bool(default = True, doc = "Whether the command is `compile` or `compile-plain`."),
        "program": attr.label(providers = [CrateInfo], mandatory = True),
        "_runtime": _RUNTIME,
        "_tool": attr.label(default = "//tools/wasm:mir_to_wasm", executable = True, cfg = "target"),
    },
    test = True,
)

def wasm_refusal_test(name, program, error, **kwargs):
    """Checks that `mir_to_wasm compile`, or `compile-plain` with `optimized = False`, refuses the program, writes
    nothing, and says `error` as one whole line."""
    _wasm_refusal_test(name = name, program = program, error = error, **dict({"size": "small"}, **kwargs))

def _canister_refusal_test_impl(ctx):
    mir = _with_runtime(ctx, ctx.attr.canister)
    command = "canister" if ctx.attr.optimized else "canister-plain"
    words = [command] + (["--kept"] if ctx.attr.kept else []) + ["$TEST_TMPDIR/out.wasm"]
    return _refusal_script(ctx, mir, words)

_canister_refusal_test = rule(
    implementation = _canister_refusal_test_impl,
    attrs = {
        "canister": attr.label(providers = [CrateInfo], mandatory = True),
        "error": attr.string(doc = "Text that the tool's errors have to contain.", mandatory = True),
        "kept": attr.bool(default = False, doc = "Whether the command has `--kept`."),
        "optimized": attr.bool(default = True, doc = "Whether the command is `canister` or `canister-plain`."),
        "with_runtime": attr.bool(
            default = True,
            doc = "Whether the page runtime's MIR files follow the crate's. Only the tests of a canister without it leave them out.",
        ),
        "_runtime": _RUNTIME,
        "_tool": attr.label(default = "//tools/wasm:mir_to_wasm", executable = True, cfg = "target"),
    },
    test = True,
)

def canister_refusal_test(name, canister, error, **kwargs):
    """Checks that `mir_to_wasm canister`, or `canister-plain` with `optimized = False`, refuses the crate, writes
    nothing, and says `error` as one whole line. With `kept = True` the command has `--kept`."""
    _canister_refusal_test(name = name, canister = canister, error = error, **dict({"size": "small"}, **kwargs))

def _crate_mir_impl(ctx):
    return [DefaultInfo(files = ctx.attr.crate[CrateInfo].mir)]

crate_mir = rule(
    doc = "The MIR files of a crate and of the crates below it, for running the tool by hand or from a script.",
    implementation = _crate_mir_impl,
    attrs = {"crate": attr.label(providers = [CrateInfo], mandatory = True)},
)
