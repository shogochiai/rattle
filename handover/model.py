#!/usr/bin/env python3
"""A model of rattle/compiler/mir/paths/src/run.rt and plan.rt, checked against a brute-force reference.

The engine below is a line-by-line port of run.rt (same state, same rules), and `Plan` one of plan.rt. The reference builds
explicit program points with continuations, like the MIR interpreter does, and enumerates paths by
plain search. Random structured bodies are run through both.
"""
import random
import sys

U64 = (1 << 64) - 1


def sat(a, b):
    return min(U64, a + b)


def starts_unreachable(body):
    return bool(body) and body[0][0] == "unreachable"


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
        self.reaching = 0
        self.open = []
        self.reached = []
        self.storages = 0
        self.label_count = 0
        self.met = []
        self.loops = 0
        self.seeds = []
        self.seeded = 0
        self.found = None
        self.reset_found()
        self.passes = 0

    def reset_found(self):
        self.found = {
            "decisions": [],
            "repeats": [],
            "repeating": 0,
            "labels": [],
            "ends": {},
            "steps": [],
        }

    def count(self, function):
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

    def begin(self, function):
        self.open = []
        self.reached = []
        self.storages = 0
        self.met = []
        self.loops = 0
        is_coroutine = function["labels"] is not None
        self.label_count = function["labels"] or 0
        self.reaching = 0 if is_coroutine else 1

    def statement(self, walk, statement):
        kind = statement[0]
        if kind == "simple":
            pass
        elif kind == "call":
            if statement[1]:
                self.end_here(("diverges",))
        elif kind == "storage":
            self.storages += 1
            walk.enter(statement[1], ("storage",))
        elif kind == "cond":
            const = statement[1]
            always = None if const is None else (0 if const else 1)
            decision = self.new_decision(False, 2, always)
            self.decide(walk, decision, statement[2], [], statement[3])
        elif kind == "switch":
            arms = list(statement[1])
            count = len(arms) + 1
            decision = self.new_decision(True, count, None)
            if arms:
                first = arms.pop(0)
                self.decide(walk, decision, first, arms, statement[2])
            else:
                self.decide(walk, decision, statement[2], arms, None)
        elif kind == "block":
            self.found["steps"].append(("open",))
            self.open.append([None, 0])
            walk.enter(statement[1], ("block",))
        elif kind == "loop":
            index = self.loops
            self.loops += 1
            self.found["steps"].append(("open",))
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
            self.storages = max(self.storages - 1, 0)
        elif kind == "block":
            self.found["steps"].append(("close",))
            block = self.open.pop()
            self.reaching = sat(self.reaching, block[1])
        elif kind == "loop":
            self.open.pop()
            self.end_here(("repeat", frame[1]))
            self.found["steps"].append(("close",))
        elif kind == "arm":
            self.next_arm(walk, frame[1])

    @staticmethod
    def new_decision(is_switch, arms, always):
        return {"is_switch": is_switch, "arms": arms, "unreachable": [], "always": always, "is_dead": False}

    def decide(self, walk, decision, first, arms, last):
        self.found["steps"].append(("decide",))
        given = self.take()

        arm = 0
        if starts_unreachable(first):
            decision["unreachable"].append(arm)
        for later in arms:
            arm += 1
            if starts_unreachable(later):
                decision["unreachable"].append(arm)
        if last is not None:
            arm += 1
            if starts_unreachable(last):
                decision["unreachable"].append(arm)
        if decision["always"] is not None:
            open_ = 0 if decision["always"] in decision["unreachable"] else 1
        else:
            open_ = max(decision["arms"] - len(decision["unreachable"]), 0)

        flow = given
        if open_ == 0:
            self.finish(("unreachable",), given)
            flow = 0
        decision["is_dead"] = given == 0
        self.found["decisions"].append(decision)
        self.reached.append(given)
        rest = {"arm": 0, "always": decision["always"], "given": flow, "fallen": 0, "arms": arms, "last": last}
        self.start_arm(rest, first)
        walk.enter(first, ("arm", rest))

    def start_arm(self, rest, body):
        is_chosen = rest["always"] is None or rest["always"] == rest["arm"]
        can_take = is_chosen and not starts_unreachable(body)
        self.found["steps"].append(("arm", can_take))
        self.reaching = rest["given"] if can_take else 0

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
            self.found["steps"].append(("join",))
            self.reaching = rest["fallen"]
            if self.reached:
                self.reached.pop()

    def start_loop(self, index):
        self.found["steps"].append(("top", index))
        self.found["repeats"].append(False)
        if index < len(self.seeds) and self.seeds[index]:
            self.reaching = sat(self.reaching, 1)

    def start_label(self, label):
        if self.storages != 0 or label >= self.label_count or label in self.met:
            return
        self.met.append(label)
        is_stored = self.reached[-1] != 0 if self.reached else True
        if is_stored:
            self.found["steps"].append(("label", label))
            self.found["labels"].append(label)
            self.reaching = sat(self.reaching, 1)

    def exit(self, depth):
        target = len(self.open) - 1 - depth
        if len(self.open) == 0 or target < 0:
            self.end_here(("fault",))
            return
        loop_index = self.open[target][0]
        if loop_index is not None:
            self.end_here(("repeat", loop_index))
        else:
            self.found["steps"].append(("exit", depth))
            self.open[target][1] = sat(self.open[target][1], self.take())

    def end_here(self, end):
        self.found["steps"].append(("end", end))
        paths = self.take()
        self.finish(end, paths)

    def finish(self, end, paths):
        if paths == 0:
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


class Plan:
    """A port of plan.rt. An onward is (ways, next), and an edge (weight, next), where next is ("decision", d)
    or ("end", end)."""

    def __init__(self, found, is_coroutine):
        onward = (1, ("end", ("fault",)))
        open_, readings, decisions, labels, loops = [], [], [], [], []
        for step in reversed(found["steps"]):
            kind = step[0]
            if kind == "open":
                open_.pop()
            elif kind == "top":
                if found["repeats"][step[1]]:
                    loops.append((("loop", step[1]), onward))
            elif kind == "close":
                open_.append(onward)
            elif kind == "exit":
                onward = open_[-1 - step[1]]
            elif kind == "end":
                onward = (1, ("end", step[1]))
            elif kind == "label":
                labels.append((("label", step[1]), onward))
            elif kind == "join":
                readings.append((onward, []))
            elif kind == "arm":
                after, arms = readings[-1]
                arms.append(onward if step[1] else (0, onward[1]))
                onward = after
            elif kind == "decide":
                _, backwards = readings.pop()
                index = len(found["decisions"]) - len(decisions) - 1
                arms, ways = [], 0
                for arm in reversed(backwards):
                    arms.append((ways, arm[1]))
                    ways = sat(ways, arm[0])
                decisions.append(arms)
                onward = (ways, ("decision", index)) if ways else (1, ("end", ("unreachable",)))
        assert not open_ and not readings
        self.decisions = decisions[::-1]
        points = ([] if is_coroutine else [(("entry",), onward)]) + labels[::-1] + loops[::-1]
        self.starts, self.paths = [], 0
        for start, (ways, next_) in points:
            self.starts.append((start, (self.paths, next_)))
            self.paths = sat(self.paths, ways)

    def route(self, number):
        assert 0 <= number < self.paths
        start, (weight, next_) = [it for it in self.starts if it[1][0] <= number][-1]
        left, choices = number - weight, []
        while next_[0] == "decision":
            arms = self.decisions[next_[1]]
            arm = [a for a, (weight, _) in enumerate(arms) if weight <= left][-1]
            choices.append((next_[1], arm))
            left -= arms[arm][0]
            next_ = arms[arm][1]
        assert left == 0, "a number names no path"
        return start, tuple(choices), next_[1]


def check_cuts(plan, listed):
    """The number so far and the last decision since the path's start name the choices so far."""
    starts = {start: weight for start, (weight, _) in plan.starts}
    for place, (start, choices, _) in enumerate(listed):
        number = starts[start]
        assert listed[number][0] == start
        for passed, (decision, arm) in enumerate(choices, 1):
            number += plan.decisions[decision][arm][0]
            assert listed[number][0] == start and listed[number][1][:passed] == choices[:passed]
        assert number == place, ("the path", place, "adds up to", number)


def dump(function, limit):
    """What lib.rt does for one function: the count, the plan, and the list if it is short enough."""
    run = Run()
    run.count(function)
    found = run.found
    total = 0
    for value in found["ends"].values():
        total = sat(total, value)
    plan = Plan(found, function["labels"] is not None)
    assert plan.paths == total, ("numbered", plan.paths, "counted", total)
    listed = None
    if total <= limit and total != U64:
        listed = [plan.route(number) for number in range(total)]
        check_cuts(plan, listed)
    return found, total, listed, run.passes


# ---- the reference -----------------------------------------------------------------------------
class Numbering:
    """Numbers decisions and loops in written order, by plain recursion."""

    def __init__(self, body):
        self.decision = {}
        self.loop = {}
        self.unreachable = []
        self.visit(body)

    def visit(self, body):
        for statement in body:
            kind = statement[0]
            if kind == "cond":
                self.decision[id(statement)] = len(self.decision)
                arms = [statement[2], statement[3]]
                self.unreachable.append([a for a, arm in enumerate(arms) if starts_unreachable(arm)])
                self.visit(statement[2])
                self.visit(statement[3])
            elif kind == "switch":
                self.decision[id(statement)] = len(self.decision)
                arms = list(statement[1]) + [statement[2]]
                self.unreachable.append([a for a, arm in enumerate(arms) if starts_unreachable(arm)])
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
        if kind in ("cond", "switch"):
            d = numbering.decision[id(statement)]
            inner = ("plain", b, i + 1, statement, kont)
            if kind == "cond":
                arms = [statement[2], statement[3]]
                taken = [0, 1] if statement[1] is None else [0 if statement[1] else 1]
            else:
                arms = list(statement[1]) + [statement[2]]
                taken = list(range(len(arms)))
            # A proved program takes no arm that starts with Unreachable.
            taken = [a for a in taken if not starts_unreachable(arms[a])]
            if not taken:
                return ("end", ("unreachable",))
            return ("go", [((d, a), (arms[a], 0, inner)) for a in taken])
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

    # Where each loop's top is, and where a coroutine can go on: at the first of each label that is in
    # no storage, as the interpreter finds it. With it, the decision whose arm the label is in.
    label_points = {}
    loop_tops = {}

    def collect(b, kont, in_storage, decision):
        for i, statement in enumerate(b):
            kind = statement[0]
            if kind == "label":
                if not in_storage and statement[1] not in label_points:
                    label_points[statement[1]] = ((b, i, kont), decision)
            elif kind == "storage":
                collect(statement[1], ("plain", b, i + 1, statement, kont), True, decision)
            elif kind == "block":
                collect(statement[1], ("block", b, i + 1, statement, kont), in_storage, decision)
            elif kind == "loop":
                inner = ("loop", b, i + 1, statement, kont)
                loop_tops[numbering.loop[id(statement)]] = (statement[1], 0, inner)
                collect(statement[1], inner, in_storage, decision)
            elif kind == "cond":
                inner = ("plain", b, i + 1, statement, kont)
                d = numbering.decision[id(statement)]
                collect(statement[2], inner, in_storage, d)
                collect(statement[3], inner, in_storage, d)
            elif kind == "switch":
                inner = ("plain", b, i + 1, statement, kont)
                d = numbering.decision[id(statement)]
                for arm in statement[1]:
                    collect(arm, inner, in_storage, d)
                collect(statement[2], inner, in_storage, d)

    collect(body, None, False, None)

    def explore(points):
        """Which loops come round and which decisions are reached, from these points on."""
        seen, repeating, reached = set(), set(), set()
        todo = list(points)
        while todo:
            point = todo.pop()
            k = key(point)
            if k in seen:
                continue
            seen.add(k)
            b, i, _ = point
            if i < len(b) and b[i][0] in ("cond", "switch"):
                reached.add(numbering.decision[id(b[i])])
            result = step(point)
            if result[0] == "go":
                todo.extend(p for _, p in result[1])
            elif result[0] == "back":
                repeating.add(result[1])
                todo.append(result[2])
        return repeating, reached

    if function["labels"] is not None:
        # In written order, which is the order the dict was filled in.
        candidates = [(k, point, d) for k, (point, d) in label_points.items() if k < function["labels"]]
        # A label is stored, to go on from, only where a run reaches the decision that it is in.
        live = [k for k, _, d in candidates if d is None]
        while True:
            repeating, reached = explore([point for k, point, _ in candidates if k in live])
            now = [k for k, _, d in candidates if d is None or d in reached]
            if now == live:
                break
            live = now
        real = [(("label", k), point) for k, point, _ in candidates if k in live]
    else:
        real = [(("entry",), (body, 0, None))]
        repeating, reached = explore([point for _, point in real])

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

    labels = [start[1] for start, _ in real if start[0] == "label"]
    return paths, sorted(repeating), reached, numbering, labels


# ---- random bodies -----------------------------------------------------------------------------
def random_body(rng, depth, scopes, labels, budget):
    """scopes: how many blocks and loops are open. budget: [statements left, whether jumps are rare]."""
    body = []
    for _ in range(rng.randint(0, 6)):
        if budget[0] <= 0:
            break
        budget[0] -= 1
        roll = rng.random()
        # With few jumps, more paths go on to the next decision, so there are many more of them.
        if budget[1] and roll >= 0.76 and rng.random() < 0.8:
            roll = rng.random() * 0.76
        if roll < 0.18 or depth > 5:
            body.append(("simple",))
        elif roll < 0.24:
            body.append(("call", rng.random() < 0.4))
        elif roll < 0.30:
            body.append(("storage", random_body(rng, depth + 1, scopes, labels, budget)))
        elif roll < 0.48:
            const = rng.choice([None, None, None, None, True, False])
            body.append(("cond", const, random_arm(rng, depth, scopes, labels, budget), random_arm(rng, depth, scopes, labels, budget)))
        elif roll < 0.56:
            arms = [random_arm(rng, depth, scopes, labels, budget) for _ in range(rng.randint(0, 4))]
            body.append(("switch", arms, random_arm(rng, depth, scopes, labels, budget)))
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


def random_arm(rng, depth, scopes, labels, budget):
    """An arm, which now and then starts with Unreachable, as a failed bounds check does."""
    body = random_body(rng, depth + 1, scopes, labels, budget)
    if rng.random() < 0.2:
        body.insert(0, ("unreachable",))
    return body


def random_chain(rng, scopes, labels):
    """One decision after another, so that the number of paths is the product of their arms."""
    body = []
    for _ in range(rng.randint(3, 11)):
        arms = []
        for _ in range(rng.choice([2, 2, 2, 3])):
            arm = random_body(rng, 4, scopes, labels, [rng.randint(0, 3), True])
            if rng.random() < 0.08:
                arm.insert(0, ("unreachable",))
            arms.append(arm)
        if len(arms) == 2:
            body.append(("cond", rng.choice([None] * 9 + [True, False]), arms[0], arms[1]))
        else:
            body.append(("switch", arms[:-1], arms[-1]))
        if rng.random() < 0.15:
            body.append(("simple",))
    if rng.random() < 0.3:
        body = [("loop", body)] if rng.random() < 0.5 else [("block", [("loop", body)])]
    return body


def check(function, limit=20000):
    found, total, listed, passes = dump(function, limit)
    if total > 3 * limit:
        # The reference finds the paths one at a time.
        return None, passes
    ref_paths, ref_repeating, ref_reached, numbering, ref_labels = reference(function)
    decision_count, loop_count = len(numbering.decision), len(numbering.loop)
    assert len(found["decisions"]) == decision_count
    assert len(found["repeats"]) == loop_count
    assert [d["unreachable"] for d in found["decisions"]] == numbering.unreachable
    assert found["labels"] == ref_labels, (found["labels"], ref_labels)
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
        # Each arm that a path can take is taken by one, and no other arm is.
        taken = {choice for _, choices, _ in listed for choice in choices}
        wanted = set()
        for index, d in enumerate(found["decisions"]):
            if not d["is_dead"]:
                arms = [d["always"]] if d["always"] is not None else range(d["arms"])
                wanted |= {(index, arm) for arm in arms if arm not in d["unreachable"]}
        assert taken == wanted, (taken ^ wanted)
    return total, passes


def main():
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 20000
    rng = random.Random(seed)
    most, most_passes, coroutines, big, skipped = 0, 0, 0, 0, 0
    for round_ in range(rounds):
        labels = rng.choice([None, None, None, 1, 2, 3])
        calm = rng.random() < 0.3
        budget = [rng.randint(1, 70 if calm else 150), calm]
        if rng.random() < 0.08:
            wrapped = rng.random() < 0.5
            body = random_chain(rng, 1 if wrapped else 0, labels)
            if wrapped:
                body = [("block", body)]
        else:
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
        most_passes = max(most_passes, passes)
        if total is None:
            skipped += 1
            continue
        most = max(most, total)
        big += total > 50
    print(f"ok: {rounds} bodies, {coroutines} coroutines, most paths {most}, {big} with over 50, "
          f"{skipped} too large for the reference, most passes {most_passes}")


if __name__ == "__main__":
    main()
