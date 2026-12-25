# SPDX-License-Identifier: Apache-2.0

"""wasm-paths.sh の道具。

    wasm_paths.py programs BUILD          WASM にできる試験プログラムの名前
    wasm_paths.py crates BUILD NAME       そのプログラムの下のクレート（下から順）
    wasm_paths.py compare WORK/NAME       記録と結果を比べる"""

import ast
import json
import os
import sys

# 実行環境の差で、通るパスが違うプログラムと、違ってよい関数。ほかの関数は、同じように比べる。
KNOWN = {
    "overflow": ("終わらない再帰で、止まる深さが違う", {"overflow::touch", "overflow::down"}),
    "pages": ("remap_pages が、WASM ではいつも null", {"pages::main", "core::ptr::impl-mut-T::add"}),
    "heap_program": (
        "割り当てたアドレスが 2 MiB の倍数かどうかで分岐する",
        {"heap::mapping::fresh", "heap::mapping::release", "heap::vacant::map", "heap::vacant::map_aligned"},
    ),
}

BASE = ["core", "os", "access", "global", "alloc"]


def constants(path):
    """BUILD.bazel の、名前に代入した値。"""
    found = {}
    for it in ast.parse(open(path).read()).body:
        if isinstance(it, ast.Assign) and isinstance(it.targets[0], ast.Name):
            try:
                found[it.targets[0].id] = eval(  # noqa: S307  このリポジトリの BUILD.bazel だけを読む
                    compile(ast.Expression(it.value), path, "eval"), {"__builtins__": {}}, dict(found, PANICKED="trap")
                )
            except NameError:
                pass
    return found


def taken(path):
    """記録を、関数の id から、その中身への辞書にする。並び順は落とす。"""
    functions = {}
    for it in json.load(open(path))["functions"]:
        key = lambda p: json.dumps([p["start"], p["choices"], p.get("end")])  # noqa: E731
        paths = [{key(p): p["count"] for p in it[kind]} for kind in ("taken", "cut")]
        assert [len(p) for p in paths] == [len(it["taken"]), len(it["cut"])], "a path that is listed twice"
        functions[it["id"]] = (it["name"], it["calls"], it["arms"], *paths, it["unlisted"], it["mir_hash"])
    return functions


def compare(own):
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../rattle/tools/wasm/tests"))
    import run_paths

    bad = []
    counting = open(own + ".ran").read().strip()
    store, exports = run_paths.start(own + ".plain.wasm")
    result = run_paths.run(store, exports)
    plain = "trapped" if result is None else f"returned {result}"
    outcome = open(own + ".outcome").read().split("\n")[0] if os.path.exists(own + ".outcome") else "?"
    if plain != counting:
        bad.append(f"it {plain} without the counts, and {counting} with them")
    if (plain == "trapped") != (not outcome.startswith("returned")) or (plain != "trapped" and plain != outcome):
        bad.append(f"it {plain} in wasmtime, and the interpreter says {outcome}")

    name = os.path.basename(own)
    reason, allowed = KNOWN.get(name, ("", set()))
    differ = set()
    ours, theirs = taken(own + ".wasm.json"), taken(own + ".taken.json")
    # ページの割り当ては、インタプリタでは組み込みで、WASM では wasm_runtime の関数。
    runtime = {it for it, what in ours.items() if what[0].startswith("wasm_runtime::")}
    for it in sorted((set(ours) - runtime) ^ set(theirs)):
        bad.append(f"only one record has {(ours.get(it) or theirs.get(it))[0]}")
    for it in sorted(set(ours) & set(theirs)):
        # 通ったパスが違ってよい関数でも、コードは同じはず。
        if ours[it][6] != theirs[it][6]:
            bad.append(f"{ours[it][0]}: mir_hash: {ours[it][6]} in wasmtime, {theirs[it][6]} in the interpreter")
        for what, a, b in zip(("name", "calls", "arms", "taken", "cut", "unlisted"), ours[it], theirs[it]):
            if a != b and ours[it][0] in allowed:
                differ.add(ours[it][0])
            elif a != b:
                bad.append(f"{ours[it][0]}: {what}: {a} in wasmtime, {b} in the interpreter")
    note = f"; {len(differ)} functions differ ({', '.join(sorted(differ))}): {reason}" if differ else ""
    for line in bad:
        print(f"{name}: {line[:400]}")
    paths = sum(len(what[3]) for what in theirs.values())
    counts = sum(sum(what[3].values()) for what in theirs.values())
    cut = sum(sum(what[4].values()) for what in theirs.values())
    size = [os.path.getsize(f"{own}.{kind}.wasm") for kind in ("plain", "paths")]
    if bad:
        sys.exit(1)
    print(f"ok {name}: {outcome}; {len(theirs)} functions, {paths} paths taken {counts} times, {cut} cut;"
          f" {size[0]} -> {size[1]} bytes; {len(runtime)} functions of the page runtime{note}")


if __name__ == "__main__":
    command, path = sys.argv[1:3]
    if command == "programs":
        found = constants(path)
        print("\n".join(found["WASM"] + [name for name, _ in found["TRAPS"]]))
    elif command == "crates":
        found, name = constants(path), sys.argv[3]
        print(" ".join(BASE + (["bump"] if name in found["HEAP"] else ["heap"] if name in found["HEAP_LIBRARY"] else [])))
    else:
        compare(path)
