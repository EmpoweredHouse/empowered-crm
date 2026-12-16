import copy
import unittest

import factory
from test_contract_gate import impact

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
        self.advance("brief", brief="v1", issues=["GRO-53"], scenarios="owner examples")
        result = self.advance("approval", "revise", human="decision link")
        self.assertEqual(result["stage"], "brief")
        self.assertEqual(result, factory.next_stage(self.spec, self.run))

    def test_reject_skips_missing_gate_and_wrong_branch(self):
        for changes in ({"branch": "main"}, {"milestone": "A1 A2"},
                        {"events": [{"stage": "integrate", "outcome": "pass"}]}):
            with self.assertRaises(ValueError):
                factory.next_stage(self.spec, {**self.run, **changes})
        self.advance("prepare", base=SHA, coordination="GRO-1")
        self.advance("brief", brief="v1", issues=["GRO-53"], scenarios="owner examples")
        with self.assertRaisesRegex(ValueError, "human"):
            self.advance("approval")

    def test_dispatch_preserves_approved_issue_set(self):
        self.advance("prepare", base=SHA, coordination="GRO-1")
        self.advance("brief", brief="v1", issues=["GRO-2"], scenarios="owner examples")
        self.advance("approval", human="decision link")
        with self.assertRaisesRegex(ValueError, "approved"):
            self.advance("dispatch", issues=["GRO-2", "GRO-3"])
        self.run["events"].pop()
        self.advance("dispatch", issues=["GRO-2"])
        self.advance("integrate", "fail", sha=SHA, checks="tests failed")
        with self.assertRaisesRegex(ValueError, "approved"):
            self.advance("dispatch", issues=["GRO-3"])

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
        self.assertEqual(self.advance("prepare", claims=["one"], blockers=[], brief="v1")["stage"], "impact")


class QualityTest(unittest.TestCase):
    advance = DispatchTest.advance

    def setUp(self):
        self.spec = factory.load()
        self.run = {**BASE, "flow": "issue", "issue": "GRO-53", "events": []}
        self.advance("prepare", claims=["start"], blockers=[], brief="v1")
        self.advance("impact", base=SHA, assessment="layout only", changes=[])
        self.build()

    def build(self):
        self.advance("build", contractBase=SHA, sha=SHA, tests="test log", session="builder")

    def card(self):
        return {
            "acceptance": "criteria link", "checks": "checks link", "review": "review link",
            "contract": "no change", "docs": "guide link", "integration": "build link", "integratedSha": SHA,
            "recovery": "retry log", "claims": [], "unresolved": [],
            "evidence": {"ui": True, "desktop": "image1", "narrow": "image2",
                         "keyboard": "passed", "pointer": "passed"},
            "ratings": dict.fromkeys(self.spec["weights"], 5),
        }

    def reviewed(self):
        self.advance("review", sha=SHA, findings="review link", session="reviewer", impactLog=impact(SHA))
        self.advance("playtest", sha=SHA, results="test link", session="tester")

    def test_refuse_stale_review_and_self_review(self):
        for sha, session in [(SHA, "builder"), ("b" * 40, "reviewer")]:
            with self.assertRaises(ValueError):
                self.advance("review", sha=sha, findings="review", session=session, impactLog=impact(sha))
            self.run["events"].pop()

    def test_every_round_requires_impact_and_separate_broad_challenge(self):
        for log in [None, impact("b"*40), impact(SHA, risk="broad"),
                    impact(SHA, risk="broad", redSession="builder"),
                    impact(SHA, diagram="-"), impact(SHA, log="-"),
                    *(dict(impact(SHA), **{key: " "}) for key in impact(SHA))]:
            with self.subTest(log=log), self.assertRaises(ValueError):
                self.advance("review", "fail", sha=SHA, session="r", findings="bug", impactLog=log)
            self.run["events"].pop()
        self.advance("review", sha=SHA, session="r", findings="ok",
                     impactLog=impact(SHA, risk="broad", redSession="red"))
        with self.assertRaises(ValueError):
            self.advance("playtest", sha=SHA, session="red", results="ok")

    def test_retry_preserves_authors_and_log(self):
        self.advance("review", "fail", sha=SHA, session="first", findings="bug", impactLog=impact(SHA))
        self.advance("build", contractBase=SHA, sha=SHA, tests="log", session="other")
        for log in (impact(SHA, risk="broad", redSession="builder"),
                    impact(SHA, log="https://linear.app/empoweredhouse/document/other")):
            with self.assertRaises(ValueError):
                self.advance("review", sha=SHA, session="second", findings="ok", impactLog=log)
            self.run["events"].pop()

    def test_retry_limit_needs_human(self):
        for attempt in range(3):
            result = self.advance("review", "fail", sha=SHA, session=f"reviewer-{attempt}", findings="bug", impactLog=impact(SHA))
            if attempt < 2:
                self.build()
        self.assertEqual(result["stage"], "escalate")
        self.assertEqual(self.advance("escalate", human="decision")["stage"], "build")

    def test_visual_handoff(self):
        self.reviewed()
        card = self.card()
        result = self.advance("handoff", sha=SHA, summary="change", card=card)
        self.assertEqual(result["stage"], "done")
        self.assertEqual(result["quality"], 100)
        for key in ["acceptance", "checks", "review", "recovery", "contract", "docs", "claims"]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                factory.score(self.spec, {**card, key: False})
        for key in ["desktop", "narrow", "keyboard", "pointer"]:
            with self.assertRaises(ValueError):
                factory.score(self.spec, {**card, "evidence": {**card["evidence"], key: ""}})

    def test_nonvisual_and_advisory_score(self):
        card = self.card()
        card["evidence"] = {"ui": False, "reason": "API only", "log": "test report"}
        card["ratings"]["correctness"] = 0
        self.assertEqual(factory.score(self.spec, card), 65)
        card["ratings"]["correctness"] = True
        with self.assertRaises(ValueError):
            factory.score(self.spec, card)

    def test_milestone_requires_every_issue_on_integrated_revision(self):
        self.reviewed()
        self.advance("handoff", sha=SHA, summary="change", card=self.card())
        issue = self.run
        self.run = {**BASE, "events": []}
        self.advance("prepare", base=SHA, coordination="GRO-1")
        self.advance("brief", brief="v1", issues=["GRO-53"], scenarios="owner examples")
        self.advance("approval", human="approval link")
        self.advance("dispatch", issues=["GRO-53"])
        self.advance("integrate", sha=SHA, checks="CI")
        for records in [[], [issue, issue], [{**issue, "events": issue["events"][:-1]}]]:
            with self.assertRaises(ValueError):
                self.advance("handoff", sha=SHA, summary="summary", records=records)
            self.run["events"].pop()
        self.assertEqual(self.advance("handoff", sha=SHA, summary="summary", records=[issue])["stage"], "gate")
        self.assertEqual(self.advance("gate", human="gate link")["stage"], "done")
