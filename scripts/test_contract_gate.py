import copy
import json
import sys
import subprocess
import tempfile
import unittest
from pathlib import Path

import factory

BASE, REV, OTHER = (c * 40 for c in "abc")


def impact(sha, **overrides):
    return dict(dict(sha=sha, log="https://linear.app/empoweredhouse/document/log-123", changes="Handle denial",
                     consequences="No stale data", decision="Clear on refusal",
                     radius="View and export", diagram="flowchart LR\n API --> View",
                     question="What if access expires?", answer="Check again on refresh",
                     simplicity="Reuse context", verification="denial test passed",
                     risk="local"), **overrides)


def event(stage, outcome="pass", **fields):
    if stage in ("review", "contract_review"):
        fields.setdefault("impactLog", impact(fields["sha"], risk="broad", redSession="red-" + stage))
    return dict(stage=stage, outcome=outcome, **fields)


class ContractGateTest(unittest.TestCase):
    def setUp(self):
        self.spec = factory.load()
        self.events = [
            event("prepare", claims=["agent"], blockers=[], brief="v1"),
            event("impact", "change", base=BASE, assessment="add submit", changes=["command", "invariant"]),
            event("specify", proposal="v2", replay="no stored event changes",
                  commands=["submit"], invariants=["active"]),
            event("owner", proposal="v2", owner="process owner", human="approval link"),
            event("scenarios", sha=REV, proposal="v2", session="author",
                  success={"submit": "scenario 1"}, rejected={"active": "scenario 2"}),
            event("validate", sha=REV, report="CI link",
                  checks={"compile": 0, "contract": 0, "schema": 0, "scenarios": 0}),
            event("contract_review", sha=REV, session="reviewer", findings="review link"),
        ]

    def replay(self, events):
        return factory.next_stage(self.spec, dict(flow="issue", milestone="A1", issue="GRO-53",
                                                 branch="milestone/a1", events=events))

    def test_only_reviewed_revision_unlocks_build(self):
        self.assertEqual(self.replay(self.events)["contractBase"], REV)
        for i in range(1, len(self.events)):
            with self.subTest(skip=i), self.assertRaises(ValueError):
                self.replay(self.events[:i] + self.events[i + 1:] +
                            [event("build", sha=OTHER, contractBase=REV, session="b", tests="ok")])

    def test_declaration_review_binds_base_patch_proposal_and_report(self):
        self.events[2]["mode"] = "declaration"
        for e in self.events[4:]:
            e.update(sha=BASE, patch="a" * 64)
        self.events[5].update(report="b" * 64, checks=dict(compile=0, contract=0, schema=0, coverage=0))
        self.events[6]["impactLog"]["sha"] = BASE
        self.events[6].update(report="b" * 64, proposal="v2")
        self.assertEqual(self.replay(self.events)["patch"], "a" * 64)
        for index, key, value in [(2, "mode", "commit"), (3, "human", ""), (4, "sha", REV),
                                  (5, "patch", "d" * 64), (5, "checks", {}), (6, "session", "author"),
                                  (6, "report", "c" * 64), (6, "proposal", "v3"), (6, "sha", OTHER)]:
            events = copy.deepcopy(self.events)
            events[index][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.replay(events)

        self.events.extend([event("build", sha=OTHER, contractBase=BASE, tests="log", session="b"),
                            event("review", sha=OTHER, findings="review", session="r")])
        with self.assertRaisesRegex(ValueError, "fixture review"):
            self.replay(self.events)
        self.events[-1]["fixtureReview"] = "reviewed authenticated setup and refusal inputs"
        self.assertEqual(self.replay(self.events)["stage"], "playtest")

    def test_contract_needs_independent_challenge_even_on_revision(self):
        review = self.events[-1]
        review["outcome"] = "revise"
        for changes in (dict(risk="local"), dict(redSession="author"),
                        dict(redSession="reviewer"), dict(redSession="")):
            with self.assertRaises(ValueError):
                self.replay(self.events[:-1] + [dict(review, impactLog=dict(review["impactLog"], **changes))])

    def test_invalid_evidence(self):
        for index, field, value in [
            (1, "changes", []), (1, "assessment", " "), (1, "changes", ["unknown"]),
            (2, "outcome", "internal"), (2, "replay", ""), (3, "human", ""),
            (3, "proposal", "old"), (4, "proposal", "old"), (4, "success", {}),
            (4, "rejected", {"active": " "}), (5, "sha", OTHER), (5, "checks", {}),
            (6, "session", "author"), (6, "sha", OTHER),
        ]:
            events = copy.deepcopy(self.events)
            events[index][field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.replay(events)
        for name in self.events[5]["checks"]:
            events = copy.deepcopy(self.events)
            events[5]["checks"][name] = 1
            with self.subTest(check=name), self.assertRaises(ValueError):
                self.replay(events)

    def test_internal_change_and_revision(self):
        self.events[1]["changes"] = ["query"]
        self.events[2].update(outcome="internal", commands=[], invariants=[])
        self.events[4].update(success={}, rejected={})
        self.events.pop(3)
        self.assertEqual(self.replay(self.events)["stage"], "build")
        self.events[-1]["outcome"] = "revise"
        self.assertEqual(self.replay(self.events)["stage"], "specify")

    def test_unchanged_needs_reason_and_retries_keep_checkpoint(self):
        history = self.events[:1] + [event("impact", base=BASE, changes=[], assessment="layout")]
        self.assertEqual(self.replay(history)["contractBase"], BASE)
        history.extend([event("build", sha=OTHER, contractBase=BASE, session="b", tests="log"),
                        event("review", "fail", sha=OTHER, session="r", findings="fix")])
        self.assertEqual(self.replay(history)["contractBase"], BASE)
        with self.assertRaises(ValueError):
            self.replay(history + [event("build", sha=OTHER, contractBase=REV, session="b", tests="log")])
        history[1]["assessment"] = ""
        with self.assertRaises(ValueError):
            self.replay(history)

    def test_decision_is_terminal_without_build(self):
        self.events[0]["outcome"] = "decision"
        self.assertEqual(self.replay(self.events[:1] + [event("decision", human="link")])["stage"], "done")

    def test_graph_cannot_dispatch_builder_before_checkpoint(self):
        self.spec["flows"]["issue"]["prepare"]["to"]["pass"] = "build"
        with self.assertRaises(ValueError):
            factory.validate(self.spec)

    def test_git_rejects_contract_drift_and_mixed_revision(self):
        with tempfile.TemporaryDirectory() as repo:
            def git(*args):
                return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()

            def commit(path):
                (Path(repo) / path).write_text("change")
                git("add", path)
                git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "commit", "-qm", "test")
                return git("rev-parse", "HEAD")

            git("init", "-q")
            base = commit("README.md")
            history = self.events[:1] + [event("impact", base=base, changes=[], assessment="layout")]
            factory.authorize(self.replay(history), repo)
            def cli(command):
                data = dict(flow="issue", milestone="A1", issue="GRO-53",
                            branch="milestone/a1", events=history)
                return subprocess.run([sys.executable, "-B", factory.__file__, command],
                                      cwd=repo, input=json.dumps(data), text=True, capture_output=True)

            pending = json.loads(cli("next").stdout)
            self.assertFalse(pending["authorized"])
            self.assertNotIn("worker", pending)
            self.assertTrue(json.loads(cli("authorize").stdout)["authorized"])
            (Path(repo) / "dirty").touch()
            self.assertNotEqual(cli("authorize").returncode, 0)
            (Path(repo) / "dirty").unlink()
            (Path(repo) / "lib/crm").mkdir(parents=True)
            changed = commit("lib/crm/domain.ex")
            history.append(event("build", sha=changed, contractBase=base, session="builder", tests="log"))
            refused = cli("next")
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn("contract changed", refused.stderr)
            history.pop()
            self.events[1]["base"] = base
            for record in self.events[4:]:
                record["sha"] = changed
            self.events[-1]["impactLog"]["sha"] = changed
            factory.authorize(self.replay(self.events), repo)
            mixed = commit("implementation.py")
            for record in self.events[4:]:
                record["sha"] = mixed
            self.events[-1]["impactLog"]["sha"] = mixed
            with self.assertRaises(ValueError):
                factory.authorize(self.replay(self.events), repo)

    def test_owner_categories_cannot_use_internal_route(self):
        for kind in ("command_name", "command_fields", "by", "publication", "promise", "deadline"):
            events = copy.deepcopy(self.events[:3])
            events[1]["changes"] = [kind]
            events[2].update(commands=[], invariants=[], outcome="internal")
            with self.subTest(kind=kind), self.assertRaises(ValueError):
                self.replay(events)

    def test_declared_new_items_cannot_omit_names(self):
        for key in ("commands", "invariants"):
            events = copy.deepcopy(self.events[:3])
            events[2][key] = []
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.replay(events)

    def test_live_check_aborts_on_nonzero_exit(self):
        from unittest.mock import patch
        import contract_gate
        with patch("contract_gate.subprocess.run", side_effect=subprocess.CalledProcessError(1, "mix")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                contract_gate.run_checks()
            self.assertEqual(run.call_count, 1)
            self.assertTrue(run.call_args.kwargs["check"])

    def test_validation_failure_cannot_go_to_review(self):
        events = copy.deepcopy(self.events[:6])
        events[-1].update(outcome="revise")
        events[-1]["checks"]["scenarios"] = 1
        self.assertEqual(self.replay(events)["stage"], "specify")
        with self.assertRaises(ValueError):
            self.replay(events + self.events[6:])

    def test_existing_task_commands_require_both_pairs_and_reviewed_models(self):
        proposal = "GRO-80 v1 · 2026-12-17 · Task deadline kind"
        commands = ["create_task", "edit_task"]
        changes = ["command_fields", "event", "read_model", "invariant"]
        events = self.events
        events[1].update(changes=changes)
        events[2].update(mode="existing_command", commands=[], changedCommands=commands,
                         invariants=["valid_task_deadline"])
        events[3].update(owner="Karol Wojtaszek")
        for index in (2, 3, 4, 6):
            events[index].update(proposal=proposal)
        for e in events[4:]:
            e.update(sha=BASE, patch="a" * 64)
        events[4].update(success={name: "valid " + name for name in commands},
                         rejected={name: {"valid_task_deadline": "invalid " + name} for name in commands})
        for e in events[5:]:
            e.update(report="b" * 64, beforeModel="c" * 64, afterModel="d" * 64)
        events[5].update(checks=dict(compile=0, contract=0, schema=0, coverage=0))
        events[6]["impactLog"]["sha"] = BASE
        run = dict(flow="issue", milestone="B2", issue="GRO-80", branch="milestone/b2", events=events)
        self.assertEqual(factory.next_stage(self.spec, run)["patch"], "a" * 64)
        self.assertFalse(factory.replay(self.spec, run)["authorized"])
        with self.assertRaises(ValueError):
            self.replay(events)
        for i, key, value in [
            (1, "changes", changes + ["by"]), (2, "commands", ["create_task"]),
            (2, "mode", "commit"), (2, "mode", "declaration"), (2, "invariants", ["other"]),
            (2, "changedCommands", commands[:1]), (2, "changedCommands", ["create_task"] * 2),
            (2, "queries", ["list_tasks"]), (3, "proposal", "old"), (3, "human", ""),
            (4, "sha", REV), (4, "success", {"edit_task": "one"}), (4, "rejected", {}),
            (4, "rejected", {"valid_task_deadline": "old"}),
            (4, "rejected", dict.fromkeys(commands, {"valid_task_deadline": "same"})),
            (4, "rejected", dict.fromkeys(commands, {"wrong": "title"})),
            (5, "patch", "e" * 64), (5, "beforeModel", ""), (5, "afterModel", "c" * 64),
            (6, "session", "author"), (6, "afterModel", "f" * 64), (6, "beforeModel", ""),
            (6, "report", "e" * 64), (6, "proposal", "old")]:
            altered = copy.deepcopy(run)
            altered["events"][i][key] = value
            with self.subTest(field=key), self.assertRaises(ValueError):
                factory.next_stage(self.spec, altered)


class ExistingCommandV2Test(unittest.TestCase):
    def test_owner_binds_scope_revision_and_replay(self):
        from prove_declaration import example_history
        for kind in ("notes", "tasks"):
            record = example_history(BASE, kind)
            self.assertEqual(factory.next_stage(factory.load(), record)["stage"], "scenarios")
            for index, changes in [(2, dict(revision=2)), (2, dict(replay="different")),
                                   (2, dict(outcome="internal")), (2, dict(extra=True)),
                                   (3, dict(owner="other")), (3, dict(proposalDigest="0"*64)),
                                   (3, dict(human="unverified")), (1, dict(base=REV))]:
                bad = copy.deepcopy(record)
                bad["events"][index].update(changes)
                with self.subTest(kind=kind, changes=changes), self.assertRaises(ValueError):
                    factory.next_stage(factory.load(), bad)
            with self.assertRaises(ValueError):
                factory.next_stage(factory.load(), {**record, "issue": "GRO-99999"})

    def test_exact_delta_examples_and_review(self):
        from contract_gate import mappings
        from declarations import CHECK_NAMES, unique_keys
        from prove_declaration import example_history

        with self.assertRaises(ValueError):
            json.loads('{"proposal":1,"proposal":2}', object_pairs_hook=unique_keys)
        record = example_history(BASE, "tasks")
        spec, owner = record["events"][-2:]
        delta = spec["delta"]
        common = dict(sha=BASE, proposalDigest=owner["proposalDigest"], patch="a"*64)
        proof = dict(**common, report="b"*64, beforeModel="c"*64, afterModel="d"*64, difference="e"*64)
        record["events"].extend([
            event("scenarios", session="author", proposal=spec["proposal"], **common, **mappings(delta)),
            event("validate", checks=dict.fromkeys(CHECK_NAMES, 0), **proof),
            event("contract_review", session="reviewer", findings="checked", proposal=spec["proposal"], **proof)])
        self.assertEqual(factory.next_stage(factory.load(), record)["stage"], "build")
        for index, key in [(4, "patch"), (4, "success"), (4, "rejected"), (5, "checks"),
                           (6, "session"), *((6, k) for k in proof)]:
            bad = copy.deepcopy(record)
            bad["events"][index][key] = "author" if key == "session" else "0"*64
            with self.subTest(key=key), self.assertRaises(ValueError):
                factory.next_stage(factory.load(), bad)
        for group, value in [("fields", {"extra": "id"}), ("state", {}), ("rules", {}),
                             ("history", {}), ("examples", delta["examples"][:1]),
                             ("examples", [delta["examples"][0]] * 3), ("source", "ehos_contract.lock"),
                             ("aggregate", "other"), ("command", "other"), ("unknown", "value")]:
            bad = copy.deepcopy(record)
            bad["events"][2]["delta"][group] = value
            with self.subTest(group=group), self.assertRaises(ValueError):
                factory.next_stage(factory.load(), bad)

    def test_rules_alone_still_require_an_owner_and_bounded_runtime_data(self):
        from contract_gate import proposal_digest
        from prove_declaration import example_history

        record = example_history(BASE, "notes")
        impact_event, spec, owner = record["events"][1:]
        impact_event["changes"] = ["invariant"]
        spec["delta"]["fields"] = {}
        owner["proposalDigest"] = proposal_digest(spec, record["issue"], record["milestone"], BASE)
        prefix = {**record, "events": record["events"][:-1]}
        self.assertEqual(factory.next_stage(factory.load(), prefix)["stage"], "owner")
        self.assertEqual(factory.next_stage(factory.load(), record)["stage"], "scenarios")
        spec["outcome"] = "internal"
        with self.assertRaises(ValueError):
            factory.next_stage(factory.load(), prefix)
        spec["outcome"] = "pass"
        for value in ({"$event": -1}, {"$event": True}, {"$event": 2}, {"$identity": "x", "extra": 1},
                      {"$callback": "forbidden"}):
            spec["delta"]["examples"][0]["runtime"]["input"]["note_id"] = value
            with self.subTest(value=value), self.assertRaises(ValueError):
                factory.next_stage(factory.load(), prefix)
