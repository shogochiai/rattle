#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Tests that coverage.py takes a record only with the dump of the code that ran.

    [RATTLE=...] python3 .github/test_coverage.py

With RATTLE, a compiler, it also makes the files of a small program, runs it, and tests with those. Without it, those
tests are skipped."""

import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.join(HERE, "../rattle/library/core/src/lib.rt")
RATTLE = os.environ.get("RATTLE") and os.path.abspath(os.environ["RATTLE"])

HASH, OTHER = "a" * 64, "b" * 64
START = {"start": ["entry"], "choices": [[0, 0]], "end": ["return"]}
OTHERWISE = {"start": ["entry"], "choices": [[0, 1]], "end": ["return"]}

DUMP = {
    "schema": "rattle-paths/dump", "version": 1, "schema_version": 1, "rattle_rev": "0123456789abcdef",
    "requested_target": "x86_64-linux",
    "effective_cfg": {"target_arch": "x86_64", "target_os": "linux"}, "mir_hash": HASH, "crate": "app",
    "proof": {"state": "not_judged", "judged_count": 0, "incomplete": True},
    "functions": [{
        "name": "app::main", "id": "1" * 16, "mir_hash": HASH, "entry": "start",
        "decisions": [{"kind": "cond", "arms": 2}], "branches": 2, "paths": 2, "ends": {"return": 2},
        "listed": [START, OTHERWISE]}]}
RECORD = {
    "schema": "rattle-paths/record", "version": 1, "schema_version": 1, "mir_hash": HASH, "crate": "app",
    "incomplete": {"capacity": 0, "uninstrumented": [], "threads": [], "forks": 0, "skipped": []},
    "functions": [{
        "name": "app::main", "id": "1" * 16, "mir_hash": HASH, "calls": 2, "arms": [[1, 1]],
        "taken": [dict(START, count=1), dict(OTHERWISE, count=1)], "cut": [], "unlisted": 0}]}
# What `library/record` writes for the same run.
NATIVE = {
    "schema": "rattle-paths/record", "version": 2, "schema_version": 1, "mir_hash": None,
    "incomplete": dict(RECORD["incomplete"], missing_mir_hash=True),
    "roots": [{"root": None, "functions": [{
        "id": "1" * 16, "mir_hash": HASH, "calls": 2, "taken": RECORD["functions"][0]["taken"]}]}]}
# What `rattle typing --proof-output` writes.
PROOF = {
    "schema": "rattle-paths/proof", "version": 2, "schema_version": 1, "mir_hash": HASH, "crate": "app",
    "proof": {"state": "proved", "judged_count": 1, "incomplete": False}, "proved_items": ["1" * 16],
    "excluded_unused_private_consts": {"count": 0, "items": []}}
# The same crate with a private constant that nothing uses. Both it and `main` have a path to an `Unreachable`.
NOWHERE = {"start": ["entry"], "choices": [[0, 1]], "end": ["unreachable"]}
UNUSED = "2" * 16
WITH_UNUSED = dict(DUMP, functions=[
    dict(DUMP["functions"][0], name=name, id=id, ends={"return": 1, "unreachable": 1}, listed=[START, NOWHERE])
    for name, id in (("app::main", "1" * 16), ("app::UNUSED", UNUSED))])
RUN_OF_START = dict(RECORD, functions=[
    dict(RECORD["functions"][0], calls=1, arms=[[1, 0]], taken=[dict(START, count=1)])])
WITHOUT_UNUSED = dict(PROOF, excluded_unused_private_consts={"count": 1, "items": [UNUSED]})


def without(value, key):
    """A copy that has the key nowhere, as a file of an older version."""
    if isinstance(value, dict):
        return {name: without(inner, key) for name, inner in value.items() if name != key}
    return [without(inner, key) for inner in value] if isinstance(value, list) else value


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name

    def path(self, name):
        return os.path.join(self.folder, name)

    def write(self, name, value):
        with open(self.path(name), "w") as file:
            json.dump(value, file)
        return self.path(name)

    def report(self, status, dump, record, *options):
        """What the script prints, and what it writes with --json, if it ends with this status."""
        written = self.path("report.json")
        dumps = dump if isinstance(dump, list) else [dump]
        done = subprocess.run(
            [sys.executable, os.path.join(HERE, "coverage.py"), "--json", written, *options, "--dump",
             *(self.write(f"dump{at}.json", each) for at, each in enumerate(dumps)),
             "--record", self.write("record.json", record)],
            capture_output=True, text=True)
        self.assertEqual(done.returncode, status, done.stdout + done.stderr)
        found = None
        if os.path.exists(written):
            with open(written) as file:
                found = json.load(file)
            os.remove(written)
        return done.stdout, done.stderr, found


class Made(Case):
    """With files that are written here."""

    def test_the_same_code_passes(self):
        out, err, found = self.report(0, DUMP, RECORD, "--strict")
        self.assertRegex(out, r"paths +2 / 2 +100\.0%")
        self.assertEqual((err, found["status"]), ("", "ok"))

    def test_another_hash_does_not_close(self):
        for change in ("crate", "function"):
            record = copy.deepcopy(RECORD)
            (record if change == "crate" else record["functions"][0])["mir_hash"] = OTHER
            _, err, found = self.report(1, DUMP, record)
            self.assertIn("the accounts don't close", err)
            self.assertEqual((found["status"], len(found["unclosed"])), ("not closed", 1))

    def test_two_dumps_of_one_crate_have_to_be_the_same(self):
        other = copy.deepcopy(DUMP)
        other["mir_hash"] = other["functions"][0]["mir_hash"] = OTHER
        for dumps in ([DUMP, other], [other, DUMP]):
            _, _, found = self.report(1, dumps, RECORD)
            self.assertEqual(found["status"], "not closed")
        self.report(0, [DUMP, DUMP], RECORD, "--strict")

    def test_a_function_that_the_dump_lacks_does_not_close(self):
        record = copy.deepcopy(RECORD)
        record["functions"].append(dict(record["functions"][0], name="app::more", id="2" * 16))
        # Nothing has the hash of the crate here, as the run began in another.
        for options in ([], ["--root-not-dumped"], ["--only", "app::main"]):
            _, err, _ = self.report(1, DUMP, dict(record, crate="harness"), *options)
            self.assertIn("such as app::more, are in none of the dumps", err)
        dump = copy.deepcopy(DUMP)
        dump["functions"].append(dict(dump["functions"][0], name="app::more", id="2" * 16))
        self.report(0, dump, record, "--only", "app::main", "--strict")

    def test_a_native_record_with_a_hash_is_compared(self):
        native = dict(NATIVE, mir_hash=HASH, incomplete=dict(NATIVE["incomplete"], missing_mir_hash=False))
        self.report(0, DUMP, native, "--strict")
        self.report(1, DUMP, dict(native, mir_hash=OTHER))
        self.report(4, DUMP, dict(native, incomplete=NATIVE["incomplete"]))

    def test_the_report_says_that_a_warning_fails(self):
        record = dict(RECORD, incomplete=dict(RECORD["incomplete"], forks=1))
        self.assertEqual(self.report(1, DUMP, record, "--strict")[2]["status"], "warnings")
        self.assertEqual(self.report(0, DUMP, record)[2]["status"], "ok")

    def test_other_versions_are_drift(self):
        dump_keys = ("schema", "proof", "schema_version", "mir_hash", "rattle_rev", "requested_target", "effective_cfg")
        cases = [(without(DUMP, key), RECORD) for key in dump_keys]
        cases += [(DUMP, without(RECORD, key)) for key in ("schema", "schema_version", "mir_hash")]
        # Another tool's files, or ours in each other's places.
        cases += [(dict(DUMP, schema="another-tool/1"), RECORD), (dict(DUMP, schema="rattle-paths/proof"), RECORD)]
        cases += [(DUMP, dict(RECORD, schema="rattle-paths/dump")), (PROOF, RECORD), (DUMP, [])]
        cases += [(dict(DUMP, schema_version=2), RECORD), (DUMP, dict(RECORD, schema_version=2))]
        cases += [(dict(DUMP, version=2), RECORD), (DUMP, dict(RECORD, version=3)), (dict(DUMP, mir_hash=None), RECORD)]
        # Only the functions lack it.
        cases += [(dict(without(DUMP, "mir_hash"), mir_hash=HASH), RECORD)]
        cases += [(DUMP, dict(without(RECORD, "mir_hash"), mir_hash=HASH))]
        # A value that no version writes.
        cases += [(dict(DUMP, requested_target=None), RECORD), (dict(DUMP, effective_cfg="x"), RECORD)]
        cases += [(dict(DUMP, mir_hash=[]), RECORD), (DUMP, dict(RECORD, mir_hash=[]))]
        cases += [(DUMP, dict(RECORD, functions=[dict(RECORD["functions"][0], mir_hash=None)]))]
        for dump, record in cases:
            out, err, found = self.report(3, dump, record)
            self.assertIn("error: tool version drift, so the pinned tools have to be updated", err)
            self.assertEqual((out, found["status"]), ("", "tool version drift"))

    def test_the_cfg_of_another_target_is_incomplete(self):
        def dump(target, arch, system):
            return dict(DUMP, requested_target=target, effective_cfg={"target_arch": arch, "target_os": system})

        for case in (("arm64-macos", "x86_64", "linux"), ("arm64-macos", "aarch64", "linux"),
                     ("arm64-macos", "x86_64", "macos"), ("x86_64-windows", "x86_64", "linux"),
                     ("x86_64-linux", None, None), ("unheard", "x86_64", "linux")):
            out, err, found = self.report(4, dump(*case), RECORD)
            self.assertTrue(out.startswith("incomplete: cfg_target_mismatch: "), out)
            self.assertIn("incomplete: cfg_target_mismatch", err)
            self.assertEqual(found["status"], "incomplete")
            self.assertEqual([each["reason"] for each in found["incomplete"]], ["cfg_target_mismatch"])
        for case in (("arm64-macos", "aarch64", "macos"), ("aarch64-apple-darwin", "aarch64", "macos"),
                     ("x86_64-windows", "x86_64", "windows"), ("wasm32-unknown-unknown", "wasm32", "unknown"),
                     ("x86_64-unknown-linux-musl", "x86_64", "linux"), ("x86_64-linux-gnu", "x86_64", "linux")):
            self.report(0, dump(*case), RECORD, "--strict")

    def test_a_record_that_does_not_know_its_hash_is_incomplete(self):
        out, _, found = self.report(4, DUMP, NATIVE)
        self.assertTrue(out.startswith("incomplete: missing_mir_hash: "), out)
        self.assertRegex(out, r"paths +2 / 2")
        self.assertEqual([each["reason"] for each in found["incomplete"]], ["missing_mir_hash"])

    def test_other_code_counts_before_what_is_incomplete(self):
        native = copy.deepcopy(NATIVE)
        native["roots"][0]["functions"][0]["mir_hash"] = OTHER
        _, _, found = self.report(1, DUMP, native)
        self.assertEqual((found["status"], len(found["incomplete"])), ("not closed", 1))

    def proof(self, status, proof, *options, dump=DUMP, record=RECORD):
        """The report with a file of proofs, which is given as a value or as its text."""
        path = self.path("proof.json")
        with open(path, "w") as file:
            file.write(proof if isinstance(proof, str) else json.dumps(proof))
        return self.report(status, dump, record, "--proof", path, *options)

    def refused(self, proof, why):
        out, err, found = self.proof(5, proof)
        self.assertRegex(out, "(?m)^not proved: .*" + why)
        self.assertNotRegex(out, "(?m)^proved: ")
        self.assertIn("error: 1 files don't show that the MIR of a dump is proved", err)
        self.assertEqual((found["status"], found["proofs"], len(found["refused_proofs"])), ("proof refused", [], 1))

    def test_a_proof_of_the_dumps_mir_is_taken(self):
        out, err, found = self.proof(0, PROOF, "--strict")
        self.assertRegex(out, "(?m)^proved: app: 1 functions")
        self.assertEqual((err, found["status"], found["refused_proofs"]), ("", "ok", []))
        self.assertEqual([(each["crate"], each["mir_hash"], each["judged_count"]) for each in found["proofs"]],
                         [("app", HASH, 1)])
        # It changes no number.
        self.assertEqual(found["crates"], self.report(0, DUMP, RECORD)[2]["crates"])

    def test_a_proof_of_other_mir_is_refused(self):
        for at in (0, 31, 63):
            stale = HASH[:at] + "b" + HASH[at + 1:]
            self.refused(dict(PROOF, mir_hash=stale), "of other code")

    def test_a_proof_of_nothing_is_refused(self):
        def proof(**changes):
            return dict(PROOF, proof=dict(PROOF["proof"], **changes))

        self.refused(proof(judged_count=0), "nothing is judged")
        self.refused(proof(state="nothing_to_judge"), "nothing_to_judge")
        self.refused(proof(state="nothing_to_judge", judged_count=0), "nothing_to_judge")
        for state in ("not_judged", "Proved", "ok", "", True, None):
            self.refused(proof(state=state), "its state is")
        for judged in (-1, True, 1.0, "1", None):
            self.refused(proof(judged_count=judged), "its judged_count is")

    def test_a_proof_that_lacks_something_is_refused(self):
        for lacks in (True, None, 0, "false", []):
            self.refused(dict(PROOF, proof=dict(PROOF["proof"], incomplete=lacks)), "its incomplete is")
        for key in PROOF:
            self.refused({name: value for name, value in PROOF.items() if name != key}, f"no {key}")
        for key in PROOF["proof"]:
            self.refused(dict(PROOF, proof=without(PROOF["proof"], key)), f"its proof has no {key}")
        for value in (None, [], "proved", True):
            self.refused(dict(PROOF, proof=value), "for its proof")

    def test_an_unused_constant_that_is_left_out_is_taken(self):
        out, _, found = self.proof(0, WITHOUT_UNUSED, "--strict", dump=WITH_UNUSED, record=RUN_OF_START)
        self.assertEqual(found["proofs"][0]["excluded_unused_private_consts"], [UNUSED])
        # The path of `main` to an `Unreachable` is proved to be one that no run takes. That of the constant isn't.
        self.assertEqual(found["accounts"], {
            "paths": 4, "covered": 1, "proved_unreachable": 1, "contradicted": 0, "unclassified": 2, "lost": 0,
            "promoted_from_excluded": 0, "unlisted_functions": 0})
        self.assertRegex(out, "(?m)^accounts: .*promoted_from_excluded 0")

    def test_a_path_is_promoted_only_by_a_proof_that_is_taken(self):
        for proof in (dict(WITHOUT_UNUSED, mir_hash=OTHER), dict(WITHOUT_UNUSED, proved_items=[])):
            found = self.proof(5, proof, dump=WITH_UNUSED, record=RUN_OF_START)[2]
            self.assertEqual((found["accounts"]["proved_unreachable"], found["accounts"]["unclassified"]), (0, 3))
        self.assertIsNone(self.report(0, WITH_UNUSED, RUN_OF_START)[2]["accounts"])
        # Nor is one that a run may have taken, since its record doesn't list all.
        more = dict(RUN_OF_START, functions=[dict(RUN_OF_START["functions"][0], unlisted=1)])
        found = self.proof(0, WITHOUT_UNUSED, dump=WITH_UNUSED, record=more)[2]
        self.assertEqual((found["accounts"]["proved_unreachable"], found["accounts"]["unclassified"]), (0, 3))

    def test_accounts_that_do_not_close_fail(self):
        both = [dict(START, count=1), dict(NOWHERE, count=1)]
        taken = dict(RECORD, functions=[dict(RECORD["functions"][0], taken=both)])
        _, err, found = self.proof(1, WITHOUT_UNUSED, dump=WITH_UNUSED, record=taken)
        self.assertEqual((found["accounts"]["contradicted"], found["accounts"]["proved_unreachable"]), (1, 0))
        self.assertIn("1 contradicted", err)
        # In a constant that wasn't judged, it contradicts nothing.
        taken["functions"][0].update(id=UNUSED, name="app::UNUSED")
        found = self.proof(0, WITHOUT_UNUSED, dump=WITH_UNUSED, record=taken)[2]
        self.assertEqual((found["accounts"]["contradicted"], found["accounts"]["covered"]), (0, 2))
        fewer = dict(DUMP, functions=[dict(DUMP["functions"][0], listed=[START])])
        self.assertIn("1 lost", self.proof(1, PROOF, dump=fewer, record=RUN_OF_START)[1])

        # One that lists too many doesn't make up for one that lists too few.
        two = dict(WITH_UNUSED, functions=[
            dict(WITH_UNUSED["functions"][0], listed=[START]), dict(WITH_UNUSED["functions"][1], paths=1)])
        self.assertIn("2 lost", self.proof(1, WITHOUT_UNUSED, dump=two, record=RUN_OF_START)[1])
        # A path that no dump lists contradicts a proof all the same.
        taken = dict(RECORD, functions=[dict(RECORD["functions"][0], taken=both)])
        beyond = dict(DUMP, functions=[dict(DUMP["functions"][0], listed=None)])
        found = self.proof(1, PROOF, dump=beyond, record=taken)[2]
        self.assertEqual((found["accounts"]["contradicted"], found["accounts"]["unlisted_functions"]), (1, 1))

    def test_a_shared_function_is_judged_by_any_proof_of_it(self):
        both = [dict(START, count=1), dict(NOWHERE, count=1)]
        taken = dict(RECORD, functions=[dict(RECORD["functions"][0], taken=both)])
        app = dict(DUMP, functions=WITH_UNUSED["functions"][:1])
        app, other = self.write("a.json", app), self.write("b.json", dict(app, crate="other", mir_hash=OTHER))
        record, proof = self.write("r.json", taken), self.write("p.json", PROOF)
        for dumps in ((app, other), (other, app)):
            done = subprocess.run(
                [sys.executable, os.path.join(HERE, "coverage.py"), "--dump", *dumps, "--record", record,
                 "--proof", proof],
                capture_output=True, text=True)
            self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
            self.assertIn("contradicted 1", done.stdout)

    def test_a_proof_whose_items_do_not_add_up_is_refused(self):
        def refused(why, dump=WITH_UNUSED, **changes):
            out = self.proof(5, dict(WITHOUT_UNUSED, **changes), dump=dump, record=RUN_OF_START)[0]
            self.assertRegex(out, "(?m)^not proved: .*" + why)

        def left_out(count, *items):
            return {"count": count, "items": list(items)}

        main = "1" * 16
        # An item in both.
        refused("is in both", excluded_unused_private_consts=left_out(2, UNUSED, main))
        refused("is in both", excluded_unused_private_consts=left_out(1, main))
        # Counts of others.
        refused("it counts 0", excluded_unused_private_consts=left_out(0, UNUSED))
        refused("it counts 2", excluded_unused_private_consts=left_out(2, UNUSED))
        refused("it counts true", excluded_unused_private_consts=left_out(True, UNUSED))
        refused("its judged_count is 1, and it has 0", proved_items=[])
        refused("its judged_count is 1, and it has 2", proved_items=[main, UNUSED])
        # An item twice, or one that is none.
        refused("twice", excluded_unused_private_consts=left_out(2, UNUSED, UNUSED))
        refused("twice", proved_items=[main, main])
        for items in (None, {}, main, [1], ["app::main"], [[main]]):
            refused("no list of ids", proved_items=items)
        for value in (None, [], [UNUSED], 1):
            refused("for its excluded_unused_private_consts", excluded_unused_private_consts=value)
        refused("has no count", excluded_unused_private_consts={"items": [UNUSED]})
        refused("has no items", excluded_unused_private_consts={"count": 1})
        # Items that aren't the dump's.
        refused("in only one", excluded_unused_private_consts=left_out(0))
        refused("in only one", dump=DUMP)
        refused("in only one", proved_items=["3" * 16])

    def test_only_unused_constants_are_no_proof(self):
        none = {"state": "nothing_to_judge", "judged_count": 0, "incomplete": False}
        self.refused(dict(WITHOUT_UNUSED, proof=none, proved_items=[]), "nothing_to_judge")
        self.refused(dict(WITHOUT_UNUSED, proof=dict(none, state="proved"), proved_items=[]), "nothing is judged")

    def test_a_proof_of_the_version_before_is_refused(self):
        old = dict(without(without(PROOF, "proved_items"), "excluded_unused_private_consts"), version=1)
        self.refused(old, "no proved_items")
        self.refused(dict(old, proved_items=PROOF["proved_items"]), "no excluded_unused_private_consts")

    def test_what_is_no_proof_of_ours_is_refused(self):
        self.refused(dict(PROOF, schema="another-tool/proof"), "another-tool")
        self.refused(dict(PROOF, schema="rattle-paths/dump"), "rattle-paths/dump")
        # A dump says itself that it proves nothing.
        self.refused(DUMP, "rattle-paths/dump")
        self.refused(dict(DUMP, schema="rattle-paths/proof"), "no proved_items")
        self.refused(dict(PROOF, proof=DUMP["proof"]), "not_judged")
        self.refused(dict(PROOF, version=1), "version 1")
        self.refused(dict(PROOF, version=3), "version 3")
        self.refused(dict(PROOF, version=True), "version true")
        self.refused(dict(PROOF, schema_version=2), "schema_version 2")
        self.refused(dict(PROOF, crate="other"), "no dump is")
        for hash in (None, [], HASH.upper(), HASH[:-1], HASH + "\n"):
            self.refused(dict(PROOF, mir_hash=hash), "for its mir_hash")
        for text in ("", "[]", "null", json.dumps(PROOF)[:-1], json.dumps(PROOF) * 2):
            self.refused(text, "read|schema")
        self.refused(json.dumps(PROOF)[:-1] + ', "mir_hash": "%s"}' % HASH, "a field twice")
        self.assertIn("can't be read", self.report(5, DUMP, RECORD, "--proof", self.path("none.json"))[0])

    def test_one_bad_proof_among_good_ones_is_refused(self):
        bad = self.write("bad.json", dict(PROOF, mir_hash=OTHER))
        _, _, found = self.proof(5, PROOF, bad)
        self.assertEqual((len(found["proofs"]), len(found["refused_proofs"])), (1, 1))

    def test_other_code_counts_before_a_refused_proof(self):
        self.proof(1, dict(PROOF, mir_hash=OTHER), record=dict(RECORD, mir_hash=OTHER))
        self.proof(5, dict(PROOF, mir_hash=OTHER), record=NATIVE)
        self.proof(4, PROOF, record=NATIVE)

    def test_a_proof_beside_dumps_that_differ_is_refused(self):
        other = dict(DUMP, mir_hash="9" * 64)
        for dumps in ([DUMP, other], [other, DUMP]):
            report = self.proof(1, PROOF, dump=dumps)[2]
            self.assertEqual(report["proofs"], [])
            self.assertIn("different hashes", report["refused_proofs"][0])

    def test_a_proof_that_is_nested_too_deep_is_refused(self):
        self.proof(5, "[" * 200000)

    def command(self, report):
        return [sys.executable, os.path.join(HERE, "coverage.py"), "--json", self.path(report),
                "--dump", self.write("dump.json", DUMP), "--record", self.write("record.json", RECORD)]

    def test_a_link_to_a_file_stays(self):
        # As /dev/stdout is, if the output goes to a file.
        os.symlink("/proc/self/fd/1", self.path("stdout"))
        with open(self.path("printed"), "w") as file:
            done = subprocess.run(self.command("stdout"), stdout=file, stderr=subprocess.PIPE, text=True)
        self.assertEqual(done.returncode, 2)
        self.assertIn("is a link to a file", done.stderr)
        self.assertTrue(os.path.islink(self.path("stdout")))
        # A pipe has nothing to write over.
        done = subprocess.run(self.command("stdout"), capture_output=True, text=True)
        self.assertEqual(done.returncode, 0)
        self.assertIn('"schema": "rattle-paths/report"', done.stdout)

    def test_only_a_part_of_a_report_is_removed(self):
        self.assertEqual(subprocess.run(self.command("report.json"), capture_output=True).returncode, 0)
        with open(self.path("report.json")) as file:
            whole = file.read()
        for part in ("", whole[:9], whole[:200]):
            with open(self.path("report.json.partial"), "w") as file:
                file.write(part)
            self.assertEqual(subprocess.run(self.command("report.json"), capture_output=True).returncode, 0)
            self.assertFalse(os.path.exists(self.path("report.json.partial")))
        with open(self.path("report.json.partial"), "w") as file:
            file.write("theirs")
        self.assertEqual(subprocess.run(self.command("report.json"), capture_output=True).returncode, 2)
        with open(self.path("report.json.partial")) as file:
            self.assertEqual(file.read(), "theirs")

    def test_the_report_writes_over_no_other_tools_file(self):
        written = self.path("report.json")
        for text in ('{"tool": "another"}\n', "[]", '{"schema": "rattle-paths/dump"}', "text", "{"):
            for dump in (DUMP, dict(DUMP, version=2)):
                with open(written, "w") as file:
                    file.write(text)
                before = os.stat(written)
                done = subprocess.run(
                    [sys.executable, os.path.join(HERE, "coverage.py"), "--json", written, "--dump",
                     self.write("dump.json", dump), "--record", self.write("record.json", RECORD)],
                    capture_output=True, text=True)
                self.assertEqual(done.returncode, 2, done.stderr)
                self.assertIn("would overwrite another tool's file", done.stderr)
                with open(written) as file:
                    self.assertEqual(file.read(), text)
                self.assertEqual((os.stat(written).st_ino, os.stat(written).st_mtime_ns),
                                 (before.st_ino, before.st_mtime_ns))
        os.remove(written)

    def test_a_report_replaces_an_older_one_whole(self):
        command = [sys.executable, os.path.join(HERE, "coverage.py"), "--json", self.path("report.json"),
                   "--dump", self.write("dump.json", DUMP), "--record", self.write("record.json", RECORD)]
        for _ in range(2):
            self.assertEqual(subprocess.run(command, capture_output=True).returncode, 0)
            self.assertEqual(sorted(os.listdir(self.folder)), ["dump.json", "record.json", "report.json"])
        # A run that fails leaves neither the old report nor a part of a new one.
        with open(self.path("record.json"), "w") as file:
            file.write("{")
        self.assertEqual(subprocess.run(command, capture_output=True).returncode, 1)
        self.assertEqual(sorted(os.listdir(self.folder)), ["dump.json", "record.json"])


SOURCE = """\
fn larger(a: u8, b: u8) -> u8 {
    if a < b { b } else { a }
}

fn main() -> u8 {
    larger(3, 5) ^ larger(5, 3)
}
"""
# A program with other code for each of these.
CONDITIONAL = """\
#![conditional]
#![dialect(Rust)]
#[cfg(target_os = "linux")]
fn chosen(n: u8) -> u8 { if n < 3 { 1 } else { 2 } }
#[cfg(target_os = "windows")]
fn chosen(n: u8) -> u8 { if n < 4 { 1 } else { 2 } }
#[cfg(target_os = "unknown")]
fn chosen(n: u8) -> u8 { if n < 5 { 1 } else { 2 } }
#[cfg(feature = "extra")]
fn more() -> u8 { 1 }
fn main() -> u8 { chosen(3) ^ chosen(2) }
"""


@unittest.skipUnless(RATTLE, "RATTLE names no compiler")
class Compiled(Case):
    """With the files that a compiler and a run of the program write."""

    def step(self, step, crate, *arguments):
        command = [RATTLE, step, "--crate-name", crate, "--library-crates", "core", "--output", f"{crate}.{step}"]
        subprocess.run([*command, *arguments], cwd=self.folder, check=True, stdout=subprocess.DEVNULL)

    def dumped(self, source, *options):
        """The dump of a program."""
        with open(self.path("app.rt"), "w") as file:
            file.write(source)
        self.step("mir", "app", "--interface", "core.interface", "--codegen-interface", "core.codegen-interface",
                  *options, "--dump-paths", "app.json", "app.rt")
        with open(self.path("app.json")) as file:
            return json.load(file)

    def setUp(self):
        super().setUp()
        for step in ("interface", "codegen-interface", "mir"):
            self.step(step, "core", CORE)
        self.dump = self.dumped(SOURCE)
        self.step("interpret", "app", "--record-paths", "app.taken.json", "core.mir", "app.mir")
        with open(self.path("app.taken.json")) as file:
            self.record = json.load(file)

    def test_the_gate(self):
        with self.subTest("a dump, a run and a report of one source"):
            self.assertEqual(self.dump["requested_target"], "x86_64-linux")
            self.assertEqual(self.dump["effective_cfg"], {"target_arch": "x86_64", "target_os": "linux"})
            self.assertEqual(self.dump["mir_hash"], self.record["mir_hash"])
            out, _, found = self.report(0, self.dump, self.record, "--strict")
            self.assertRegex(out, r"paths +3 / 3 +100\.0%")
            self.assertEqual(found["status"], "ok")
        with self.subTest("a branch that changed after the run"):
            changed = self.dumped(SOURCE.replace("a < b", "a <= b"))
            _, err, found = self.report(1, changed, self.record)
            self.assertIn("the accounts don't close", err)
            self.assertIn("the `mir_hash` of app is another than in its dump", err)
            self.assertIn("app::larger has another `mir_hash`", err)
        with self.subTest("files of the version before the hashes"):
            for dump, record in ((without(self.dump, "mir_hash"), self.record),
                                 (self.dump, without(self.record, "mir_hash"))):
                _, err, _ = self.report(3, dump, record)
                self.assertIn("tool version drift", err)
        with self.subTest("a cfg that isn't the target's"):
            out, _, _ = self.report(4, dict(self.dump, requested_target="arm64-macos"), self.record)
            self.assertIn("cfg_target_mismatch", out)
        with self.subTest("the compiler's other targets"):
            for target in ("x86_64-windows", "wasm32-unknown-unknown"):
                dump = self.dumped(SOURCE, "--target", target)
                self.assertEqual(dump["requested_target"], target)
                self.report(0, dump, self.record, "--strict")

    def test_a_dump_of_code_for_another_cfg_is_refused(self):
        """A record and a proof don't say which `cfg` they are of, but their hashes are of the functions that it left."""
        host = self.dumped(CONDITIONAL)
        self.step("interpret", "app", "--record-paths", "app.taken.json", "core.mir", "app.mir")
        with open(self.path("app.taken.json")) as file:
            record = json.load(file)
        # As the `typing` step writes it once it has accepted a theorem about this MIR.
        ids = sorted(function["id"] for function in host["functions"])
        proof = self.write("proof.json", dict(
            PROOF, mir_hash=host["mir_hash"], proved_items=ids,
            proof={"state": "proved", "judged_count": len(ids), "incomplete": False}))
        self.report(0, host, record, "--strict", "--proof", proof)

        for options, cfg in ((("--target", "x86_64-windows"), ("x86_64", "windows")),
                             (("--target", "wasm32-unknown-unknown"), ("wasm32", "unknown")),
                             (("--feature", "app/extra"), ("x86_64", "linux"))):
            with self.subTest(options=options):
                other = self.dumped(CONDITIONAL, *options)
                self.assertEqual(other["effective_cfg"], dict(zip(("target_arch", "target_os"), cfg)))
                self.assertNotEqual(other["mir_hash"], host["mir_hash"])
                _, err, _ = self.report(1, other, record)
                self.assertIn("the `mir_hash` of app is another than in its dump", err)
                # With a run of the same code as the dump, only the proof is of another's.
                self.step("interpret", "app", "--record-paths", "other.taken.json", "core.mir", "app.mir")
                with open(self.path("other.taken.json")) as file:
                    own = json.load(file)
                self.report(0, other, own, "--strict")
                out, _, found = self.report(5, other, own, "--proof", proof)
                self.assertRegex(out, "(?m)^not proved: .*of other code")
                self.assertEqual(found["status"], "proof refused")
                # Where nothing else is wrong, a head whose `cfg` isn't its target's is.
                if cfg != ("x86_64", "linux"):
                    for lying, taken in ((dict(other, requested_target="x86_64-linux"), own),
                                         (dict(host, requested_target=options[1]), record)):
                        out, _, found = self.report(4, lying, taken)
                        self.assertIn("cfg_target_mismatch", out)
                        self.assertEqual(found["status"], "incomplete")


if __name__ == "__main__":
    unittest.main()
