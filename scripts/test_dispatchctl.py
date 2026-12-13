import json
import subprocess
import sys
import unittest
from unittest.mock import patch

import dispatchctl as ctl
from test_contract_gate import BASE, REV, OTHER, event


def history(*events):
    return dict(flow="issue", milestone="A1", branch="milestone/a1", issue="GRO-1",
                events=[event("prepare", claims=["agent"], blockers=[], brief="v1"), *events])


def unchanged(*events):
    return history(event("impact", base=BASE, assessment="docs", changes=[]), *events)


BUILD = event("build", sha=OTHER, tests="log", session="b", contractBase=BASE)


class DispatchTest(unittest.TestCase):
    def test_build_and_retry_withhold_assignment(self):
        for run in (unchanged(), unchanged(BUILD, event("review", "fail", sha=OTHER,
                                                       session="r", findings="fix"))):
            result = ctl.dispatch("next", run)
            self.assertFalse(result["authorized"])
            self.assertNotIn("worker", result)
            with patch("factory.authorize", side_effect=ValueError("dirty")), self.assertRaises(ValueError):
                ctl.dispatch("authorize", run)

    def test_mixed_declarations_require_owner_and_both_cases(self):
        run = history(event("impact", "change", changes=["command", "invariant", "query"],
                            assessment="submit", base=BASE),
                      event("specify", "internal", commands=["submit"], invariants=["active"],
                            proposal="v1", replay="compatible"))
        with self.assertRaises(ValueError):
            ctl.dispatch("next", run)
        run["events"][-1]["outcome"] = "pass"
        self.assertEqual(ctl.dispatch("next", run)["stage"], "owner")
        run["events"].extend([event("owner", owner="ops", proposal="v1", human="link"),
                              event("scenarios", session="a", proposal="v1", sha=REV,
                                    success={"submit": "ok"}, rejected={})])
        with self.assertRaises(ValueError):
            ctl.dispatch("next", run)
        run["events"][-1]["rejected"]["active"] = "refused"
        self.assertEqual(ctl.dispatch("next", run)["stage"], "validate")

    def test_review_checks_candidate_and_integration_refuses_issue(self):
        with patch("factory.authorize", side_effect=ValueError("drift")), self.assertRaises(ValueError):
            ctl.dispatch("next", unchanged(BUILD))
        with self.assertRaises(ValueError):
            ctl.dispatch("integrate", {"history": unchanged()})

    def test_failed_regressions_block_readiness(self):
        with patch("milestone.prepare", return_value={}), patch("dispatchctl.run_check",
                side_effect=subprocess.CalledProcessError(1, "test")), self.assertRaises(subprocess.CalledProcessError):
            ctl.dispatch("preflight", dict(milestone="A1", base=BASE, sha=BASE, run="trial"))

    def test_cli_fails_closed(self):
        result = subprocess.run([sys.executable, "-B", "scripts/dispatchctl.py", "next"],
                                input='{"flow":"secret"}', capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(json.loads(result.stdout)["ok"])
        self.assertNotIn("secret", result.stdout)

    def test_integration_only_verifies_complete_candidate(self):
        ids = ["GRO-1"]
        run = dict(flow="milestone", milestone="A1", branch="milestone/a1", events=[
            event("prepare", base=BASE, coordination="gate"),
            event("brief", brief="v1", scenarios="cases", issues=ids),
            event("approval", human="link"), event("dispatch", issues=ids)])
        record = unchanged(BUILD, event("review", sha=OTHER, session="r", findings="ok"),
                           event("playtest", sha=OTHER, session="p", results="ok"))
        data = dict(history=run, sha=REV, records=[record])
        with patch("dispatchctl.ancestor") as ancestry, patch("milestone.checkout"), \
                patch("dispatchctl.run_check") as check:
            for records in ([], [record, record], [unchanged(BUILD)]):
                with self.assertRaises(ValueError):
                    ctl.dispatch("integrate", dict(data, records=records))
            check.assert_not_called()
            self.assertTrue(ctl.dispatch("integrate", data)["verified"])
            ancestry.assert_called_with(OTHER, REV)
            check.assert_called_once_with("ehosctl", "verify")
            check.side_effect = subprocess.CalledProcessError(1, "ehosctl")
            with self.assertRaises(subprocess.CalledProcessError):
                ctl.dispatch("integrate", data)
