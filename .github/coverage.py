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
  --json FILE         Also write the numbers as JSON. Another tool's file of that name is an error, and stays. So is a
                      link to a file.
  --proof FILE...     What `rattle typing --proof-output` wrote for a dumped crate. Each has to show that the very MIR
                      of the dump is proved, or the status is 5. It also sorts the dumps' paths, as
                      "The paths' accounts" below says, and changes no other number. The hash is of the functions'
                      bodies, so this can't tell a proof of older contracts or type definitions.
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

The paths' accounts, with --proof, have each path of a function that the dump lists in just one place:

  covered             A run took it to its end.
  proved_unreachable  It ends in `unreachable` or `fault`, no run took it, and a proof that is taken has its function
                      among the `proved_items`. That is all that a proof says of single paths: an arm that a run missed
                      in a proved function can still be one to test.
  contradicted        The same, but a run took it. So a proof rests on something false, or a file is wrong. A path that
                      only the record has is here too, as for a function with more paths than its dump lists.
  unclassified        Any other. All paths of `excluded_unused_private_consts` that no run took are here, however they
                      end, since those constants were not judged. `promoted_from_excluded` counts any that isn't.
  lost                The dump counts it and doesn't list it, or the other way round.

Before it counts, it checks that the files belong together. Its status says what it found, the first that holds:

  3  Another version of the tools wrote a file, or another tool: its `schema` or `schema_version` isn't the one that
     this reads, or it has no `mir_hash`. Nothing is counted. Update the pinned tools, and write the dumps
     and the records again.
  1  The accounts don't close: a `mir_hash` of a record, for the crate or a function, isn't the dump's, so the run was
     of other code. Or a run called a function of a dumped crate that the dump doesn't have, or two dumps of one crate
     have different hashes. The functions that differ are left out. Or a path is `contradicted` or `lost`, or was
     promoted from an excluded constant. Also any warning, with --strict.
  5  A file that --proof names doesn't show that the MIR of a dump is proved. It does so only if it is whole and has the
     proof's schema, exactly the `mir_hash` of its crate's dump, the state "proved", a `judged_count` over 0 and
     `"incomplete": false`. Its `proved_items` and `excluded_unused_private_consts` have to be as many as it counts,
     to have no item in common, and to be together just the functions of the dump. A field that is missing has no
     default, so a file of an older version is refused too. That no function had to be judged is no proof.
  4  The numbers are incomplete, for one of these reasons:
       cfg_target_mismatch  A dump's `effective_cfg` isn't that of its `requested_target`, so it can lack the code of
                            the target and have another's, and 100% of it means nothing.
       missing_mir_hash     A record has `null` for its `mir_hash`, so nothing says which crate it is of. A compiled
                            program can't know it.
  0  None of these

With 1, 4 and 5 it still prints the numbers, to look at. 2 is for a wrong command line, such as a --json that names
another tool's file.

A record has the hash of one whole crate, the one whose `main` ran. Of the other crates it has the hashes of the
functions that the run called. So if a function that no run called has changed there since the dump, nothing says so.

A dump and a record come from different code, so this also checks each against the other, and warns where:

  - a function doesn't have the same decisions in both
  - a run took a path that the dump doesn't list, or was cut short on one that starts none of them
  - a function's counts don't add up, where the record lists every path
  - none of a record's functions are in the dumps
  - a record says in `incomplete` that it lacks something, or doesn't say that it lacks nothing. A path that such a run
    took can then be missing here
"""

import argparse
import json
import os
import re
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


def merged(record, names, path, differs):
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
                differs(f"{path}: {name} has two hashes")
                mine["mir_hash"] = None
            mine["calls"] += function["calls"]
            mine["taken"] += function["taken"]
            for taken in function["taken"]:
                for decision, arm in taken["choices"]:
                    if decision < len(shape) and arm < shape[decision]:
                        mine["arms"][decision][arm] += taken["count"]
    return [dict(function, cut=[], unlisted=0) for function in functions.values()]


# The head that a dump, a record and a proof have in common. `mir_paths` and `library/record` write it.
SCHEMA_VERSION = 1
DUMP, RECORD, INSTRUMENTED, PROOF, REPORT = (
    f"rattle-paths/{kind}" for kind in ("dump", "record", "instrumented", "proof", "report"))

# A proof's own version, and the fields that it has to have. None has a default, so an older file is refused as soon as
# there is one more here.
PROOF_VERSION = 2
PROOF_KEYS = ("version", "schema_version", "mir_hash", "crate", "proof", "proved_items",
              "excluded_unused_private_consts")

FAILED, USAGE, DRIFT, INCOMPLETE, UNPROVED = 1, 2, 3, 4, 5


class Drift(Exception):
    """A file that another version of the tools wrote."""


def check_schema(path, found, schema):
    """A file has to say that it is one of these, since another tool's may have fields of the same names."""
    if not isinstance(found, dict) or found.get("schema") != schema:
        has = "no schema"
        if isinstance(found, dict) and "schema" in found:
            has = f"the schema {json.dumps(found['schema'])}"
        raise Drift(f"{path} has {has}, and this reads {schema}")


def read(path, schema, versions, keys):
    """A dump or a record, if it is of the versions that this reads and its head has these keys."""
    with open(path) as file:
        found = json.load(file)
    check_schema(path, found, schema)
    if found.get("version") not in versions:
        known = " and ".join(str(version) for version in versions)
        raise Drift(f"{path} has version {found.get('version')}, and this reads {known}")
    if found.get("schema_version") != SCHEMA_VERSION:
        has = f"schema_version {found['schema_version']}" if "schema_version" in found else "no schema_version"
        raise Drift(f"{path} has {has}, and this reads {SCHEMA_VERSION}")
    for key, kinds in keys.items():
        if key not in found:
            raise Drift(f"{path} has no {key}")
        if not isinstance(found[key], kinds):
            raise Drift(f"{path} has {json.dumps(found[key])} for its {key}")
    check_functions(path, found["functions"] if "functions" in found else [
        function for root in found["roots"] for function in root["functions"]])
    return found


def check_functions(path, functions):
    """Each function of a file has to have its hash."""
    for function in functions:
        if not isinstance(function.get("mir_hash"), str):
            raise Drift(f"{path} has no mir_hash for {function.get('name', function['id'])}")


def cfg_of(target):
    """The `target_arch` and `target_os` that `cfg` has to have for a target such as `arm64-macos` or
    `aarch64-apple-darwin`, or `None` if its name doesn't say."""
    parts = target.split("-")
    if len(parts) < 2:
        return None
    # The vendor may be left out, and what is behind the system isn't of interest here: `x86_64-linux-gnu`.
    has_vendor = len(parts) > 2 and parts[1] not in ("linux", "macos", "darwin", "windows")
    arch, system = parts[0], parts[2 if has_vendor else 1]
    return {"arm64": "aarch64"}.get(arch, arch), {"darwin": "macos"}.get(system, system)


def cfg_mismatch(dump):
    """What is wrong with the target that a dump's crate was read for, as a text, or `None`."""
    asked, cfg = dump["requested_target"], dump["effective_cfg"]
    found = (cfg.get("target_arch"), cfg.get("target_os"))
    wanted = cfg_of(asked)
    if found == wanted:
        return None
    text = f"it was asked for {asked}, and its cfg is {found[0]}/{found[1]}"
    return text if wanted is None else f"{text} in place of {wanted[0]}/{wanted[1]}"


class Refused(Exception):
    """A file that doesn't show that a crate is proved."""


def is_number(value, number):
    """Python takes `true` for 1 and `1.0` too, and JSON doesn't."""
    return type(value) is int and value == number


def unique(pairs):
    """An object of JSON. Which of two fields of one name counts, nothing says."""
    found = dict(pairs)
    if len(found) != len(pairs):
        raise ValueError("it has a field twice")
    return found


def read_ids(name, ids):
    """A list of a proof's items, each once."""
    if not isinstance(ids, list) or not all(
            isinstance(id, str) and re.fullmatch("[0-9a-f]{16}", id) for id in ids):
        raise Refused(f"its {name} is no list of ids")
    if len(set(ids)) != len(ids):
        raise Refused(f"its {name} has an item twice")
    return set(ids)


def read_proof(path, dumped, disputed, members):
    """What a file says of a crate's proofs, if that is a proof of the MIR that the crate's dump is of. Whatever is
    missing, unknown or of another type refuses it: there is no default."""
    try:
        with open(path) as file:
            found = json.load(file, object_pairs_hook=unique)
    except (OSError, ValueError, RecursionError) as error:
        raise Refused(f"it can't be read: {error}") from None
    try:
        check_schema("it", found, PROOF)
    except Drift as error:
        raise Refused(str(error)) from None
    for key in PROOF_KEYS:
        if key not in found:
            raise Refused(f"it has no {key}")
    if not is_number(found["version"], PROOF_VERSION) or not is_number(found["schema_version"], SCHEMA_VERSION):
        raise Refused(f"it has version {json.dumps(found['version'])} and schema_version "
                      f"{json.dumps(found['schema_version'])}, and this reads {PROOF_VERSION} and {SCHEMA_VERSION}")
    crate, hash, proof = found["crate"], found["mir_hash"], found["proof"]
    if not isinstance(hash, str) or not re.fullmatch("[0-9a-f]{64}", hash):
        raise Refused(f"it has {json.dumps(hash)} for its mir_hash")
    if not isinstance(crate, str) or crate not in dumped:
        raise Refused(f"it is of {json.dumps(crate)}, and no dump is")
    if crate in disputed:
        raise Refused(f"the dumps of {crate} have different hashes, so nothing says which code is meant")
    if hash != dumped[crate]:
        raise Refused(f"its mir_hash is another than that of the dump of {crate}, so the proof is of other code")
    if not isinstance(proof, dict):
        raise Refused(f"it has {json.dumps(proof)} for its proof")
    for key in ("state", "judged_count", "incomplete"):
        if key not in proof:
            raise Refused(f"its proof has no {key}")
    state, judged, lacks = proof["state"], proof["judged_count"], proof["incomplete"]
    if state != "proved":
        raise Refused(f"its state is {json.dumps(state)}, and not \"proved\"")
    if type(judged) is not int or judged <= 0:
        raise Refused(f"its judged_count is {json.dumps(judged)}, and nothing is proved where nothing is judged")
    if lacks is not False:
        raise Refused(f"its incomplete is {json.dumps(lacks)}, and not false")

    proved, left_out = read_ids("proved_items", found["proved_items"]), found["excluded_unused_private_consts"]
    if not isinstance(left_out, dict):
        raise Refused(f"it has {json.dumps(left_out)} for its excluded_unused_private_consts")
    for key in ("count", "items"):
        if key not in left_out:
            raise Refused(f"its excluded_unused_private_consts has no {key}")
    excluded = read_ids("excluded_unused_private_consts", left_out["items"])
    if judged != len(proved):
        raise Refused(f"its judged_count is {judged}, and it has {len(proved)} proved_items")
    if not is_number(left_out["count"], len(excluded)):
        raise Refused(f"it counts {json.dumps(left_out['count'])} excluded_unused_private_consts, and has "
                      f"{len(excluded)}")
    if proved & excluded:
        raise Refused(f"{min(proved & excluded)} is in both its proved_items and its excluded_unused_private_consts")
    if proved | excluded != members[crate]:
        raise Refused(f"its items aren't those of the dump of {crate}: "
                      f"{min((proved | excluded) ^ members[crate])} is in only one of them")
    return {"crate": crate, "mir_hash": hash, "judged_count": judged, "file": path,
            "proved_items": sorted(proved), "excluded_unused_private_consts": sorted(excluded)}


def may_promote(id, proofs):
    """Whether a path of this function may count as proved unreachable. Only a proved item's may: a constant that a
    proof leaves out was never judged, whatever else a proof says of it. The dumps of two crates can hold one function,
    so this doesn't ask whose proof it is."""
    return (any(id in proof["proved_items"] for proof in proofs)
            and not any(id in proof["excluded_unused_private_consts"] for proof in proofs))


def account(functions, taken, proofs):
    """Each path that the dumps list, in just one of these places, and how many are counted and not listed."""
    excluded = {id for proof in proofs for id in proof["excluded_unused_private_consts"]}
    found = {"paths": 0, "covered": 0, "proved_unreachable": 0, "contradicted": 0, "unclassified": 0, "lost": 0,
             "promoted_from_excluded": 0, "unlisted_functions": 0}
    for id, (_, function) in functions.items():
        ended = taken[id].ended if id in taken else {}
        may = may_promote(id, proofs)
        listed = {key_of(path) + (tuple(path["end"]),) for path in function["listed"] or ()}
        # What a proof shows of a function's paths is that none gets to an `Unreachable`, whether one is listed or not.
        promoted = {path for path in listed | set(ended) if may and path[2][0] in NEVER_COVERED}
        found["contradicted"] += sum(path in ended for path in promoted)
        if function["listed"] is None:
            found["unlisted_functions"] += 1
            continue
        found["paths"] += function["paths"]
        # Each function's own, so that one that lists too many doesn't hide another's.
        found["lost"] += abs(function["paths"] - len(listed))
        for path in listed:
            if path in ended:
                found["covered"] += path not in promoted
            elif path in promoted and not (id in taken and taken[id].unlisted):
                found["proved_unreachable"] += 1
                found["promoted_from_excluded"] += id in excluded
            else:   # Also where the run took paths that its record doesn't list, since this may be one.
                found["unclassified"] += 1
    return found


KEYS = ("capacity", "uninstrumented", "threads", "forks", "skipped")


def losses(record, has_lists):
    """What a record lacks, or doesn't say, as texts."""
    lacks = record.get("incomplete")
    if not isinstance(lacks, dict):
        return ["it doesn't say what it lacks"]
    found = [f"it doesn't say its `{key}`" for key in KEYS if key not in lacks]
    for key, value in lacks.items():
        if key == "missing_mir_hash":
            continue   # That is a reason of its own.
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


class Foreign(Exception):
    """A file that another tool wrote where the report goes."""


REPORT_HEAD = ('{\n "schema": "%s"' % REPORT).encode()


def report_begin(path):
    with open(path, "rb") as file:
        return file.read(len(REPORT_HEAD))


def check_old_report(path):
    """As `mir_paths` does for its files: what doesn't begin as a report isn't written over."""
    if os.path.isfile(path):
        if os.path.islink(path):
            # Such as /dev/stdout, which a report must not take the place of.
            raise Foreign(f"{path} is a link to a file, so give the file's own name")
        found = report_begin(path)
        if found and found != REPORT_HEAD:
            raise Foreign(f"{path} isn't a report of this script, so writing it would overwrite another tool's file; "
                          f"remove it first")


def remove_old_report(path):
    """An older report must not outlive a run that fails, nor a part of one a run that was killed."""
    check_old_report(path)
    partial = f"{path}.partial"
    if os.path.isfile(partial) and not os.path.islink(partial) and REPORT_HEAD.startswith(report_begin(partial)):
        os.remove(partial)
    if os.path.isfile(path):
        os.remove(path)


def write_report(path, found):
    try:
        write_whole(path, found)
    except OSError as error:
        raise Foreign(f"can't write {path}: {error}") from None


def write_whole(path, found):
    """The report gets its name only once it is whole."""
    text = json.dumps(dict(schema=REPORT, **found), indent=1) + "\n"
    if os.path.exists(path) and not os.path.isfile(path):
        # A pipe or a device.
        with open(path, "w") as file:
            file.write(text)
        return
    partial = f"{path}.partial"
    # This fails if there is one, so what is removed below is this run's own.
    file = open(partial, "x")
    try:
        with file:
            file.write(text)
        check_old_report(path)
        os.replace(partial, path)
    except BaseException:
        if os.path.exists(partial):
            os.remove(partial)
        raise


def percent(part, whole):
    return "    -" if whole == 0 else f"{100 * part / whole:5.1f}%"


def main():
    parser = argparse.ArgumentParser(
        description="Branch and path coverage of recorded runs.",
        epilog="Status: 0, or 1 if a record is of other code than the dumps (or on a warning, with --strict), 3 if "
               "another version of the tools wrote a file, 4 if the numbers are incomplete, 5 if a --proof is refused.")
    parser.add_argument("--dump", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--record", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--instrumented", nargs="+", default=[], metavar="FILE")
    parser.add_argument("--proof", nargs="+", default=[], metavar="FILE")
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
    if options.json:
        try:
            remove_old_report(options.json)
        except (Foreign, OSError) as error:
            print(f"error: {error}", file=sys.stderr)
            return USAGE
    try:
        try:
            return report(options)
        except Drift as error:
            print(f"error: tool version drift, so the pinned tools have to be updated: {error}", file=sys.stderr)
            if options.json:
                write_report(options.json, {"status": "tool version drift", "error": str(error)})
            return DRIFT
    except Foreign as error:
        print(f"error: {error}", file=sys.stderr)
        return USAGE


def report(options):
    warnings = []
    # Where a record isn't of the dumps' code, and why the numbers are incomplete, each as (reason, text).
    unclosed = []
    incomplete = []

    def warn(message):
        warnings.append(message)
        print(f"warning: {message}", file=sys.stderr)

    def differs(message):
        unclosed.append(message)
        warn(message)

    functions = {}
    order = []
    dumped = {}   # crate -> the hash of its dump
    members = {}   # crate -> the ids of its dump's functions
    disputed = set()   # the crates whose dumps have different ones
    everywhere = set()   # the functions of the dumps, also those that --only leaves out
    for path in options.dump:
        dump = read(path, DUMP, (1,), {"mir_hash": str, "rattle_rev": str, "requested_target": str,
                                       "effective_cfg": dict, "proof": dict})
        mismatch = cfg_mismatch(dump)
        if mismatch:
            incomplete.append(("cfg_target_mismatch", f"{path}: {mismatch}"))
        if dumped.setdefault(dump["crate"], dump["mir_hash"]) != dump["mir_hash"]:
            disputed.add(dump["crate"])
            differs(f"{path}: another dump of {dump['crate']} has another `mir_hash`")
        members.setdefault(dump["crate"], set()).update(function["id"] for function in dump["functions"])
        for function in dump["functions"]:
            everywhere.add(function["id"])
            if options.only and not any(function["name"].startswith(prefix) for prefix in options.only):
                continue
            if function["id"] in functions:
                # A program's own copy of a library's function, such as `global::extern-*`, is in each
                # program's dump. It is one function if the dumps say the same of it.
                first = functions[function["id"]][1]
                if first["mir_hash"] != function["mir_hash"]:
                    differs(f"{path}: {function['name']} has another `mir_hash` than in another dump")
                elif without_places(first) != without_places(function):
                    warn(f"{function['name']}: two dumps have it, and they differ")
                continue
            functions[function["id"]] = (dump["crate"], function)
            order.append(function["id"])

    proofs, refused = [], []
    for path in options.proof:
        try:
            proofs.append(read_proof(path, dumped, disputed, members))
        except Refused as error:
            refused.append(f"{path}: {error}")

    for path in options.instrumented:
        with open(path) as file:
            listed = json.load(file)
        check_schema(path, listed, INSTRUMENTED)
        if listed.get("version") != 1:
            raise Drift(f"{path} has version {listed.get('version')}, and this reads 1")
        check_functions(path, listed["functions"])
        for function in listed["functions"]:
            _, dumped_as = functions.get(function["id"], (None, None))
            if dumped_as is None:
                continue
            if function["mir_hash"] != dumped_as["mir_hash"]:
                differs(f"{path}: {function['name']} has another `mir_hash` than in the dump")
            # A program's allocator never records, since the recorder allocates too.
            elif not function["is_instrumented"] and not function["name"].startswith("global::"):
                warn(f"{path}: {function['name']} doesn't record its paths")

    taken = {}
    # The functions of the records that are in no dump, each once however many records have it.
    outside = set()
    for path in options.record:
        record = read(path, RECORD, (1, 2), {"mir_hash": (str, type(None))})
        lacks = record.get("incomplete")
        if record["mir_hash"] is None or isinstance(lacks, dict) and lacks.get("missing_mir_hash"):
            incomplete.append(("missing_mir_hash", f"{path}: it doesn't say which crate's MIR it is of"))
        elif "crate" not in record:
            if record["mir_hash"] not in dumped.values() and not options.root_not_dumped:
                differs(f"{path}: its `mir_hash` is that of none of the dumps")
        elif dumped.get(record["crate"], record["mir_hash"]) != record["mir_hash"]:
            differs(f"{path}: the `mir_hash` of {record['crate']} is another than in its dump")
        for loss in losses(record, options.instrumented):
            warn(f"{path}: {loss}")
        if record["version"] == 2:
            shapes = {id: (function["name"], [decision["arms"] for decision in function["decisions"]])
                      for id, (_, function) in functions.items()}
            record["functions"] = merged(record, shapes, path, differs)
        inside = 0
        for function in record["functions"]:
            if function["id"] not in functions:
                outside.add(function["id"])
                continue
            inside += 1
            if function["mir_hash"] != functions[function["id"]][1]["mir_hash"]:
                differs(f"{path}: {function['name']} has another `mir_hash` than in the dump, so it is left out")
                continue
            taken.setdefault(function["id"], Taken(function["name"])).add(function, warn)
        if record["functions"] and inside == 0 and not options.only:
            warn(f"{path}: none of its functions are in the dumps; is it a record of the programs that they are of?")
        # A dump has every function of its crate, so one that ran and isn't there is of other code. But a program's own
        # copy of a function of `global` is only in the program's dump. A compiled program's record has no names.
        missing = {}
        for function in record["functions"]:
            krate = function["name"].split("::")[0]
            if function["id"] not in everywhere and krate in dumped and krate != "global":
                missing.setdefault(krate, []).append(function["name"])
        for krate, names in missing.items():
            differs(f"{path}: {len(names)} functions of {krate}, such as {names[0]}, are in none of the dumps; is the "
                    f"dump of {krate} of the code that ran?")
        # A compiled program's record doesn't name the crate whose `main` ran either.
        if "crate" in record and not options.only and not options.root_not_dumped and record["crate"] not in dumped:
            warn(f"{path}: it is a record of a run of {record['crate']}, and no dump is of {record['crate']}")

    # Before the numbers, since nobody may read those without it.
    for reason, text in incomplete:
        print(f"incomplete: {reason}: {text}")
    for proof in proofs:
        print(f"proved: {proof['crate']}: {proof['judged_count']} functions, in the MIR that the dump is of")
    for text in refused:
        print(f"not proved: {text}")
    accounts = account(functions, taken, proofs) if options.proof else None
    if accounts:
        print("accounts: " + ", ".join(f"{key} {count}" for key, count in accounts.items()))
        for key in ("contradicted", "lost", "promoted_from_excluded"):
            if accounts[key]:
                differs(f"the paths' accounts have {accounts[key]} {key}")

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
        print(f"  functions {total['called']:>7} / {total['functions']:<7} "
              f"{percent(total['called'], total['functions'])}")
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
        write_report(options.json, {
            "status": "not closed" if unclosed else "warnings" if warnings and options.strict else
                      "proof refused" if refused else "incomplete" if incomplete else "ok",
            "unclosed": unclosed,
            "incomplete": [{"reason": reason, "text": text} for reason, text in incomplete],
            "accounts": accounts, "proofs": proofs, "refused_proofs": refused,
            "crates": crates, "functions": results, "warnings": warnings})
    if warnings:
        print(f"{len(warnings)} warnings", file=sys.stderr)
    if unclosed:
        print(f"error: the accounts don't close: {len(unclosed)} times a dump and a record, or two dumps, are of "
              f"different code, or a path is where none may be", file=sys.stderr)
        return FAILED
    if warnings and options.strict:
        return FAILED
    if refused:
        print(f"error: {len(refused)} files don't show that the MIR of a dump is proved", file=sys.stderr)
        return UNPROVED
    if incomplete:
        reasons = ", ".join(sorted({reason for reason, _ in incomplete}))
        print(f"error: the numbers are incomplete: {reasons}", file=sys.stderr)
        return INCOMPLETE
    return 0


if __name__ == "__main__":
    sys.exit(main())
