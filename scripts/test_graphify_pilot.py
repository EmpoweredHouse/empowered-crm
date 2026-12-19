import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import graphify_pilot as pilot
import milestone_review as review
from test_milestone_review import run

TASKS = {f"GRO-{i}": {"taskType": "backend", "complexity": "medium"} for i in range(1, 5)}
USE = dict(graphifyUsed=True, graphifyQueries=2, graphifyFallbacks=1,
           graphifyRevision="a"*40, graphifyBuildMs=45)


class PilotTest(unittest.TestCase):
    def test_assignment_balanced_and_order_independent(self):
        plan = pilot.assign("B3", TASKS)
        self.assertEqual(plan, pilot.assign("B3", dict(reversed(list(TASKS.items())))))
        self.assertEqual(2, sum(r["graphifyAssigned"] for r in plan.values()))
        with self.assertRaises(ValueError):
            pilot.assign("B3", {"GRO-1": dict(TASKS["GRO-1"], prompt="private")})

    def test_retries_and_shared_runs(self):
        plan = pilot.assign("B3", TASKS)
        issue = next(k for k, v in plan.items() if v["graphifyAssigned"])
        rows = [run(issue=issue, experiment=dict(plan[issue], **USE)),
                run("retry", issue=issue, attempt=2, experiment=plan[issue], tokens=None),
                run("lead", issue=None, stage="lead"), run("legacy", issue="GRO-9")]
        report = review.report(rows)["graphify"]
        self.assertEqual(1, report["unassignedRuns"])
        arm = report["on"]
        self.assertEqual(1, arm["issues"])
        self.assertEqual(1, arm["unknownUse"])
        self.assertEqual(2, arm["queries"])
        self.assertIsNone(arm["tokensPerIssue"])
        self.assertEqual(2, arm["stages"]["review"]["runs"])
        with self.assertRaises(ValueError):
            review.report([rows[0], dict(rows[1], experiment=dict(plan[issue], graphifyAssigned=False))])

    def test_invalid_telemetry(self):
        config = dict(TASKS["GRO-1"], graphifyAssigned=True, **USE)
        for extra in (dict(graphifyAssigned=False), dict(graphifyQueries=True),
                      dict(graphifyFallbacks=-1), dict(graphifyRevision="../bad"),
                      dict(graphifyUsed=False), dict(text="private")):
            with self.assertRaises(ValueError):
                review.validate(run(experiment=dict(config, **extra)))

    def test_cli_frozen_assignment_and_export(self):
        script = Path(__file__).resolve().with_name("milestone-review")
        with tempfile.TemporaryDirectory() as root:
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)

            def cli(action, data):
                return json.loads(subprocess.check_output([str(script), "B3", action],
                                  input=json.dumps(data), text=True, cwd=root, stderr=subprocess.PIPE))

            plan = cli("assign", TASKS)
            self.assertEqual(plan, cli("assign", TASKS))
            with self.assertRaises(subprocess.CalledProcessError):
                cli("assign", {"GRO-1": TASKS["GRO-1"]})
            for issue in plan:
                row = cli("record", run(issue, issue=issue))
                self.assertEqual(plan[issue], row["experiment"])
            export = cli("export", {})
            self.assertEqual(plan, export["assignment"])
            partial = cli("analyze", dict(export, runs=export["runs"][1:]))
            self.assertEqual([export["runs"][0]["issue"]], partial["graphify"]["missingIssues"])
            result = cli("analyze", export)
            self.assertEqual(result, cli("report", {}))
            self.assertEqual(3, result["graphify"]["off"]["tokensPerIssue"]["fresh"])
            self.assertEqual(2, result["graphify"]["on"]["unknownUse"])

    def test_build_uses_only_regular_committed_sources_and_caches_by_revision(self):
        import graphify
        from unittest.mock import patch

        with tempfile.TemporaryDirectory() as root:
            directory = Path(root)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            (directory / "lib").mkdir()
            (directory / "test").mkdir()
            source = directory / "lib/one.ex"
            source.write_text("committed")
            (directory / "test/one.exs").write_text("test")
            (directory / "lib/link.ex").symlink_to(source)
            (directory / "lib/.env").write_text("excluded")
            subprocess.run(["git", "add", "."], cwd=root, check=True)
            tree = subprocess.check_output(["git", "write-tree"], cwd=root, text=True).strip()
            source.write_text("unsaved")
            real_run = subprocess.run

            def fake_run(cmd, **kwargs):
                if cmd[0] == "git":
                    return real_run(cmd, cwd=root, **kwargs)
                self.assertEqual(["update", "."], cmd[-2:])
                work = kwargs["cwd"]
                self.assertEqual("committed", (work / "lib/one.ex").read_text())
                self.assertEqual(["one.ex"], [p.name for p in (work / "lib").iterdir()])
                self.assertTrue((work / "test/one.exs").exists())
                (work / "graphify-out").mkdir()
                (work / "graphify-out/graph.json").write_text('{"nodes":[{}]}')

            cache = directory / "cache"
            with patch.object(graphify.subprocess, "run", side_effect=fake_run) as calls:
                graphify.build(cache, tree)
                graphify.build(cache, tree)
                self.assertEqual(2, calls.call_count)
                self.assertTrue((cache / (tree + ".json")).is_file())

    def test_control_and_incomplete_rows_do_not_hide_exposure(self):
        plan = pilot.assign("B3", TASKS)
        issue = next(k for k, v in plan.items() if not v["graphifyAssigned"])
        with self.assertRaises(ValueError):
            pilot.attach(run(issue=issue, experiment={"graphifyAssigned": True}), plan)
        with self.assertRaises(ValueError):
            review.report([run(issue=issue), run("retry", issue=issue, experiment=plan[issue])])
        self.assertEqual(1, review.report([run()])["graphify"]["unassignedRuns"])

    def test_savings_only_with_known_matched_groups_and_nonzero_baseline(self):
        plan = pilot.assign("B3", TASKS)
        rows = [run(i, issue=i, experiment=c, tokens=dict(fresh=3 if c["graphifyAssigned"] else 4,
                                                         cached=0, output=2)) for i, c in plan.items()]
        def savings():
            return review.report(rows)["graphify"]["observedSavingsPct"]

        self.assertEqual({"backend/medium": dict(fresh=25, cached=None, output=0)}, savings())
        rows[0]["tokens"] = None
        self.assertEqual({}, savings())
        rows[:] = [r for r in rows if r["experiment"]["graphifyAssigned"]]
        self.assertEqual({}, savings())
