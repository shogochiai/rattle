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
  - arms / branches / totals が分岐の一覧から計算し直した値に等しい
"""

import json
import sys

ENDS = ["return", "repeat", "abort", "diverges", "unreachable", "fault"]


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
        if d.get("dead"):
            pass
        elif "always" in d:
            branches += 0 if d["always"] in unreachable else 1
        else:
            branches += d["arms"] - len(unreachable)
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

    listed = function["listed"]
    if listed is None:
        if paths <= limit and paths < 2**64 - 1:
            errors += fail(name, f"{paths} paths are within the limit, but not listed")
        return errors, 1
    if paths > limit or paths >= 2**64 - 1:
        errors += fail(name, f"{paths} paths are over the limit, but listed")
    if len(listed) != paths:
        errors += fail(name, f"{len(listed)} paths are listed of {paths}")

    starts = [["entry"]] if function["entry"] == "start" else [["label", it] for it in function["labels"]]
    starts += [["loop", it] for it in function["repeating"]]
    tally = dict.fromkeys(ENDS, 0)
    taken = set()
    last_start, last_choices = None, None
    seen_starts = []
    for path in listed:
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
    totals = {"functions": 0, "decisions": 0, "arms": 0, "branches": 0, "paths": 0, "unlisted": 0}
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
    print(f"{path}: {totals['functions']} functions, {totals['decisions']} decisions, "
          f"{dump['totals']['paths']} paths, {totals['unlisted']} unlisted, {errors} errors")
    return errors


if __name__ == "__main__":
    sys.exit(1 if sum(check(path) for path in sys.argv[1:]) else 0)
