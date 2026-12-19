#!/usr/bin/env python3
"""A model of rattle/compiler/mir/paths/src/run.rt, checked against a brute-force reference.

The engine below is a line-by-line port of run.rt (same state, same rules). The reference builds
explicit program points with continuations, like the MIR interpreter does, and enumerates paths by
plain search. Random structured bodies are run through both.
"""
import random
import sys

U64 = (1 << 64) - 1


def sat(a, b):
    return min(U64, a + b)


# ---- structured bodies -------------------------------------------------------------------------
# A statement is a tuple:
#   ("simple",)                     Assign and the like
#   ("call", never: bool)           a call, whose result may have the never type
#   ("storage", body)               WithStorage / WithWitness
#   ("cond", const, a, b)           const is None, True or False
#   ("switch", [body...], last)
#   ("block", body) ("loop", body) ("exit", depth) ("return",) ("label", k) ("abort",) ("unreachable",)


# ---- the engine: a port of run.rt -----------------------------------------------------------------
class Walk:
    def __init__(self, body):
        self.rest = list(body)
        self.open = []

    def next(self):
        if self.rest:
            return self.rest.pop(0)
        return None

    def enter(self, inner, frame):
        outer = self.rest
        self.rest = list(inner)
        self.open.append((frame, outer))

    def leave(self):
        if not self.open:
            return None
        frame, outer = self.open.pop()
        self.rest = outer
        return frame


class Run:
    def __init__(self):
        self.only = None
        self.has_started = False
        self.reaching = 0
        self.open = []
        self.label_count = 0
        self.decisions = 0
        self.loops = 0
        self.seeds = []
        self.seeded = 0
        self.found = None
        self.reset_found()
        self.choices = []
        self.used = 0
        self.end = None
        self.is_broken = False
        self.passes = 0

    def reset_found(self):
        self.found = {
            "decisions": [],
            "repeats": [],
            "repeating": 0,
            "labels": [],
            "ends": {},
        }

    def count(self, function):
        self.only = None
        self.end = None
        self.seeds = []
        self.seeded = 0
        while True:
            self.reset_found()
            self.pass_(function)
            self.passes += 1
            if self.found["repeating"] == self.seeded:
                return
            self.seeds = list(self.found["repeats"])
            self.seeded = self.found["repeating"]

    def follow(self, function, start):
        self.only = start
        self.has_started = False
        self.used = 0
        self.end = None
        self.pass_(function)
        return self.end

    def advance(self):
        while True:
            if not self.choices:
                return False
            choice = self.choices[-1]
            if choice[2] != 0:
                self.choices[-1] = (choice[0], choice[1] + 1, choice[2] - 1)
                return True
            self.choices.pop()

    def pass_(self, function):
        self.begin(function)
        walk = Walk(function["body"])
        while True:
            statement = walk.next()
            if statement is not None:
                self.statement(walk, statement)
            else:
                frame = walk.leave()
                if frame is not None:
                    self.leave(walk, frame)
                else:
                    paths = self.take()
                    self.finish(("fault",), paths)
                    return
            if self.end is not None:
                return

    def begin(self, function):
        self.open = []
        self.decisions = 0
        self.loops = 0
        is_coroutine = function["labels"] is not None
        self.label_count = function["labels"] or 0
        if self.only is not None:
            starts_here = self.only == ("entry",)
        else:
            starts_here = not is_coroutine
        self.has_started = starts_here
        self.reaching = 1 if starts_here else 0

    def statement(self, walk, statement):
        kind = statement[0]
        if kind == "simple":
            pass
        elif kind == "call":
            if statement[1]:
                self.end_here(("diverges",))
        elif kind == "storage":
            walk.enter(statement[1], ("storage",))
        elif kind == "cond":
            const = statement[1]
            always = None if const is None else (0 if const else 1)
            if self.only is None:
                self.note(False, 2, always)
            self.decide(walk, 2, always, statement[2], [], statement[3])
        elif kind == "switch":
            arms = list(statement[1])
            count = len(arms) + 1
            if self.only is None:
                self.note(True, count, None)
            if arms:
                first = arms.pop(0)
                self.decide(walk, count, None, first, arms, statement[2])
            else:
                self.decide(walk, count, None, statement[2], arms, None)
        elif kind == "block":
            self.open.append([None, 0])
            walk.enter(statement[1], ("block",))
        elif kind == "loop":
            index = self.loops
            self.loops += 1
            self.start_loop(index)
            self.open.append([index, 0])
            walk.enter(statement[1], ("loop", index))
        elif kind == "exit":
            self.exit(statement[1])
        elif kind == "return":
            self.end_here(("return",))
        elif kind == "label":
            self.start_label(statement[1])
        elif kind == "abort":
            self.end_here(("abort",))
        elif kind == "unreachable":
            self.end_here(("unreachable",))
        else:
            raise AssertionError(kind)

    def leave(self, walk, frame):
        kind = frame[0]
        if kind == "storage":
            pass
        elif kind == "block":
            block = self.open.pop()
            self.reaching = sat(self.reaching, block[1])
        elif kind == "loop":
            self.open.pop()
            self.end_here(("repeat", frame[1]))
        elif kind == "arm":
            self.next_arm(walk, frame[1])

    def note(self, is_switch, arms, always):
        self.found["decisions"].append(
            {"is_switch": is_switch, "arms": arms, "unreachable": [], "always": always, "is_dead": self.reaching == 0}
        )

    def decide(self, walk, count, always, first, arms, last):
        decision = self.decisions
        self.decisions += 1
        given = self.take()
        if self.only is not None and given != 0:
            only = self.choose(decision, count, always)
        else:
            only = always
        rest = {"decision": decision, "arm": 0, "only": only, "given": given, "fallen": 0, "arms": arms, "last": last}
        self.start_arm(rest, first)
        walk.enter(first, ("arm", rest))

    def choose(self, decision, count, always):
        if self.used < len(self.choices):
            choice = self.choices[self.used]
            if choice[0] != decision:
                self.is_broken = True
            arm = choice[1]
        else:
            if always is not None:
                arm, later = always, 0
            else:
                arm, later = 0, max(count - 1, 0)
            self.choices.append((decision, arm, later))
        self.used += 1
        return arm

    def start_arm(self, rest, body):
        is_taken = rest["only"] is None or rest["only"] == rest["arm"]
        self.reaching = rest["given"] if is_taken else 0
        if self.only is None and body and body[0][0] == "unreachable":
            self.found["decisions"][rest["decision"]]["unreachable"].append(rest["arm"])

    def next_arm(self, walk, rest):
        rest["fallen"] = sat(rest["fallen"], self.reaching)
        if rest["arms"]:
            body = rest["arms"].pop(0)
        elif rest["last"] is not None:
            body = rest["last"]
            rest["last"] = None
        else:
            body = None
        if body is not None:
            rest["arm"] += 1
            self.start_arm(rest, body)
            walk.enter(body, ("arm", rest))
        else:
            self.reaching = rest["fallen"]

    def start_loop(self, index):
        if self.only is None:
            self.found["repeats"].append(False)
            if index < len(self.seeds) and self.seeds[index]:
                self.reaching = sat(self.reaching, 1)
        else:
            if self.only == ("loop", index) and not self.has_started:
                self.has_started = True
                self.reaching = 1

    def start_label(self, label):
        if self.only is None:
            if label < self.label_count and label not in self.found["labels"]:
                self.found["labels"].append(label)
                self.reaching = sat(self.reaching, 1)
        else:
            if self.only == ("label", label) and not self.has_started:
                self.has_started = True
                self.reaching = 1

    def exit(self, depth):
        paths = self.take()
        target = len(self.open) - 1 - depth
        if len(self.open) == 0 or target < 0:
            self.finish(("fault",), paths)
            return
        loop_index = self.open[target][0]
        if loop_index is not None:
            self.finish(("repeat", loop_index), paths)
        else:
            self.open[target][1] = sat(self.open[target][1], paths)

    def end_here(self, end):
        paths = self.take()
        self.finish(end, paths)

    def finish(self, end, paths):
        if paths == 0:
            return
        if self.only is not None:
            self.end = end
            return
        ends = self.found["ends"]
        ends[end[0]] = sat(ends.get(end[0], 0), paths)
        if end[0] == "repeat":
            index = end[1]
            if not self.found["repeats"][index]:
                self.found["repeats"][index] = True
                self.found["repeating"] += 1

    def take(self):
        paths = self.reaching
        self.reaching = 0
        return paths


def dump(function, limit):
    """What lib.rt does for one function: the count, and the list if it is short enough."""
    run = Run()
    run.count(function)
    found = run.found
    total = 0
    for value in found["ends"].values():
        total = sat(total, value)
    listed = None
    if total <= limit:
        starts = []
        if function["labels"] is not None:
            starts += [("label", k) for k in found["labels"]]
        else:
            starts.append(("entry",))
        starts += [("loop", i) for i, r in enumerate(found["repeats"]) if r]
        listed = []
        for start in starts:
            run.choices = []
            while True:
                end = run.follow(function, start)
                assert end is not None, "a start led nowhere"
                assert not run.is_broken
                assert len(listed) < total, "listed more paths than counted"
                listed.append((start, tuple((d, a) for d, a, _ in run.choices), end))
                if not run.advance():
                    break
        assert len(listed) == total, ("listed", len(listed), "counted", total)
    return found, total, listed, run.passes


# ---- the reference -----------------------------------------------------------------------------
class Numbering:
    """Numbers decisions and loops in written order, by plain recursion."""

    def __init__(self, body):
        self.decision = {}
        self.loop = {}
        self.label_at = {}
        self.visit(body)

    def visit(self, body):
        for statement in body:
            kind = statement[0]
            if kind == "cond":
                self.decision[id(statement)] = len(self.decision)
                self.visit(statement[2])
                self.visit(statement[3])
            elif kind == "switch":
                self.decision[id(statement)] = len(self.decision)
                for arm in statement[1]:
                    self.visit(arm)
                self.visit(statement[2])
            elif kind == "loop":
                self.loop[id(statement)] = len(self.loop)
                self.visit(statement[1])
            elif kind in ("block", "storage"):
                self.visit(statement[1])


# A program point is (body, index, kont). kont is a linked list of frames:
#   (kind, body, index_after, statement, outer_kont), kind in block/loop/plain
def reference(function):
    body = function["body"]
    numbering = Numbering(body)

    def frames(kont):
        while kont is not None:
            yield kont
            kont = kont[4]

    def key(point):
        b, i, kont = point
        return (id(b), i, tuple((id(f[1]), f[2], f[0], id(f[3])) for f in frames(kont)))

    def step(point):
        """What follows a point: ("end", end) or a list of (choice, point), where choice is None
        or (decision, arm); or ("back", loop index, point at the loop's top)."""
        b, i, kont = point
        if i == len(b):
            if kont is None:
                return ("end", ("fault",))
            kind, outer, after, statement, outer_kont = kont
            if kind == "loop":
                return ("back", numbering.loop[id(statement)], (statement[1], 0, kont))
            return ("go", [(None, (outer, after, outer_kont))])
        statement = b[i]
        kind = statement[0]
        after = (b, i + 1, kont)
        if kind in ("simple", "label"):
            return ("go", [(None, after)])
        if kind == "call":
            if statement[1]:
                return ("end", ("diverges",))
            return ("go", [(None, after)])
        if kind == "storage":
            return ("go", [(None, (statement[1], 0, ("plain", b, i + 1, statement, kont)))])
        if kind == "block":
            return ("go", [(None, (statement[1], 0, ("block", b, i + 1, statement, kont)))])
        if kind == "loop":
            return ("go", [(None, (statement[1], 0, ("loop", b, i + 1, statement, kont)))])
        if kind == "cond":
            d = numbering.decision[id(statement)]
            inner = ("plain", b, i + 1, statement, kont)
            arms = [statement[2], statement[3]]
            if statement[1] is None:
                taken = [0, 1]
            else:
                taken = [0 if statement[1] else 1]
            return ("go", [((d, a), (arms[a], 0, inner)) for a in taken])
        if kind == "switch":
            d = numbering.decision[id(statement)]
            inner = ("plain", b, i + 1, statement, kont)
            arms = list(statement[1]) + [statement[2]]
            return ("go", [((d, a), (arm, 0, inner)) for a, arm in enumerate(arms)])
        if kind == "exit":
            remaining = statement[1]
            k = kont
            while k is not None:
                if k[0] in ("block", "loop"):
                    if remaining == 0:
                        if k[0] == "block":
                            return ("go", [(None, (k[1], k[2], k[4]))])
                        return ("back", numbering.loop[id(k[3])], (k[3][1], 0, k))
                    remaining -= 1
                k = k[4]
            return ("end", ("fault",))
        if kind == "return":
            return ("end", ("return",))
        if kind == "abort":
            return ("end", ("abort",))
        if kind == "unreachable":
            return ("end", ("unreachable",))
        raise AssertionError(kind)

    # Every point, by walking the tree: where each label and each loop's top is.
    label_points = {}
    loop_tops = {}

    def collect(b, kont):
        for i, statement in enumerate(b):
            kind = statement[0]
            if kind == "label":
                if statement[1] not in label_points:
                    label_points[statement[1]] = (b, i, kont)
            elif kind == "storage":
                collect(statement[1], ("plain", b, i + 1, statement, kont))
            elif kind == "block":
                collect(statement[1], ("block", b, i + 1, statement, kont))
            elif kind == "loop":
                inner = ("loop", b, i + 1, statement, kont)
                loop_tops[numbering.loop[id(statement)]] = (statement[1], 0, inner)
                collect(statement[1], inner)
            elif kind == "cond":
                inner = ("plain", b, i + 1, statement, kont)
                collect(statement[2], inner)
                collect(statement[3], inner)
            elif kind == "switch":
                inner = ("plain", b, i + 1, statement, kont)
                for arm in statement[1]:
                    collect(arm, inner)
                collect(statement[2], inner)

    collect(body, None)

    if function["labels"] is not None:
        real = [(("label", k), p) for k, p in sorted(label_points.items()) if k < function["labels"]]
        # The engine lists labels in written order.
        order = []

        def written(b):
            for statement in b:
                kind = statement[0]
                if kind == "label" and statement[1] not in order:
                    order.append(statement[1])
                elif kind in ("storage", "block", "loop"):
                    written(statement[1])
                elif kind == "cond":
                    written(statement[2])
                    written(statement[3])
                elif kind == "switch":
                    for arm in statement[1]:
                        written(arm)
                    written(statement[2])

        written(body)
        real.sort(key=lambda it: order.index(it[0][1]))
    else:
        real = [(("entry",), (body, 0, None))]

    # Which loops have a later round: plain reachability with the back edges followed.
    seen = set()
    repeating = set()
    todo = [p for _, p in real]
    while todo:
        point = todo.pop()
        k = key(point)
        if k in seen:
            continue
        seen.add(k)
        result = step(point)
        if result[0] == "go":
            todo.extend(p for _, p in result[1])
        elif result[0] == "back":
            repeating.add(result[1])
            todo.append(result[2])

    starts = real + [(("loop", i), loop_tops[i]) for i in sorted(repeating)]

    paths = []
    for start, point in starts:
        stack = [(point, ())]
        found = []
        while stack:
            point, choices = stack.pop()
            result = step(point)
            if result[0] == "end":
                found.append((start, choices, result[1]))
            elif result[0] == "back":
                found.append((start, choices, ("repeat", result[1])))
            else:
                for choice, after in reversed(result[1]):
                    stack.append((after, choices if choice is None else choices + (choice,)))
        paths.extend(found)

    # Which decisions a path can reach at all.
    live_decisions = set()
    for k_ in seen:
        pass
    reached = set()
    todo = [p for _, p in starts]
    seen2 = set()
    while todo:
        point = todo.pop()
        k = key(point)
        if k in seen2:
            continue
        seen2.add(k)
        b, i, kont = point
        if i < len(b) and b[i][0] in ("cond", "switch"):
            reached.add(numbering.decision[id(b[i])])
        result = step(point)
        if result[0] == "go":
            todo.extend(p for _, p in result[1])
    return paths, sorted(repeating), reached, len(numbering.decision), len(numbering.loop)


# ---- random bodies -----------------------------------------------------------------------------
def random_body(rng, depth, scopes, labels, budget):
    """scopes: how many blocks and loops are open."""
    body = []
    for _ in range(rng.randint(0, 6)):
        if budget[0] <= 0:
            break
        budget[0] -= 1
        roll = rng.random()
        if roll < 0.18 or depth > 5:
            body.append(("simple",))
        elif roll < 0.24:
            body.append(("call", rng.random() < 0.4))
        elif roll < 0.30:
            body.append(("storage", random_body(rng, depth + 1, scopes, labels, budget)))
        elif roll < 0.48:
            const = rng.choice([None, None, None, None, True, False])
            body.append(("cond", const, random_body(rng, depth + 1, scopes, labels, budget), random_body(rng, depth + 1, scopes, labels, budget)))
        elif roll < 0.56:
            arms = [random_body(rng, depth + 1, scopes, labels, budget) for _ in range(rng.randint(0, 3))]
            body.append(("switch", arms, random_body(rng, depth + 1, scopes, labels, budget)))
        elif roll < 0.66:
            body.append(("block", random_body(rng, depth + 1, scopes + 1, labels, budget)))
        elif roll < 0.76:
            body.append(("loop", random_body(rng, depth + 1, scopes + 1, labels, budget)))
        elif roll < 0.86:
            # Mostly valid depths, sometimes one too deep.
            top = scopes if rng.random() < 0.95 else scopes + 1
            if top > 0:
                body.append(("exit", rng.randrange(top)))
            else:
                body.append(("simple",))
        elif roll < 0.91:
            body.append(("return",))
        elif roll < 0.94:
            body.append(("abort",))
        elif roll < 0.97:
            body.append(("unreachable",))
        else:
            if labels is not None:
                # Sometimes a repeat, or one past the count.
                body.append(("label", rng.randrange(labels + 1)))
            else:
                body.append(("simple",))
    return body


def check(function, limit=100000):
    found, total, listed, passes = dump(function, limit)
    ref_paths, ref_repeating, ref_reached, decision_count, loop_count = reference(function)
    assert len(found["decisions"]) == decision_count
    assert len(found["repeats"]) == loop_count
    assert [i for i, r in enumerate(found["repeats"]) if r] == ref_repeating, (found["repeats"], ref_repeating)
    assert total == len(ref_paths), (total, len(ref_paths))
    kinds = {}
    for _, _, end in ref_paths:
        kinds[end[0]] = kinds.get(end[0], 0) + 1
    assert kinds == found["ends"], (kinds, found["ends"])
    dead = {i for i, d in enumerate(found["decisions"]) if d["is_dead"]}
    assert dead == set(range(decision_count)) - ref_reached, (dead, ref_reached)
    if listed is not None:
        assert listed == ref_paths, "the lists differ"
        assert len(set(listed)) == len(listed), "a path is listed twice"
    return total, passes


def main():
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 20000
    rng = random.Random(seed)
    most, most_passes, coroutines, big = 0, 0, 0, 0
    for round_ in range(rounds):
        labels = rng.choice([None, None, None, 1, 2, 3])
        budget = [rng.randint(1, 150)]
        body = random_body(rng, 0, 0, labels, budget)
        if labels is not None:
            body.insert(0, ("label", 0))
            coroutines += 1
        function = {"body": body, "labels": labels}
        try:
            total, passes = check(function)
        except AssertionError:
            print("FAILED at round", round_, "seed", seed)
            print(function)
            raise
        most = max(most, total)
        most_passes = max(most_passes, passes)
        big += total > 50
    print(f"ok: {rounds} bodies, {coroutines} coroutines, most paths {most}, {big} with over 50, most passes {most_passes}")


if __name__ == "__main__":
    main()
