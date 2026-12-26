#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Reports branch and path coverage: what `rattle mir --dump-paths` says there is to cover, against what
`rattle interpret --record-paths`, or a program made with `rattle bodies --instrument-paths`, says that runs took.

    coverage.py --dump APP.json [LIBRARY.json ...] --record RUN.json [RUN.json ...]

  --dump FILE...      Only the functions of these dumps are counted.
  --record FILE...    The records of several runs are added up.
  --instrumented FILE...
                      What `rattle bodies --instrumented-output` wrote for the crates of a compiled program: which of
                      their functions record. Its record can't say that.
  --only PREFIX       Count only functions whose name starts so. Can be given more than once.
  --functions         Also print a line for each function.
  --missed            List the arms and paths that no run took, with the places of the decisions.
  --files             Also give the branch coverage of each source file.
  --json FILE         Also write the numbers as JSON.
  --strict            Exit with 1 if there is any warning.
  --root-not-dumped   The records are of a crate that has no dump here, such as a test harness.
  --leave-out END...  Don't count paths with these ends, as in `--leave-out diverges abort` for functions that
                      are proved never to panic.

It prints for each crate:

  functions   those that a run called, out of those in the dumps
  branches    the arms that a run took, out of those that a path can take (the dump's `branches`)
  paths       the paths that a run took to their end, out of those that the dump counts. Paths that end in
              `unreachable` or `fault` aren't ones to cover, so they are in neither number. Nor are those of a
              function with more paths than its dump lists: the report says how many of them the runs took.

A dump and a record come from different code, so this also checks each against the other, and warns where:

  - a function's `mir_hash` differs, so that the record is of other code, and is left out
  - a function doesn't have the same decisions in both
  - a run took a path that the dump doesn't list, or was cut short on one that starts none of them
  - a function's counts don't add up, where the record lists every path
  - none of a record's functions are in the dumps
  - a record says in `incomplete` that it lacks something, or doesn't say that it lacks nothing. A path that such a run
    took can then be missing here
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


def merged(record, names, path, warn):
    """The record of a compiled program (version 2) in the form of the interpreter's, with its roots added up."""
    functions = {}
    for root in record["roots"]:
        for function in root["functions"]:
            id = function["id"]
            if id not in names:
                functions.setdefault(id, {"id": id, "name": id, "mir_hash": None, "calls": 0, "arms": [], "taken": []})
                continue
            name, shape = names[id]
            mine = functions.setdefault(id, {
                "id": id, "name": name, "mir_hash": function["mir_hash"], "calls": 0,
                "arms": [[0] * arms for arms in shape], "taken": []})
            if mine["mir_hash"] != function["mir_hash"]:
                warn(f"{path}: {name} has two hashes")
                mine["mir_hash"] = None
            mine["calls"] += function["calls"]
            mine["taken"] += function["taken"]
            for taken in function["taken"]:
                for decision, arm in taken["choices"]:
                    if decision < len(shape) and arm < shape[decision]:
                        mine["arms"][decision][arm] += taken["count"]
    return [dict(function, cut=[], unlisted=0) for function in functions.values()]


KEYS = ("capacity", "uninstrumented", "threads", "forks", "skipped")


def losses(record, has_lists):
    """What a record lacks, or doesn't say, as texts."""
    lacks = record.get("incomplete")
    if not isinstance(lacks, dict):
        return ["it doesn't say what it lacks"]
    found = [f"it doesn't say its `{key}`" for key in KEYS if key not in lacks]
    for key, value in lacks.items():
        if key == "uninstrumented" and value is None:
            if not has_lists:
                found.append("it can't say which functions don't record, so give the lists with --instrumented")
        elif value != 0 and value != []:
            found.append(f"it lacks something: `{key}` is {json.dumps(value)}")
    return found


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
    parser = argparse.ArgumentParser(description="Branch and path coverage of recorded runs.")
    parser.add_argument("--dump", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--record", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--instrumented", nargs="+", default=[], metavar="FILE")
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

    for path in options.instrumented:
        with open(path) as file:
            listed = json.load(file)
        if listed["version"] != 1:
            sys.exit(f"error: {path} has version {listed['version']}, and this reads version 1")
        for function in listed["functions"]:
            _, dumped_as = functions.get(function["id"], (None, None))
            if dumped_as is None:
                continue
            if function["mir_hash"] != dumped_as["mir_hash"]:
                warn(f"{path}: {function['name']} has another `mir_hash` than in the dump")
            # A program's allocator never records, since the recorder allocates too.
            elif not function["is_instrumented"] and not function["name"].startswith("global::"):
                warn(f"{path}: {function['name']} doesn't record its paths")

    taken = {}
    # The functions of the records that are in no dump, each once however many records have it.
    outside = set()
    for path in options.record:
        with open(path) as file:
            record = json.load(file)
        if record["version"] not in (1, 2):
            sys.exit(f"error: {path} has version {record['version']}, and this reads versions 1 and 2")
        for loss in losses(record, options.instrumented):
            warn(f"{path}: {loss}")
        if record["version"] == 2:
            shapes = {id: (function["name"], [decision["arms"] for decision in function["decisions"]])
                      for id, (_, function) in functions.items()}
            record["functions"] = merged(record, shapes, path, warn)
        inside = 0
        for function in record["functions"]:
            if function["id"] not in functions:
                outside.add(function["id"])
                continue
            inside += 1
            if function["mir_hash"] != functions[function["id"]][1]["mir_hash"]:
                warn(f"{path}: {function['name']} has another `mir_hash` than in the dump, so it is left out")
                continue
            taken.setdefault(function["id"], Taken(function["name"])).add(function, warn)
        if record["functions"] and inside == 0 and not options.only:
            warn(f"{path}: none of its functions are in the dumps; is it a record of the programs that they are of?")
        # The crate whose `main` ran is the one whose dump is easiest to mix up, as the libraries' are the same.
        # A compiled program's record doesn't name it.
        if "crate" in record and not options.only and not options.root_not_dumped:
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
            if not options.functions and not result["missed_branches"] and not result["missed_paths"]:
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
