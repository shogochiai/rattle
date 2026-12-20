#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Bazel のターゲットの deps が挙げるラベル（alias なら actual が指すもの）を、先頭の // を取って 1 行に 1 つ出す。

    python3 -B handover/deps.py LABEL     （rattle フォルダで。例: examples/chunks/tests、examples/zlib:codec）

LABEL は bootstrap/steps.sh と同じく、Bazel のラベルから先頭の // を取ったもの。: が無ければ、フォルダの名前が
ターゲットの名前。そのフォルダの BUILD.bazel を Python として読み（Starlark は Python の文法で読める）、name が
そのターゲットの名前の呼び出しの、deps と actual を読む。

- 変数は、ファイルの一番上の代入をたどる（`deps = DEPS`）。
- `+` はつなぐ。
- select は "//conditions:default" の枝だけを取る（Bazel の既定の構成でビルドしたものと同じになる）。
- `:name` の形のラベルには、そのフォルダを前に付ける。`@rattle//` は `//` と同じ。

読めないとき（そのターゲットが無い、ほかの式、// で始まらないラベル）は、わけを書いて終了コード 1 で止まる。
"""

import ast
import sys


def main():
    label = sys.argv[1]
    package, _, target = label.partition(":")
    target = target or package.rsplit("/", 1)[-1]
    path = f"{package}/BUILD.bazel"
    try:
        with open(path) as file:
            tree = ast.parse(file.read(), path)
    except (OSError, SyntaxError) as error:
        sys.exit(f"error: {label}: {error}")
    assigned = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            assigned[node.targets[0].id] = node.value

    def labels(node):
        if isinstance(node, (ast.List, ast.Tuple)):
            return [found for element in node.elts for found in labels(element)]
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return [node.value]
        if isinstance(node, ast.Name) and node.id in assigned:
            return labels(assigned[node.id])
        if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
            return labels(node.left) + labels(node.right)
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "select"
                and len(node.args) == 1 and isinstance(node.args[0], ast.Dict)):
            for key, value in zip(node.args[0].keys, node.args[0].values):
                if isinstance(key, ast.Constant) and key.value == "//conditions:default":
                    return labels(value)
            raise ValueError("a select with no //conditions:default")
        raise ValueError(f"can't read {ast.unparse(node)}")

    def named(node):
        return isinstance(node, ast.Call) and any(
            keyword.arg == "name" and isinstance(keyword.value, ast.Constant) and keyword.value.value == target
            for keyword in node.keywords)

    rules = [node for node in ast.walk(tree) if named(node)]
    if len(rules) != 1:
        sys.exit(f"error: {path} has {len(rules)} rules named {target}")
    found = []
    for keyword in rules[0].keywords:
        if keyword.arg in ("deps", "actual"):
            try:
                found += labels(keyword.value)
            except ValueError as error:
                sys.exit(f"error: the {keyword.arg} of {label} in {path}: {error}")
    for it in found:
        if it.startswith(":"):
            print(package + it)
        elif it.startswith(("//", "@rattle//")):
            print(it.partition("//")[2])
        else:
            sys.exit(f"error: {label} names {it}, which isn't a label of this repository")
    return 0


if __name__ == "__main__":
    sys.exit(main())
