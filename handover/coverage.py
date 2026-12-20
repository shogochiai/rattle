#!/usr/bin/env python3
"""分母（`rattle mir --dump-paths`）と分子（`rattle interpret --record-paths`）を突き合わせて、
分岐とパスのカバレッジを出す。

    python3 handover/coverage.py --dump APP.json [LIB.json ...] --record RUN1.json [RUN2.json ...]

  --dump FILE...      分母。ここに挙げたダンプの関数だけを集計する（ライブラリのダンプを渡さなければ、
                      ライブラリの関数は数えない）
  --record FILE...    分子。複数の実行の記録は足し合わせる
  --only PREFIX       名前がこれで始まる関数だけを集計する（複数可）
  --functions         関数ごとの行も出す
  --missed            通っていないパスと分岐を関数ごとに並べる（ダンプに位置があれば、分岐の `path:line:column` と
                      何から出来た分岐か、どのマクロの中かも添える）
  --files             分岐のカバレッジをソースファイルごとにも出す（ダンプの `at` のファイル名で分ける。
                      位置の無い分岐は「(no place)」にまとめる）
  --json FILE         集計を JSON でも書く
  --strict            整合性の警告が 1 つでもあれば終了コード 1
  --root-not-dumped   記録が、ダンプを渡さないクレートの実行のものだと言う（テストを選んで走らせる
                      ハーネスのように）。言わなければ、記録の `crate`（`main` を走らせたクレート）のダンプが
                      無いこと、そのクレートの関数がダンプに無いことを警告する（別のプログラムのダンプの取り違え）
  --leave-out END...  この終わり方のパスを分母からも分子からも外す。例: `--leave-out diverges abort` で
                      panic や exit に入るパスを数えない（panic しないと証明された関数なら、それらは到達不能）

出す数:
  functions   呼ばれた関数 / ダンプにある関数
  branches    通ったアーム / 通れるアーム（ダンプの `branches`。unreachable・定数で消えるアーム・死んだ
              分岐は分母に入らない）
  paths       終わりまで走ったパス / ダンプが数えたパス。`unreachable` と `fault` で終わるパスは
              「カバーすべきパス」ではないので分母に入れない（README の What can't be covered）。
              ダンプがパスを並べていない関数（上限超え）は、通ったパスが分母に入るかを確かめられないので、
              その数を「未照合」として別に出す。記録の側が上限を超えた関数（unlisted > 0）は、
              通ったパスの数が下限になるので「>=」を付ける

整合性として調べること（記録とダンプは別々の計算なので、食い違えばどちらかのバグ）:
  - 記録の関数がダンプにあるなら、分岐の数とアームの数が同じ
  - 終わりまで走ったパスは、ダンプが並べたパスのどれか（`--unproved` で動かして到達不能コードに
    入った実行は例外で、警告になる）
  - 途中で切れたパスは、並んだパスのどれかの前半
  - 記録が全部のパスを並べているとき（unlisted が 0）、呼び出し回数 = 入口から始まるパスの回数、
    各アームの回数 = そのアームを通るパスの回数の合計
  - 記録の関数が 1 つもダンプに無ければ、別のプログラムの記録か、別のビルドのダンプを渡している

関数は名前の先頭のクレートで数える。プログラムのダンプには、コンパイラが書き足した `global::extern-*` が
あるが、これは `global` の行に入れ、どのダンプから来たかを添える。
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


def without_places(function):
    """A function as its dump has it, but for where it is written. Two dumps of one function name
    its file as their own command lines did."""
    plain = {key: value for key, value in function.items() if key != "at"}
    plain["decisions"] = [
        {key: value for key, value in decision.items() if key not in ("at", "from", "macros")}
        for decision in function["decisions"]]
    return plain


def place_of(decision):
    """What a dump says of where a decision is written, for a person to read."""
    if "from" not in decision:
        return ""
    text = f" ({decision['from']}"
    if "at" in decision:
        text += f" at {decision['at']}"
    if decision.get("macros"):
        text += " in " + " > ".join(f"{name}!" for name in decision["macros"])
    return text + ")"


def file_of(decision):
    return decision["at"].rsplit(":", 2)[0] if "at" in decision else "(no place)"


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
    # A `poll` of a coroutine that has finished is a call that starts no path, so there can be more calls than starts.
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


# No run of a program whose proofs check ends a path in these ways, so they are not paths to cover.
NEVER_COVERED = ("unreachable", "fault")


def measure(function, taken, warn, left_out=()):
    """One function's coverage. Paths that end in a way that is left out count nowhere."""
    name = function["name"]
    skipped = set(NEVER_COVERED) | set(left_out)
    decisions = function["decisions"]
    open_arms = [(index, arm) for index, decision in enumerate(decisions) for arm in takeable(decision)]
    if len(open_arms) != function["branches"]:
        warn(f"{name}: the dump counts {function['branches']} branches, and its decisions have {len(open_arms)}")
    result = {
        "name": name,
        "id": function["id"],
        "at": function.get("at"),
        "open_arms": [list(pair) for pair in open_arms],
        "calls": 0,
        "branches": function["branches"],
        "branches_taken": 0,
        "paths": function["paths"] - sum(function["ends"].get(end, 0) for end in skipped),
        "paths_taken": 0,
        "paths_unchecked": 0,
        "paths_at_least": False,
        "reached_unreachable": 0,
        "cut": 0,
        "missed_branches": [list(pair) for pair in open_arms],
        "missed_paths": None,
        "off_list": [],
    }
    listed = function["listed"]
    if listed is not None:
        result["missed_paths"] = [
            show(p["start"], p["choices"], p["end"]) for p in listed if p["end"][0] not in skipped]
    if taken is None:
        return result

    result["calls"] = taken.calls
    result["cut"] = sum(taken.cut.values())
    result["paths_at_least"] = taken.unlisted != 0
    result["reached_unreachable"] = sum(1 for key in taken.ended if key[2][0] in NEVER_COVERED)
    if [len(counts) for counts in taken.arms] != [decision["arms"] for decision in decisions]:
        warn(f"{name}: the record and the dump disagree on its decisions; is the record of this MIR?")
        return result
    check_counts(function, taken, warn)

    hit = {(index, arm) for index, counts in enumerate(taken.arms) for arm, count in enumerate(counts) if count}
    result["branches_taken"] = len(hit & set(open_arms))
    result["missed_branches"] = [list(pair) for pair in open_arms if pair not in hit]
    for index, arm in sorted(hit - set(open_arms)):
        warn(f"{name}: the run took arm {arm} of decision {index}, which the dump says no path takes")

    ended = {key for key in taken.ended if key[2][0] not in skipped}
    if listed is None:
        # More paths than the dump's limit: nothing says which of the run's are among them.
        result["paths_unchecked"] = len(ended)
        return result
    known = {key_of(path) + (tuple(path["end"]),) for path in listed}
    prefixes = set()
    for start, choices, _ in known:
        for length in range(len(choices) + 1):
            prefixes.add((start, choices[:length]))
    wanted = {key for key in known if key[2][0] not in skipped}
    covered = ended & wanted
    result["paths_taken"] = len(covered)
    result["missed_paths"] = [show(*key) for key in sorted(wanted - covered)]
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
    parser.add_argument("--files", action="store_true")
    parser.add_argument("--json", metavar="FILE")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--root-not-dumped", action="store_true")
    parser.add_argument("--leave-out", nargs="+", default=[], metavar="END",
                        choices=["return", "repeat", "abort", "diverges"])
    options = parser.parse_args()

    warnings = []

    def warn(message):
        warnings.append(message)
        print(f"warning: {message}", file=sys.stderr)

    functions = {}
    order = []
    dumped = set()
    for path in options.dump:
        with open(path) as file:
            dump = json.load(file)
        if dump["version"] != 1:
            sys.exit(f"error: {path} has version {dump['version']}, and this reads version 1")
        dumped.add(dump["crate"])
        for function in dump["functions"]:
            if options.only and not any(function["name"].startswith(prefix) for prefix in options.only):
                continue
            if function["id"] in functions:
                # A program's own copy of a library's function, such as `global::extern-*`, is in each
                # program's dump. It is one function if the dumps say the same of it.
                if without_places(functions[function["id"]][1]) != without_places(function):
                    warn(f"{function['name']}: two dumps have it, and they differ")
                continue
            functions[function["id"]] = (dump["crate"], function)
            order.append(function["id"])

    taken = {}
    # The functions of the records that are in no dump, each once however many records have it.
    outside = set()
    for path in options.record:
        with open(path) as file:
            record = json.load(file)
        if record["version"] != 1:
            sys.exit(f"error: {path} has version {record['version']}, and this reads version 1")
        inside = 0
        for function in record["functions"]:
            if function["id"] not in functions:
                outside.add(function["id"])
                continue
            inside += 1
            taken.setdefault(function["id"], Taken(function["name"])).add(function, warn)
        if record["functions"] and inside == 0 and not options.only:
            warn(f"{path}: none of its functions are in the dumps; is it a record of the programs that they are of?")
        # The crate whose `main` ran is the one whose dump is easiest to mix up, as the libraries' are the same.
        if not options.only and not options.root_not_dumped:
            own = record["crate"] + "::"
            missing = [f["name"] for f in record["functions"] if f["name"].startswith(own) and f["id"] not in functions]
            if record["crate"] not in dumped:
                warn(f"{path}: it is a record of a run of {record['crate']}, and no dump is of {record['crate']}")
            elif missing:
                warn(f"{path}: {len(missing)} functions of {record['crate']}, such as {missing[0]}, are in none of "
                     f"the dumps; is the dump of {record['crate']} of the program that ran?")

    crates = {}
    results = []
    for id in order:
        dumped_in, function = functions[id]
        # A function counts in the crate that its name starts with. A program's dump also has a few of `global`'s.
        krate = function["name"].split("::")[0] if "::" in function["name"] else dumped_in
        result = measure(function, taken.get(id), warn, options.leave_out)
        result["crate"] = krate
        results.append(result)
        total = crates.setdefault(krate, {key: 0 for key in (
            "functions", "called", "branches", "branches_taken", "paths", "paths_taken",
            "paths_unchecked", "unlisted_functions", "cut", "off_list", "at_least",
            "reached_unreachable")})
        total.setdefault("dumped_in", {})
        if dumped_in != krate:
            total["dumped_in"][dumped_in] = total["dumped_in"].get(dumped_in, 0) + 1
        total["functions"] += 1
        total["called"] += 1 if result["calls"] else 0
        total["branches"] += result["branches"]
        total["branches_taken"] += result["branches_taken"]
        total["cut"] += result["cut"]
        total["cut_at_least"] = total.get("cut_at_least", False) or (result["cut"] and result["paths_at_least"])
        total["off_list"] += len(result["off_list"])
        total["at_least"] += 1 if result["paths_at_least"] else 0
        total["reached_unreachable"] += result["reached_unreachable"]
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
        at_least = ">=" if total["at_least"] else "  "
        print(f"  paths   {at_least}{total['paths_taken']:>7} / {total['paths']:<7} "
              f"{percent(total['paths_taken'], total['paths'])}")
        if total["at_least"]:
            print(f"  {total['at_least']} functions took more paths than their record lists, "
                  f"so the number of paths taken is a lower bound")
        if total["reached_unreachable"]:
            print(f"  {total['reached_unreachable']} paths that the runs took end at an `Unreachable` "
                  f"or a fault, and are in neither number above")
        if total["unlisted_functions"]:
            print(f"  {total['unlisted_functions']} functions have more paths than their dump lists; "
                  f"the runs took {total['paths_unchecked']} paths through them, which are in neither number above")
        if total["cut"]:
            # A path that the record's limit left out of `cut` is only in `unlisted`, with the rest that it left out.
            at_least = "at least " if total["cut_at_least"] else ""
            print(f"  {at_least}{total['cut']} calls were cut short by the end of a run; a path that one was on "
                  f"counts only if another call ran it to its end")
        for dumped_in, count in total["dumped_in"].items():
            print(f"  {count} of these functions are from the dump of {dumped_in}")
        if total["off_list"]:
            print(f"  {total['off_list']} paths that the runs took are not in the dump")
    if outside:
        print(f"{len(outside)} recorded functions are in none of the dumps (or not under --only), and are left out")

    if options.files:
        files = {}
        for result in results:
            decisions = functions[result["id"]][1]["decisions"]
            missed = {tuple(pair) for pair in result["missed_branches"]}
            for decision, arm in result["open_arms"]:
                total = files.setdefault(file_of(decisions[decision]), [0, 0])
                total[1] += 1
                total[0] += 0 if (decision, arm) in missed else 1
        for name in sorted(files):
            taken_arms, arms = files[name]
            print(f"file {name}: branches {taken_arms} / {arms} {percent(taken_arms, arms).strip()}")

    if options.functions or options.missed:
        for result in results:
            if not options.functions and result["calls"] == 0:
                continue
            at_least = ">=" if result["paths_at_least"] else ""
            paths = f"{at_least}{result['paths_taken']}/{result['paths']}"
            if result["missed_paths"] is None:
                paths = f"{at_least}{result['paths_unchecked']} of {result['paths']} (not listed)"
            at = f" ({result['at']})" if result["at"] else ""
            print(f"{result['name']}{at}: calls {result['calls']}, "
                  f"branches {result['branches_taken']}/{result['branches']}, paths {paths}")
            if options.missed:
                decisions = functions[result["id"]][1]["decisions"]
                for decision, arm in result["missed_branches"]:
                    print(f"    not taken: arm {arm} of decision {decision}{place_of(decisions[decision])}")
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
