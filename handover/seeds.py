#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""同じプログラムを seed を変えて走らせた記録から、アームごとに、それを通った seed の数を出す。

    python3 handover/seeds.py --dump APP.json [LIB.json ...] --record R0.taken.json R1.taken.json ... [--seeds S0 S1 ...]
        [--only PREFIX]

インタプリタの seed は、スレッドの順番や、アトミックな読み出しがどの書き込みを見るかを決める。順番しだいで通る
アーム（取り合いに負けた側、compare_exchange のやり直し、待たされた側など）は、seed によって通ったり通らなかったり
する。ここでは --dump に挙げたダンプの、通れるアーム（coverage.py の branches と同じ数え方）を

  every   どの seed でも通った
  some    一部の seed でだけ通った（その seed の数と、通った最初の seed を並べる）
  none    どの seed でも通らなかった

に分け、seed を 1 つずつ足していったときに通ったアームの数がどう増えるかも出す。--seeds は記録ごとの seed の番号で、
無ければ 0、1、2… とする（seeds.sh は、数に入れた seed の番号を渡す）。
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
# Importing coverage.py would otherwise leave handover/__pycache__ in the source tree.
sys.dont_write_bytecode = True
from coverage import place_of, takeable  # noqa: E402


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dump", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--record", nargs="+", required=True, metavar="FILE")
    parser.add_argument("--seeds", nargs="+", metavar="SEED", help="the seed of each record, in the same order")
    parser.add_argument("--only", action="append", default=[], metavar="PREFIX",
                        help="only functions whose names start with this (more than one may be given)")
    options = parser.parse_args()
    labels = options.seeds or [str(n) for n in range(len(options.record))]
    if len(labels) != len(options.record):
        parser.error(f"{len(options.record)} records and {len(labels)} seeds")

    functions = {}
    for path in options.dump:
        for function in json.load(open(path))["functions"]:
            if not options.only or function["name"].startswith(tuple(options.only)):
                functions[function["name"]] = function
    records = []
    for path in options.record:
        taken = {}
        for function in json.load(open(path))["functions"]:
            taken[function["name"]] = function["arms"]
        records.append(taken)

    every, some, none = [], [], []
    growth = [0] * len(records)
    for name, function in sorted(functions.items()):
        for index, decision in enumerate(function["decisions"]):
            for arm in takeable(decision):
                seeds = [seed for seed, taken in enumerate(records)
                         if name in taken and index < len(taken[name]) and taken[name][index][arm] > 0]
                line = f"{name}{place_of(decision)} decision {index} arm {arm}"
                if len(seeds) == len(records):
                    every.append(line)
                elif seeds:
                    some.append(f"{line}: {len(seeds)} of {len(records)} seeds, first {labels[seeds[0]]}")
                else:
                    none.append(line)
                if seeds:
                    for seed in range(seeds[0], len(records)):
                        growth[seed] += 1

    total = len(every) + len(some) + len(none)
    print(f"arms that a path can take: {total}; seeds: {len(records)}")
    print(f"  taken in every seed  {len(every)}")
    print(f"  taken in some seeds  {len(some)}")
    print(f"  taken in no seed     {len(none)}")
    print("arms taken by the seeds up to each together: " + ", ".join(
        f"{labels[n]}: {count}" for n, count in enumerate(growth)))
    if some:
        print("\nTaken in some seeds only:")
        for line in some:
            print("  " + line)
    if none:
        print("\nTaken in no seed:")
        for line in none:
            print("  " + line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
