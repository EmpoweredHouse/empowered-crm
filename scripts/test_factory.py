import copy
import unittest

import factory

SHA = "a" * 40
BASE = {"flow": "milestone", "milestone": "A1", "branch": "milestone/a1", "events": []}


class DispatchTest(unittest.TestCase):
    def setUp(self):
        self.spec = factory.load()
        self.run = copy.deepcopy(BASE)

    def advance(self, stage, outcome="pass", **data):
        self.run["events"].append(dict(stage=stage, outcome=outcome, **data))
        return factory.next_stage(self.spec, self.run)

    def test_resume_and_revise(self):
        plan = self.advance("prepare", base=SHA, coordination="GRO-1")
        self.assertEqual((plan["model"], plan["effort"]), ("gpt-6.3-astra", "high"))
        self.advance("brief", brief="v1")
        result = self.advance("approval", "revise", human="decision link")
        self.assertEqual(result["stage"], "brief")
        self.assertEqual(result, factory.next_stage(self.spec, self.run))

    def test_reject_skips_missing_gate_and_wrong_branch(self):
        for changes in ({"branch": "main"}, {"milestone": "A1 A2"},
                        {"events": [{"stage": "integrate", "outcome": "pass"}]}):
            with self.assertRaises(ValueError):
                factory.next_stage(self.spec, {**self.run, **changes})
        self.advance("prepare", base=SHA, coordination="GRO-1")
        self.advance("brief", brief="v1")
        with self.assertRaisesRegex(ValueError, "human"):
            self.advance("approval")

    def test_bad_graph(self):
        for field, value in [("worker", "unknown"), ("to", {"pass": "nowhere"}),
                             ("to", {"pass": "prepare"})]:
            spec = copy.deepcopy(self.spec)
            spec["flows"]["milestone"]["prepare"][field] = value
            with self.assertRaises(ValueError):
                factory.validate(spec)

    def test_issue_claim_and_blockers(self):
        self.run.update(flow="issue", issue="GRO-53")
        for claims, blockers in [([], []), (["one", "two"], []), (["one"], ["GRO-51"])]:
            self.run["events"] = []
            with self.assertRaises(ValueError):
                self.advance("prepare", claims=claims, blockers=blockers, brief="v1")
        self.run["events"] = []
        self.assertEqual(self.advance("prepare", claims=["one"], blockers=[], brief="v1")["stage"], "build")
