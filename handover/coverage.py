#!/usr/bin/env python3
"""分母（`rattle mir --dump-paths`）と分子（`rattle interpret --record-paths`）を突き合わせて、
分岐とパスのカバレッジを出す。

    python3 handover/coverage.py --dump APP.json [LIB.json ...] --record RUN1.json [RUN2.json ...]

  --dump FILE...      分母。ここに挙げたダンプの関数だけを集計する（ライブラリのダンプを渡さなければ、
                      ライブラリの関数は数えない）
  --record FILE...    分子。複数の実行の記録は足し合わせる
  --only PREFIX       名前がこれで始まる関数だけを集計する（複数可）
  --functions         関数ごとの行も出す
  --missed            通っていないパスと分岐を関数ごとに並べる
  --json FILE         集計を JSON でも書く
  --strict            整合性の警告が 1 つでもあれば終了コード 1

出す数:
  functions   呼ばれた関数 / ダンプにある関数
  branches    通ったアーム / 通れるアーム（ダンプの `branches`。unreachable・定数で消えるアーム・死んだ
              分岐は分母に入らない）
  paths       終わりまで走ったパス / ダンプが数えたパス。ダンプがパスを並べていない関数（上限超え）は、
              通ったパスが分母に入るかを確かめられないので、その数を「未照合」として別に出す

整合性として調べること（記録とダンプは別々の計算なので、食い違えばどちらかのバグ）:
  - 記録の関数がダンプにあるなら、分岐の数とアームの数が同じ
  - 終わりまで走ったパスは、ダンプが並べたパスのどれか（`--unproved` で動かして到達不能コードに
    入った実行は例外で、警告になる）
  - 途中で切れたパスは、並んだパスのどれかの前半
  - 記録が全部のパスを並べているとき（unlisted が 0）、呼び出し回数 = 入口から始まるパスの回数、
    各アームの回数 = そのアームを通るパスの回数の合計
"""

import argparse
import json
import sys


def key_of(path):
    """A path's name: its start and its choices."""
    return (tuple(path["start"]), tuple(tuple(choice) for choice in path["choices"]))


def show(start, choices, end=None):
    text = " ".join(str(part) for part in start)
    text += " " + json.dumps([list(choice) for choice in choices], separators=(",", ":"))
    if end is not None:
        text += " " + " ".join(str(part) for part in end)
    return text


def takeable(decision):
    """The arms of a decision that a path can take."""
    if decision.get("dead"):
        return []
    unreachable = set(decision.get("unreachable", []))
    if "always" in decision:
        return [] if decision["always"] in unreachable else [decision["always"]]
    return [arm for arm in range(decision["arms"]) if arm not in unreachable]


class Taken:
    """What the records say of one function, summed."""

    def __init__(self, name):
        self.name = name
        self.calls = 0
        self.arms = None
        self.ended = {}   # (start, choices, end) -> count
        self.cut = {}     # (start, choices) -> count
        self.unlisted = 0

    def add(self, function, warn):
        self.calls += function["calls"]
        arms = function["arms"]
        if self.arms is None:
            self.arms = [list(counts) for counts in arms]
        elif [len(counts) for counts in arms] != [len(counts) for counts in self.arms]:
            warn(f"{self.name}: two records disagree on its decisions")
        else:
            for mine, more in zip(self.arms, arms):
                for arm, count in enumerate(more):
                    mine[arm] += count
        for path in function["taken"]:
            key = key_of(path) + (tuple(path["end"]),)
            self.ended[key] = self.ended.get(key, 0) + path["count"]
        for path in function["cut"]:
            key = key_of(path)
            self.cut[key] = self.cut.get(key, 0) + path["count"]
        self.unlisted += function["unlisted"]


def check_counts(function, taken, warn):
    """A record that lists every path that its run took counts each thing twice, in ways that agree."""
    name = taken.name
    if taken.unlisted != 0:
        return
    starts = sum(count for (start, _, _), count in taken.ended.items() if start[0] != "loop")
    starts += sum(count for (start, _), count in taken.cut.items() if start[0] != "loop")
    if function["entry"] == "start" and starts != taken.calls:
        warn(f"{name}: {taken.calls} calls, but {starts} paths from its entry")
    if function["entry"] == "resume" and starts > taken.calls:
        warn(f"{name}: {taken.calls} calls, but {starts} paths from its labels")
    sums = [[0] * len(counts) for counts in taken.arms]
    for paths in (taken.ended, taken.cut):
        for key, count in paths.items():
            for decision, arm in key[1]:
                if decision < len(sums) and arm < len(sums[decision]):
                    sums[decision][arm] += count
                else:
                    warn(f"{name}: a path takes arm {arm} of decision {decision}, which it doesn't have")
    if sums != taken.arms:
        warn(f"{name}: its arms were taken {taken.arms} times, but its paths take them {sums} times")


def measure(function, taken, warn):
    """One function's coverage."""
    name = function["name"]
    decisions = function["decisions"]
    open_arms = [(index, arm) for index, decision in enumerate(decisions) for arm in takeable(decision)]
    if len(open_arms) != function["branches"]:
        warn(f"{name}: the dump counts {function['branches']} branches, and its decisions have {len(open_arms)}")
    result = {
        "name": name,
        "id": function["id"],
        "calls": 0,
        "branches": function["branches"],
        "branches_taken": 0,
        "paths": function["paths"],
        "paths_taken": 0,
        "paths_unchecked": 0,
        "cut": 0,
        "missed_branches": [list(pair) for pair in open_arms],
        "missed_paths": None,
        "off_list": [],
    }
    listed = function["listed"]
    if listed is not None:
        result["missed_paths"] = [show(p["start"], p["choices"], p["end"]) for p in listed]
    if taken is None:
        return result

    result["calls"] = taken.calls
    result["cut"] = len(taken.cut)
    if [len(counts) for counts in taken.arms] != [decision["arms"] for decision in decisions]:
        warn(f"{name}: the record and the dump disagree on its decisions; is the record of this MIR?")
        return result
    check_counts(function, taken, warn)

    hit = {(index, arm) for index, counts in enumerate(taken.arms) for arm, count in enumerate(counts) if count}
    result["branches_taken"] = len(hit & set(open_arms))
    result["missed_branches"] = [list(pair) for pair in open_arms if pair not in hit]
    for index, arm in sorted(hit - set(open_arms)):
        warn(f"{name}: the run took arm {arm} of decision {index}, which the dump says no path takes")

    if listed is None:
        # More paths than the dump's limit: nothing says which of the run's are among them.
        result["paths_unchecked"] = len(taken.ended)
        return result
    known = {key_of(path) + (tuple(path["end"]),) for path in listed}
    prefixes = set()
    for start, choices, _ in known:
        for length in range(len(choices) + 1):
            prefixes.add((start, choices[:length]))
    covered = set(taken.ended) & known
    result["paths_taken"] = len(covered)
    result["missed_paths"] = [show(*key) for key in sorted(known - covered)]
    for key in sorted(set(taken.ended) - known):
        result["off_list"].append(show(*key))
        warn(f"{name}: the run took a path that the dump doesn't list: {show(*key)}")
    for key in sorted(taken.cut):
        if key not in prefixes:
            warn(f"{name}: the run was cut on a path that starts no listed one: {show(*key)}")
    return result


def percent(part, whole):
    return "    -" if whole == 0 else f"{100 * part / whole:5.1f}%"


def main():
    parser = argparse.ArgumentParser(description="Branch and path coverage of interpreted runs.")
    parser.add_argument("--dump", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--record", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--only", action="append", default=[], metavar="PREFIX")
    parser.add_argument("--functions", action="store_true")
    parser.add_argument("--missed", action="store_true")
    parser.add_argument("--json", metavar="FILE")
    parser.add_argument("--strict", action="store_true")
    options = parser.parse_args()

    warnings = []

    def warn(message):
        warnings.append(message)
        print(f"warning: {message}", file=sys.stderr)

    functions = {}
    order = []
    for path in options.dump:
        with open(path) as file:
            dump = json.load(file)
        if dump["version"] != 1:
            sys.exit(f"error: {path} has version {dump['version']}, and this reads version 1")
        for function in dump["functions"]:
            if options.only and not any(function["name"].startswith(prefix) for prefix in options.only):
                continue
            if function["id"] in functions:
                warn(f"{function['name']}: two dumps have it")
                continue
            functions[function["id"]] = (dump["crate"], function)
            order.append(function["id"])

    taken = {}
    outside = 0
    for path in options.record:
        with open(path) as file:
            record = json.load(file)
        if record["version"] != 1:
            sys.exit(f"error: {path} has version {record['version']}, and this reads version 1")
        for function in record["functions"]:
            if function["id"] not in functions:
                outside += 1
                continue
            taken.setdefault(function["id"], Taken(function["name"])).add(function, warn)

    crates = {}
    results = []
    for id in order:
        krate, function = functions[id]
        result = measure(function, taken.get(id), warn)
        result["crate"] = krate
        results.append(result)
        total = crates.setdefault(krate, {key: 0 for key in (
            "functions", "called", "branches", "branches_taken", "paths", "paths_taken",
            "paths_unchecked", "unlisted_functions", "cut", "off_list")})
        total["functions"] += 1
        total["called"] += 1 if result["calls"] else 0
        total["branches"] += result["branches"]
        total["branches_taken"] += result["branches_taken"]
        total["cut"] += result["cut"]
        total["off_list"] += len(result["off_list"])
        if function["listed"] is None:
            total["unlisted_functions"] += 1
            total["paths_unchecked"] += result["paths_unchecked"]
        else:
            total["paths"] += result["paths"]
            total["paths_taken"] += result["paths_taken"]

    for krate, total in crates.items():
        print(f"crate {krate}")
        print(f"  functions {total['called']:>7} / {total['functions']:<7} {percent(total['called'], total['functions'])}")
        print(f"  branches  {total['branches_taken']:>7} / {total['branches']:<7} "
              f"{percent(total['branches_taken'], total['branches'])}")
        print(f"  paths     {total['paths_taken']:>7} / {total['paths']:<7} "
              f"{percent(total['paths_taken'], total['paths'])}")
        if total["unlisted_functions"]:
            print(f"  {total['unlisted_functions']} functions have more paths than their dump lists; "
                  f"the runs took {total['paths_unchecked']} paths through them, which are in neither number above")
        if total["cut"]:
            print(f"  {total['cut']} paths were cut short by the end of a run, and count as not covered")
        if total["off_list"]:
            print(f"  {total['off_list']} paths that the runs took are not in the dump")
    if outside:
        print(f"{outside} recorded functions are in none of the dumps (or not under --only), and are left out")

    if options.functions or options.missed:
        for result in results:
            if not options.functions and result["calls"] == 0:
                continue
            paths = f"{result['paths_taken']}/{result['paths']}"
            if result["missed_paths"] is None:
                paths = f"{result['paths_unchecked']} of {result['paths']} (not listed)"
            print(f"{result['name']}: calls {result['calls']}, "
                  f"branches {result['branches_taken']}/{result['branches']}, paths {paths}")
            if options.missed:
                for decision, arm in result["missed_branches"]:
                    print(f"    not taken: arm {arm} of decision {decision}")
                for path in result["missed_paths"] or []:
                    print(f"    not covered: {path}")

    if options.json:
        with open(options.json, "w") as file:
            json.dump({"crates": crates, "functions": results, "warnings": warnings}, file, indent=1)
            file.write("\n")
    if warnings:
        print(f"{len(warnings)} warnings", file=sys.stderr)
    return 1 if warnings and options.strict else 0


if __name__ == "__main__":
    sys.exit(main())
