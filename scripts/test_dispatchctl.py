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

class EvidenceTest(unittest.TestCase):
    def setUp(self):
        self.data = dict(sha=BASE, environment="local-pg17", tool="python3.12",
                         check="unittest", scope="GRO-1/scripts")
        self.git = dict(sha=BASE, tree=REV, branch="milestone/a1", dirty=False)

    def test_reference_is_scoped_and_only_advisory(self):
        with patch("dispatchctl.state", return_value=self.git):
            ref = ctl.dispatch("evidence", dict(self.data, report="linear-comment-12", exitCode=0))
            request = dict(self.data, reference=ref)
            self.assertTrue(ctl.dispatch("reuse", request)["advisory"])
            for field in self.data:
                with self.subTest(field=field), self.assertRaises(ValueError):
                    ctl.dispatch("reuse", dict(request, **{field: "different"}))
            for change in (dict(tree=OTHER), dict(sha=OTHER), dict(dirty=True), dict(branch="main")):
                with patch("dispatchctl.state", return_value=dict(self.git, **change)), self.assertRaises(ValueError):
                    ctl.dispatch("reuse", request)
            for code in (False, 1, None):
                with self.assertRaises(ValueError):
                    ctl.dispatch("evidence", dict(self.data, report="log", exitCode=code))
            with self.assertRaises(ValueError):
                ctl.dispatch("reuse", dict(request, reference=dict(ref, report="changed")))

    def test_resume_reconciles_history_scope_and_checkout(self):
        run = dict(flow="milestone", milestone="A1", branch="milestone/a1", events=[
            event("prepare", base=BASE, coordination="gate"),
            event("brief", brief="v1", scenarios="cases", issues=["GRO-1"]),
            event("approval", human="link")])
        queue = dict(approved=["GRO-1"], discoveries={}, issues=[
            dict(id="GRO-1", status="Todo", resources=[], blockedBy=[], description="private")])
        data = dict(history=run, sha=BASE, snapshot=queue)
        with patch("dispatchctl.state", return_value=self.git), patch("dispatchctl.ancestor"):
            result = ctl.dispatch("resume", data)
            self.assertEqual(result["stage"], "dispatch")
            self.assertEqual(result["queue"]["ready"], ["GRO-1"])
            self.assertNotIn("private", json.dumps(result))
            with self.assertRaises(ValueError):
                ctl.dispatch("resume", dict(data, sha=OTHER))
            run["events"][1]["issues"] = ["GRO-2"]
            with self.assertRaises(ValueError):
                ctl.dispatch("resume", data)


class FocusTest(unittest.TestCase):
    def test_impact_entry_after_retry(self):
        failed = event("review", "fail", sha=OTHER, session="r", findings="bug")
        run = unchanged(BUILD, failed)
        self.assertIn("OPEN", ctl.dispatch("impact", run)["markdown"])
        run["events"].extend([dict(BUILD, sha=REV),
                              event("review", sha=REV, session="r2", findings="fixed")])
        run["events"][-1]["impactLog"]["redSession"] = "red2"
        entry = ctl.dispatch("impact", run)["markdown"]
        for value in (OTHER, REV, "GRO-1", "mermaid", "What if access expires?", "fixed", "red"):
            self.assertIn(value, entry)
        run["events"][-1]["impactLog"]["sha"] = OTHER
        with self.assertRaises(ValueError):
            ctl.dispatch("impact", run)

    def test_only_next_independent_role_receives_bounded_brief(self):
        run = unchanged(BUILD)
        data = dict(history=run, acceptance="visible", failure="denied", retry="repeat",
                    findings="none", secret="omit", role="review")
        with patch("factory.authorize"), patch("declarations.protected_diff", return_value=None), patch("dispatchctl.clean"):
            result = ctl.dispatch("brief", data)
            self.assertEqual(result["sha"], OTHER)
            self.assertIn(BASE, result["diff"])
            self.assertNotIn("omit", json.dumps(result))
            for change in (dict(role="playtest"), dict(retry=""), dict(findings="x"*5000)):
                with self.assertRaises(ValueError):
                    ctl.dispatch("brief", dict(data, **change))
            run["events"].append(event("review", session="r", sha=OTHER, findings="review link"))
            play = ctl.dispatch("brief", dict(data, role="playtest"))
            self.assertNotEqual(result["task"], play["task"])
            self.assertEqual(play["sha"], result["sha"])
            run["events"].append(event("playtest", "fail", session="p", sha=OTHER, results="fix"))
            with self.assertRaises(ValueError):
                ctl.dispatch("brief", data)

    def test_startup_counts_cache_once_and_never_echoes_context(self):
        for provider, counts in [("codex", dict(input_tokens=20, cached_input_tokens=15)),
                                 ("claude", dict(input_tokens=2, cache_creation_input_tokens=3,
                                                 cache_read_input_tokens=15))]:
            data = dict(provider=provider, role="review", usage=dict(counts, prompt="secret"),
                        startupMs=123, token="secret")
            result = ctl.dispatch("startup", data)
            self.assertEqual(result["inputTokens"], 20)
            self.assertEqual(result["cachedTokens"], 15)
            self.assertNotIn("secret", json.dumps(result))
            for invalid in (True, -1, "secret", None):
                with self.assertRaises(ValueError):
                    ctl.dispatch("startup", dict(data, usage=dict(counts, input_tokens=invalid)))


class RetryTest(unittest.TestCase):
    def test_resume_tracks_only_the_current_successful_integration(self):
        ids = ["GRO-1"]
        run = dict(flow="milestone", milestone="A1", branch="milestone/a1", events=[
            event("prepare", base=BASE, coordination="gate"),
            event("brief", brief="v1", scenarios="cases", issues=ids),
            event("approval", human="link"), event("dispatch", issues=ids),
            event("integrate", "fail", sha=REV, checks="failed")])
        data = dict(history=run, sha=OTHER)
        with patch("dispatchctl.clean", return_value=dict(sha=OTHER, branch="milestone/a1")), \
                patch("dispatchctl.ancestor"):
            self.assertEqual(ctl.dispatch("resume", data)["stage"], "dispatch")
            run["events"].append(event("dispatch", issues=ids))
            self.assertEqual(ctl.dispatch("resume", data)["stage"], "integrate")
            run["events"].append(event("integrate", sha=REV, checks="passed"))
            with self.assertRaisesRegex(ValueError, "stale integration"):
                ctl.dispatch("resume", data)

    def test_cli_explains_refusal_without_echoing_input(self):
        result = subprocess.run([sys.executable, "-B", "scripts/dispatchctl.py", "evidence"],
                                input='{"sha":"secret"}', capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("wrong or dirty checkout", result.stderr)
        self.assertNotIn("secret", result.stdout + result.stderr)

    def test_dependency_revision_invalidates_evidence(self):
        data = dict(sha=BASE, environment="local", tool="mix", check="test", scope="scripts")
        with patch("dispatchctl.clean", return_value=dict(sha=BASE, tree=REV)), \
                patch("dispatchctl.Path.glob", return_value=[ctl.Path("deps/example/.git")]), \
                patch("dispatchctl.git", side_effect=[BASE, OTHER]):
            ref = ctl.dispatch("evidence", dict(data, report="verified", exitCode=0))
            with self.assertRaisesRegex(ValueError, "stale evidence"):
                ctl.dispatch("reuse", dict(data, reference=ref))

    def test_contract_review_startup(self):
        data = dict(provider="codex", role="contract_review", startupMs=1,
                    usage=dict(input_tokens=2, cached_input_tokens=1))
        self.assertEqual(ctl.dispatch("startup", data)["role"], "contract_review")


class DeclarationReplayTest(unittest.TestCase):
    def test_compact_replay_preserves_declaration_receipts(self):
        from prove_declaration import history as declaration_history
        with patch("declarations.patch", return_value={}):
            run = declaration_history(BASE, ["command"], dict(mode="declaration", commands=["add"], invariants=[]),
                                      dict(sha=BASE, patch="d" * 64, success={"add": "ok"}, rejected={}),
                                      "model", OTHER, 0)
        events = run["events"]
        pending = dict(run, events=events[:-3])
        self.assertFalse(ctl.dispatch("next", pending)["authorized"])
        with patch("declarations.authorize_patch") as release, patch("factory.authorize") as ordinary:
            self.assertTrue(ctl.dispatch("authorize", pending)["authorized"])
            release.assert_called_once()
            ordinary.assert_not_called()
        for history in (dict(run, events=events[:-2]), run):
            with patch("declarations.verify_build", side_effect=ValueError("missing receipt")) as check:
                with self.assertRaisesRegex(ValueError, "missing receipt"):
                    ctl.dispatch("next", history)
                check.assert_called_once_with(history, OTHER)

    def test_compact_integration_stops_before_verification_on_replay_failure(self):
        run = dict(flow="milestone", milestone="A1", branch="milestone/a1", events=[
            event("prepare", base=BASE, coordination="gate"),
            event("brief", brief="v1", scenarios="cases", issues=["GRO-1"]),
            event("approval", human="link"), event("dispatch", issues=["GRO-1"])])
        record = unchanged(BUILD, event("review", sha=OTHER, session="r", findings="ok"),
                           event("playtest", sha=OTHER, session="p", results="ok"))
        with patch("dispatchctl.ancestor"), patch("milestone.checkout"), patch("dispatchctl.verify") as verify, \
                patch("declarations.integrated", side_effect=ValueError("stale manifest")) as replay:
            with self.assertRaisesRegex(ValueError, "stale manifest"):
                ctl.dispatch("integrate", dict(history=run, sha=REV, records=[record]))
            replay.assert_called_once_with([record], REV)
            verify.assert_not_called()
