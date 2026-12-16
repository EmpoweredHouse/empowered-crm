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
