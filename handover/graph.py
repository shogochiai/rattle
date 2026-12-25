#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Checks the graphs and hashes of `rattle mir --dump-paths`, and records against them.

    graph.py DUMP.json... [--records RECORD.json...]

Of each function: the paths of its graph are the listed ones in their order, or as many as `paths` says; its starts are
those of `starts`, if the dump has them; it has as many paths to each end as `ends` says; and an arm is null just if no path takes it. Of each
dump: `mir_hash` is the SHA-256 of its functions' hashes. Of each record: a function whose id a dump has has a dump's hash
for it, and every path that it took is one of the graph's.
The entries of the allocator have the same id in
every program, and each program's own hash.
"""
import argparse, collections, hashlib, json, sys

FULL = 2**64 - 1


def ways(graph):
    """How many paths there are to each kind of end, counted without a limit."""
    counts = [None] * len(graph["next"])

    def of(to):
        return collections.Counter([to[0]]) if isinstance(to, list) else counts[to]

    for at in reversed(range(len(counts))):
        counts[at] = sum((of(to) for to in graph["next"][at] if to is not None), collections.Counter())
    return sum((of(to) for _, to in graph["starts"]), collections.Counter())


def paths(graph):
    """Every path, by its start and then by its arms, as a dump lists them."""
    for start, first in graph["starts"]:
        stack = [(first, [])]
        while stack:
            to, choices = stack.pop()
            if isinstance(to, list):
                yield dict(start=start, choices=choices, end=to)
                continue
            for arm, after in reversed(list(enumerate(graph["next"][to]))):
                if after is not None:
                    stack.append((after, choices + [[to, arm]]))


def has(graph, path):
    to = next((to for start, to in graph["starts"] if start == path["start"]), None)
    for at, arm in path["choices"]:
        if isinstance(to, list) or to != at or not 0 <= arm < len(graph["next"][at]):
            return False
        to = graph["next"][at][arm]
    return isinstance(to, list) and to == path["end"]


def taken_arms(graph):
    seen, todo = set(), [to for _, to in graph["starts"]]
    while todo:
        to = todo.pop()
        if isinstance(to, int) and to not in seen:
            seen.add(to)
            todo.extend(it for it in graph["next"][to] if it is not None)
    return {(at, arm) for at in seen for arm, it in enumerate(graph["next"][at]) if it is not None}


def check(function):
    graph = function["graph"]
    rows = graph["next"]
    if [len(it) for it in rows] != [it["arms"] for it in function["decisions"]]:
        return "the arms aren't the decisions'"
    if any(isinstance(to, int) and not at < to < len(rows) for at, row in enumerate(rows) for to in row):
        return "an arm goes back"
    if function["starts"] is not None and [it[0] for it in graph["starts"]] != [it[0] for it in function["starts"]]:
        return "other starts"
    each = ways(graph)
    if min(sum(each.values()), FULL) != function["paths"]:
        return f"{sum(each.values())} paths, and not {function['paths']}"
    if any(min(each[end], FULL) != count for end, count in function["ends"].items()):
        return "other ends"
    if taken_arms(graph) != {(at, arm) for at, row in enumerate(rows) for arm, to in enumerate(row) if to is not None}:
        return "an arm that no path takes isn't null"
    if function["listed"] is not None and list(paths(graph)) != function["listed"]:
        return "the graph's paths aren't the listed ones"
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("dumps", nargs="+")
    parser.add_argument("--records", nargs="*", default=[])
    options = parser.parse_args()
    known, bad, listed, counted, full = {}, [], 0, 0, 0
    for name in options.dumps:
        with open(name) as file:
            dump = json.load(file)
        whole = hashlib.sha256(b"".join(bytes.fromhex(it["mir_hash"]) for it in dump["functions"])).hexdigest()
        if whole != dump["mir_hash"]:
            bad.append(f"{name}: the crate's hash isn't that of its functions' hashes")
        for function in dump["functions"]:
            why = check(function)
            if why:
                bad.append(f"{name}: {function['name']}: {why}")
            listed += function["listed"] is not None
            counted += function["listed"] is None
            full += function["paths"] == FULL
            known.setdefault(function["id"], {})[function["mir_hash"]] = {key: function[key] for key in ("name", "graph")}
    print(f"{len(options.dumps)} dumps: {listed} functions listed, {counted} only counted, {full} of them at the limit of a count")
    took = strange = 0
    for name in options.records:
        with open(name) as file:
            record = json.load(file)
        for function in (it for root in record.get("roots", [record]) for it in root["functions"]):
            each = known.get(function["id"])
            if each is None:
                strange += 1
                continue
            dumped = each.get(function.get("mir_hash"))
            if dumped is None:
                bad.append(f"{name}: {next(iter(each.values()))['name']}: no dump has its hash")
                continue
            for path in function["taken"]:
                took += 1
                if not has(dumped["graph"], path):
                    bad.append(f"{name}: {dumped['name']} has no such path: {json.dumps(path)}")
    if options.records:
        print(f"{len(options.records)} records: {took} paths taken, {strange} functions that no dump has")
    print("\n".join(bad[:50]) if bad else "all as they should be")
    sys.exit(bool(bad))


main()
