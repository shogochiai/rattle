#!/usr/bin/env python3
"""`rattle mir --dump-paths` が書いた JSON の整合性を調べる。

    python3 handover/check_dump.py FILE.json...

調べること（どれもコンパイラの中の別々の計算どうしの突き合わせ）:
  - 関数ごとに、終わり方の内訳の合計がパス数に等しい
  - 上限以下なら全部のパスが並び、超えているか数が頭打ち (u64::MAX) なら null
  - 並んだパスの終わり方の内訳が、数えた内訳に等しい
  - パスの選択は、分岐の番号が増える順で、アームの番号が範囲内、定数条件なら always のアーム、
    unreachable のアームは通らない
  - 並んだパスが通る（分岐, アーム）の組は、死んでいない分岐の「通れるアーム」のすべてで、それだけ
  - switch のキーは 10 進数の文字列
  - 同じ始点の中でパスに重複が無く、選択の列は辞書順
  - 始点は、入口（コルーチンなら各ラベル）と、周回するループ
  - パスの番号: `starts` は始点の順で 0 から増え、`weights` は死んでいない分岐だけにあって 0 から減らずに並び、
    始点の番号と通ったアームの重みの和が、`listed` の中の位置に等しい。数が頭打ちなら、番号は付かない。
    並んでいない関数でも、いちばん大きい重みの和が最後の番号に届く。番号の欄が無い古いダンプでは、番号は調べない
  - arms / branches / totals が分岐の一覧から計算し直した値に等しい
  - ソース位置: `at` は `path:line:column` の形、`from` は 6 語のどれかで分岐の種類 (cond / switch) と合う、
    `resume` は always が 1、`macros` は空でない文字列の列、関数の中では全部の分岐に `from` があるか全部に無い、
    totals.placed が `at` を持つ分岐の数に等しい。`at` のファイルがカレントディレクトリから読めるときは、
    行と桁がファイルの中に収まっていることも調べる（ダンプを作ったのと同じフォルダで走らせること）
"""

import json
import os
import re
import sys

ENDS = ["return", "repeat", "abort", "diverges", "unreachable", "fault"]
# What a decision is made of, and whether lowering writes that as a switch.
FROM = {"branch": False, "switch": True, "drop": False, "resume": False, "poll": True, "state": True}
PLACE = re.compile(r"^(.+):([1-9][0-9]*):([1-9][0-9]*)$")
sources = {}


def lines_of(path):
    """The lines of a source file, or None if it can't be read from here."""
    if path not in sources:
        try:
            with open(path, encoding="utf-8") as file:
                sources[path] = file.read().split("\n")
        except (OSError, UnicodeDecodeError):
            sources[path] = None
    return sources[path]


def check_place(where, what, at):
    """A place has the form of an error's, and is inside its file if that can be read."""
    found = PLACE.match(at) if isinstance(at, str) else None
    if not found:
        return fail(where, f"{what} is at {at!r}, which is no path:line:column")
    lines = lines_of(found.group(1))
    if lines is None:
        return 0
    line, column = int(found.group(2)), int(found.group(3))
    if line > len(lines) or column > len(lines[line - 1]) + 1:
        return fail(where, f"{what} is at {at}, which is outside the file")
    return 0


def fail(where, message):
    print(f"error: {where}: {message}")
    return 1


def check_function(function, limit):
    name = function["name"]
    errors = 0
    decisions = function["decisions"]
    arms = sum(d["arms"] for d in decisions)
    branches = 0
    for index, d in enumerate(decisions):
        kind = d["kind"]
        if kind == "cond":
            if d["arms"] != 2 or "keys" in d:
                errors += fail(name, f"decision {index} is a cond with other than two arms")
        elif kind == "switch":
            if len(d["keys"]) + 1 != d["arms"]:
                errors += fail(name, f"decision {index} has {d['arms']} arms for {len(d['keys'])} lists of keys")
            if not all(isinstance(key, str) and key.isdigit() and str(int(key)) == key and int(key) < 2**128
                       for keys in d["keys"] for key in keys):
                errors += fail(name, f"decision {index} has keys that are not numbers in strings: {d['keys']}")
            if "always" in d:
                errors += fail(name, f"decision {index} is a switch with an arm that it always takes")
        else:
            errors += fail(name, f"decision {index} has the kind {kind}")
        unreachable = d.get("unreachable", [])
        if any(arm >= d["arms"] for arm in unreachable) or sorted(set(unreachable)) != unreachable:
            errors += fail(name, f"decision {index} lists unreachable arms {unreachable}")
        if "from" in d:
            if d["from"] not in FROM or FROM[d["from"]] != (kind == "switch"):
                errors += fail(name, f"decision {index} is a {kind} from {d['from']!r}")
            if d["from"] == "resume" and d.get("always") != 1:
                errors += fail(name, f"decision {index} is from a resume, and doesn't always take arm 1")
            macros = d.get("macros")
            if macros is not None and not (macros and all(isinstance(it, str) and it for it in macros)):
                errors += fail(name, f"decision {index} has the macros {macros!r}")
            if "at" in d:
                errors += check_place(name, f"decision {index}", d["at"])
        elif "at" in d or "macros" in d:
            errors += fail(name, f"decision {index} has a place but nothing that it is from")
        if d.get("dead"):
            pass
        elif "always" in d:
            branches += 0 if d["always"] in unreachable else 1
        else:
            branches += d["arms"] - len(unreachable)
    if len({"from" in d for d in decisions}) > 1:
        errors += fail(name, "only some of the decisions say what they are from")
    if "at" in function:
        errors += check_place(name, "the function", function["at"])
    if function["arms"] != arms:
        errors += fail(name, f"arms is {function['arms']}, and the decisions have {arms}")
    if function["branches"] != branches:
        errors += fail(name, f"branches is {function['branches']}, and the decisions give {branches}")

    ends = function["ends"]
    if list(ends) != ENDS:
        errors += fail(name, f"ends has the keys {list(ends)}")
    paths = function["paths"]
    if sum(ends.values()) != paths and paths < 2**64 - 1:
        errors += fail(name, f"paths is {paths}, and the ends add up to {sum(ends.values())}")
    if any(loop >= function["loops"] for loop in function["repeating"]):
        errors += fail(name, "a repeating loop has no such number")
    if (ends["repeat"] != 0) != (len(function["repeating"]) != 0):
        errors += fail(name, "the repeating loops and the paths that end in a repeat disagree")
    if function["entry"] == "start" and function["labels"]:
        errors += fail(name, "a function that is no coroutine starts paths at labels")

    starts = [["entry"]] if function["entry"] == "start" else [["label", it] for it in function["labels"]]
    starts += [["loop", it] for it in function["repeating"]]
    # A dump of a compiler from before the numbers has neither field.
    is_old = "starts" not in function and not any("weights" in d for d in decisions)
    numbered = function.get("starts")
    if not is_old and (numbered is None) != (paths >= 2**64 - 1):
        errors += fail(name, f"starts is {numbered}, for {paths} paths")
    if numbered is not None:
        bases = [number for _, number in numbered]
        if [start for start, _ in numbered] != starts:
            errors += fail(name, f"starts is {numbered}, and the function's are {starts}")
        most = bases[-1] if bases else -1
        for d in decisions:
            open_arms = [d["always"]] if "always" in d else range(d["arms"])
            most += max((w for arm, w in enumerate(d.get("weights", [])) if arm in open_arms
                         and arm not in d.get("unreachable", [])), default=0)
        if most < paths - 1:
            errors += fail(name, f"no path's number is over {most}, and there are {paths} paths")
        if bases and (bases[0] != 0 or sorted(set(bases)) != bases or bases[-1] >= paths):
            errors += fail(name, f"starts is {numbered}, for {paths} paths")
    for index, d in enumerate(decisions):
        weights = d.get("weights")
        if (weights is None) != (numbered is None or d.get("dead", False)):
            errors += fail(name, f"decision {index} has the weights {weights}")
        elif weights is not None and (len(weights) != d["arms"] or weights[0] != 0 or sorted(weights) != weights
                                      or weights[-1] > paths):
            errors += fail(name, f"decision {index} has the weights {weights}, for {paths} paths")

    listed = function["listed"]
    if listed is None:
        if paths <= limit and paths < 2**64 - 1:
            errors += fail(name, f"{paths} paths are within the limit, but not listed")
        return errors, 1
    if paths > limit or paths >= 2**64 - 1:
        errors += fail(name, f"{paths} paths are over the limit, but listed")
    if len(listed) != paths:
        errors += fail(name, f"{len(listed)} paths are listed of {paths}")

    first = {tuple(start): number for start, number in numbered or []}
    tally = dict.fromkeys(ENDS, 0)
    taken = set()
    last_start, last_choices = None, None
    seen_starts = []
    for place, path in enumerate(listed):
        # A choice out of range is reported below.
        weights = [dict(enumerate(decisions[decision].get("weights", []))).get(arm, 0) if decision < len(decisions)
                   else 0 for decision, arm in path["choices"]]
        number = first.get(tuple(path["start"]), 0) + sum(weights)
        if not is_old and number != place:
            errors += fail(name, f"path {place} has the number {number}")
        start, choices, end = path["start"], path["choices"], path["end"]
        if start not in starts:
            errors += fail(name, f"a path starts at {start}")
        if start != last_start:
            if start in seen_starts:
                errors += fail(name, f"the paths from {start} are not together")
            seen_starts.append(start)
            last_start, last_choices = start, None
        if end[0] not in ENDS or (end[0] == "repeat") != (len(end) == 2):
            errors += fail(name, f"a path ends at {end}")
        else:
            tally[end[0]] += 1
            if end[0] == "repeat" and end[1] not in function["repeating"]:
                errors += fail(name, f"a path ends at {end}, which is no repeating loop")
        before = -1
        for decision, arm in choices:
            if decision <= before or decision >= len(decisions):
                errors += fail(name, f"a path's choices {choices} are out of order")
                break
            before = decision
            d = decisions[decision]
            if arm >= d["arms"] or d.get("always", arm) != arm or arm in d.get("unreachable", []):
                errors += fail(name, f"a path takes arm {arm} of decision {decision}")
            if d.get("dead"):
                errors += fail(name, f"a path reaches decision {decision}, which is dead")
            taken.add((decision, arm))
        if last_choices is not None and not last_choices < choices:
            errors += fail(name, f"the paths {last_choices} and {choices} are out of order or the same")
        last_choices = choices
    if seen_starts != [it for it in starts if it in seen_starts]:
        errors += fail(name, f"the starts come in the order {seen_starts}")
    if tally != ends and len(listed) == paths:
        errors += fail(name, f"the listed paths end as {tally}, and the count says {ends}")
    wanted = set()
    for index, d in enumerate(decisions):
        if d.get("dead"):
            continue
        for arm in [d["always"]] if "always" in d else range(d["arms"]):
            if arm not in d.get("unreachable", []):
                wanted.add((index, arm))
    if taken != wanted and len(listed) == paths:
        errors += fail(name, f"the paths take {sorted(taken ^ wanted)} or not, against the decisions")
    return errors, 0


def check(path):
    with open(path, encoding="utf-8") as file:
        dump = json.load(file)
    errors = 0
    if dump["version"] != 1:
        errors += fail(path, f"version {dump['version']}")
    totals = {"functions": 0, "decisions": 0, "placed": 0, "arms": 0, "branches": 0, "paths": 0, "unlisted": 0}
    ends = dict.fromkeys(ENDS, 0)
    ids = set()
    for function in dump["functions"]:
        found, unlisted = check_function(function, dump["limit"])
        errors += found
        if function["id"] in ids:
            errors += fail(function["name"], f"the id {function['id']} is there twice")
        ids.add(function["id"])
        totals["functions"] += 1
        totals["decisions"] += len(function["decisions"])
        totals["placed"] += sum("at" in d for d in function["decisions"])
        totals["arms"] += function["arms"]
        totals["branches"] += function["branches"]
        totals["paths"] += function["paths"]
        totals["unlisted"] += unlisted
        for end in ENDS:
            ends[end] += function["ends"][end]
    saturated = any(f["paths"] >= 2**64 - 1 for f in dump["functions"]) or totals["paths"] >= 2**64 - 1
    for key, value in totals.items():
        if dump["totals"][key] != value and not (saturated and key == "paths"):
            errors += fail(path, f"totals.{key} is {dump['totals'][key]}, and the functions give {value}")
    if dump["totals"]["ends"] != ends and not saturated:
        errors += fail(path, f"totals.ends is {dump['totals']['ends']}, and the functions give {ends}")
    print(f"{path}: {totals['functions']} functions, {totals['decisions']} decisions ({totals['placed']} placed), "
          f"{dump['totals']['paths']} paths, {totals['unlisted']} unlisted, {errors} errors")
    return errors


if __name__ == "__main__":
    sys.exit(1 if sum(check(path) for path in sys.argv[1:]) else 0)
