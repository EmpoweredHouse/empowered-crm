import os
import subprocess
import tempfile
from argparse import Namespace
import unittest
from pathlib import Path
from unittest.mock import patch

import milestone
import linear_session

SHA = "a" * 40


def issue(number, state="Todo", **extra):
    return dict(id=f"GRO-{number}", status=state, description="Human text",
                projectId=linear_session.PROJECT, **extra)


class SessionTest(unittest.TestCase):
    def setUp(self):
        self.current = issue(1, labels=["UX"])
        self.args = dict(issue="GRO-1", run="A2-1-123", role="builder", model="astra",
                         link="[Lead](t3-thread://local/lead)", summary="Brief v1")
        self.comments = []

    def step(self, action, **opts):
        request = dict(self.args, action=action, **opts)
        snapshot = dict(issue=self.current.copy(), comments=self.comments.copy())
        plan = linear_session.plan(request, snapshot)
        if "save_issue" in plan:
            change = plan["save_issue"]
            self.current["status"] = change.get("state", self.current["status"])
            desc = self.current["description"]
            labels = set(self.current["labels"])
            labels.update(change.get("addLabels", []))
            self.current["labels"] = sorted(labels.difference(change.get("removeLabels", [])))
            op = change.get("patch", [dict(op="prepend", text="")])[0]
            if op["op"] == "prepend":
                desc = op["text"] + desc
            else:
                self.assertIn(op["old_string"], desc)
                desc = desc.replace(op["old_string"], op["new_string"], 1)
            self.current["description"] = desc
        if "save_comment" in plan:
            self.comments.append(dict(id=str(len(self.comments)), body=plan["save_comment"]["body"]))
        linear_session.verify(plan["expected"], dict(issue=self.current, comments=self.comments))
        return plan

    def test_active_review_label_and_readback(self):
        plan = self.step("claim", role="reviewer")
        self.assertEqual(self.current["labels"], ["Agent active", "UX"])
        self.current["labels"].remove("Agent active")
        with self.assertRaisesRegex(ValueError, "label"):
            linear_session.verify(plan["expected"], dict(issue=self.current, comments=self.comments))
        retry = self.step("claim", role="reviewer")
        self.assertEqual(retry["save_issue"], dict(id="GRO-1", addLabels=["Agent active"]))
        self.step("complete", state="In Review")
        self.assertEqual(self.current["labels"], ["UX"])
        self.assertEqual(self.current["status"], "In Review")

    def test_round_trip_and_retry(self):
        self.step("claim")
        self.assertNotIn("save_comment", self.step("claim"))
        self.current["description"] = self.current["description"].replace("](t3-", "](<t3-").replace("lead)", "lead>)")
        self.current["description"] += " updated"
        self.step("bind", child="[Worker](t3-thread://local/worker)")
        self.step("evidence", summary="Synthetic test log", sha=SHA)
        self.step("complete", state="In Review", summary="Candidate ready")
        self.assertEqual(self.current["description"], "Human text updated")
        self.assertEqual(self.current["status"], "In Review")
        self.assertEqual(len(self.comments), 4)

    def test_retry_after_comment_only_and_truncated_readback(self):
        plan = self.step("claim")
        self.comments[0]["body"] = self.comments[0]["body"].splitlines()[0]
        self.current = issue(1, labels=["UX"])
        self.assertNotIn("save_comment", self.step("claim"))
        self.step("complete", state="Todo")
        self.assertEqual(list(self.step("complete", state="Todo")), ["expected"])
        with self.assertRaises(ValueError):
            self.step("claim")
        with self.assertRaises(ValueError):
            linear_session.verify(plan["expected"], dict(issue=self.current, comments=self.comments,
                                                         hasNextPage=True))

    def test_duplicate_bind_and_changed_child(self):
        self.step("claim")
        self.step("bind", child="[Worker](t3-thread://local/worker)")
        self.assertEqual(list(self.step("bind", child="[Worker](t3-thread://local/worker)")), ["expected"])
        with self.assertRaises(ValueError):
            self.step("bind", child="[Worker](t3-thread://local/other)")

    def test_assignment_during_claim_stops_work_but_allows_marker_cleanup(self):
        plan = self.step("claim")
        for field in ("assignee", "assigneeId", "delegate", "delegateId"):
            with self.subTest(field=field):
                self.current[field] = "New owner"
                with self.assertRaisesRegex(ValueError, "assigned"):
                    linear_session.verify(plan["expected"], dict(issue=self.current, comments=self.comments))
                with self.assertRaisesRegex(ValueError, "assigned"):
                    self.step("bind", child="[Worker](t3-thread://local/worker)")
                with self.assertRaisesRegex(ValueError, "assigned"):
                    self.step("evidence", sha=SHA)
                del self.current[field]
        self.current["assignee"] = "New owner"
        cleanup = self.step("complete", state="Todo")
        self.assertNotIn("state", cleanup["save_issue"])
        self.assertEqual(self.current["description"], "Human text")
        self.assertEqual(self.current["status"], "In Progress")

    def test_foreign_claim_and_wrong_project(self):
        for row in (issue(1, "Done"), issue(1, assignee="Tim"), issue(2),
                    dict(issue(1), projectId="wrong"), issue(1, delegate="someone")):
            with self.assertRaises(ValueError):
                linear_session.plan(dict(self.args, action="claim"), dict(issue=row, comments=[]))
        self.step("claim")
        for action in ("claim", "bind", "evidence", "complete"):
            with self.assertRaises(ValueError):
                self.step(action, run="A2-1-12")

    def test_no_blind_completion_or_unverified_write(self):
        plan = self.step("claim")
        with self.assertRaises(ValueError):
            self.step("complete", state="Done")
        with self.assertRaises(ValueError):
            linear_session.verify(plan["expected"], dict(issue=self.current, comments=[]))
        self.current["description"] += "\n**Active agent session**"
        with self.assertRaises(ValueError):
            self.step("complete", state="Todo")


class DispatchTest(unittest.TestCase):
    def test_metrics_union_clips_to_window_and_counts_failures(self):
        def stamp(t):
            return f"2026-12-12T12:00:{t:02d}Z"

        runs = [dict(runId=str(i), startedAt=stamp(a), completedAt=stamp(b), status=s)
                for i, (a, b, s) in enumerate([(0, 10, "completed"), (5, 15, "failed"),
                                                (20, 40, "completed")])]
        report = milestone.metrics(dict(start=stamp(2), end=stamp(30), runs=runs))
        self.assertEqual((report["elapsed"], report["active"], report["idle"]), (28, 23, 5))
        self.assertEqual((report["runSeconds"], report["failed"]), (28, 1))
        with self.assertRaises(ValueError):
            milestone.metrics(dict(start=stamp(2), end=stamp(30), runs=runs * 2))

    def test_shared_interface_readers_run_together_and_exclude_writers(self):
        rows = [dict(issue(n), resources=[role], reads=["contacts"], blockedBy=[])
                for n, role in enumerate(["ui", "backend", "qa"], 1)]
        rows.append(dict(issue(4), resources=["contacts"], blockedBy=[]))
        data = dict(approved=[r["id"] for r in rows], issues=rows, discoveries={})
        self.assertEqual(milestone.status(data)["ready"], data["approved"][:3])
        rows[-1]["status"] = "In Progress"
        self.assertEqual(milestone.status(data)["ready"], [])
        rows[0]["status"] = "In Progress"
        with self.assertRaises(ValueError):
            milestone.status(data)

    def test_status_separates_scope_and_reserves_shared_resources(self):
        def item(n, **kwargs):
            return dict(issue(n), resources=["mix.lock"], blockedBy=[], **kwargs)

        rows = [item(1), item(2), dict(item(3), blockedBy=["GRO-1"], resources=[]),
                item(4), item(5), item(6)]
        data = dict(approved=["GRO-1", "GRO-2", "GRO-3"], issues=rows,
                    discoveries={"GRO-4": "release-risk", "GRO-5": "follow-up", "GRO-6": "blocker"})
        result = milestone.status(data)
        self.assertEqual(result["ready"], ["GRO-1"])
        self.assertEqual(set(result["waiting"]), {"GRO-2", "GRO-3"})
        self.assertEqual(result["outside"], data["discoveries"])
        self.assertEqual(result["total"], 3)
        rows[1]["status"] = "In Progress"
        self.assertEqual(milestone.status(data)["ready"], [])
        del data["discoveries"]["GRO-4"]
        with self.assertRaises(ValueError):
            milestone.status(data)

    def test_checkout_refuses_dirty_wrong_branch_or_wrong_sha(self):
        for branch, sha, dirty in [("main", SHA, ""), ("milestone/a1", SHA, "M AGENTS.md"),
                                   ("milestone/a1", "b" * 40, "")]:
            with patch.object(milestone, "git", side_effect=["", branch, sha, dirty]):
                with self.assertRaises(ValueError):
                    milestone.checkout("A1", SHA)

    def test_preflight_validates_ancestry_and_stops_on_audit_failure(self):
        args = Namespace(code="A1", sha=SHA, base="b" * 40, run="A1-lead")
        with patch.object(milestone, "checkout"), patch.object(milestone, "git") as git, \
                patch("subprocess.run") as run:
            git.return_value = SHA
            with self.assertRaisesRegex(ValueError, "unrelated"):
                milestone.prepare(args)
            run.assert_not_called()
            git.return_value = args.base
            run.side_effect = [None, None, subprocess.CalledProcessError(1, "audit")]
            with self.assertRaises(subprocess.CalledProcessError):
                milestone.prepare(args)
            self.assertEqual(run.call_args.args[0][-1], "hex.audit")
            self.assertTrue(run.call_args.kwargs["check"])

    def test_worker_refuses_inherited_build_overrides(self):
        with tempfile.TemporaryDirectory() as tmp:
            for name in ("MIX_BUILD_ROOT", "MIX_BUILD_PATH"):
                with self.subTest(name=name), patch.dict(os.environ, {name: "/shared"}):
                    with self.assertRaisesRegex(ValueError, "build"):
                        milestone.environment(Path(tmp), "A2-1-123")

    def test_isolated_worker_environment(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {"MIX_DEPS_PATH": "/shared"}):
            a = milestone.environment(Path(tmp), "A2-1-123")
            b = milestone.environment(Path(tmp), "A2-2-456")
            self.assertNotEqual(a["MIX_TEST_PARTITION"], b["MIX_TEST_PARTITION"])
            self.assertEqual(Path(a["MIX_DEPS_PATH"]), Path(tmp) / "deps")
            managed = Path(tmp) / "deps" / "example"
            managed.mkdir(parents=True)
            (managed / ".git").touch()
            env = milestone.environment(Path(tmp), "A2-1-123")
            self.assertEqual(Path(env["MIX_DEPS_PATH"]), Path(tmp) / "_build" / "dispatch_deps")
            (Path(tmp) / "_build").symlink_to(managed)
            with self.assertRaises(ValueError):
                milestone.environment(Path(tmp), "A2-1-123")
