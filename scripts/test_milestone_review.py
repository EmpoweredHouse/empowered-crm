import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest

import milestone_review as review


def run(key="one", **changes):
    return dict(dict(runId=key, issue="GRO-1", stage="review", attempt=1,
                     outcome="pass", model="gpt-6.3-astra", effort="medium",
                     startedAt="2026-12-19T10:00:00Z", completedAt="2026-12-19T10:01:00Z",
                     status="completed", tokens=dict(fresh=3, cached=7, output=2)), **changes)


class ReviewTest(unittest.TestCase):
    def test_cli_export_round_trip_and_wrong_milestone(self):
        script = Path(__file__).resolve().with_name("milestone-review")
        with tempfile.TemporaryDirectory() as root:
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)

            def cli(*args, data="", check=True):
                return subprocess.run([str(script), *args], cwd=root, input=data, text=True,
                                      capture_output=True, check=check)

            cli("B3", "record", data=json.dumps(run()))
            export = cli("B3", "export").stdout
            self.assertEqual(cli("B3").stdout, cli("B3", "analyze", data=export).stdout)
            self.assertNotEqual(0, cli("B4", "analyze", data=export, check=False).returncode)
            self.assertNotEqual(0, cli("B4", check=False).returncode)

    def test_default_routes_keep_independent_checks_on_astra(self):
        config = Path(__file__).resolve().parents[1] / ".factory/factory.json"
        workers = json.loads(config.read_text())["workers"]
        for role in ("builder", "reviewer", "playtester", "architect"):
            self.assertEqual("gpt-6.3-astra", workers[role]["model"])
            self.assertEqual("high" if role == "architect" else "medium", workers[role]["effort"])

    def test_repeated_builds_separate_from_review_and_challenge_runs(self):
        rows = [run(str(n) + stage, stage=stage, attempt=n)
                for n in (1, 2, 3) for stage in ("build", "review", "red_team")]
        rows.append(run("another-turn", stage="build", attempt=3))
        total = review.report(rows)["total"]
        self.assertEqual(7, total["retryRuns"])
        self.assertEqual(2, total["repeatBuildAttempts"])

    def test_overlap_failures_and_quota_are_separate(self):
        rows = [run(outcome="fail"), run("two", stage="build", attempt=2, outcome="limit",
                                        tokens=None, status="failed"),
                run("three", issue=None, stage="lead", completedAt="2026-12-19T10:02:00Z")]
        report = review.report(rows)
        self.assertEqual((120, 240), (report["time"]["active"], report["time"]["runSeconds"]))
        issue = report["issues"]["GRO-1"]
        self.assertEqual((2, 1, 1, 1), (issue["runs"], issue["limits"], issue["failedVerdicts"], issue["retryRuns"]))
        self.assertEqual(dict(fresh=3, cached=7, output=2), issue["knownTokens"])
        self.assertEqual(1, report["total"]["unknownUsage"])
        self.assertEqual(6, report["total"]["knownTokens"]["fresh"])
        self.assertEqual(1, report["stages"]["lead"]["runs"])

    def test_idempotent_storage_and_conflict(self):
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "B3"
            review.save(directory, run())
            review.save(directory, run())
            self.assertEqual([run()], review.load(directory))
            with self.assertRaises(ValueError):
                review.save(directory, run(outcome="fail"))
            with self.assertRaises(ValueError):
                review.report([run(), run()])

    def test_reject_bad_metadata_and_private_extra_fields(self):
        for row in [run(notes="private"), run(issue="../B3"), run(attempt=False),
                    run(stage="lead"), run(effort="maybe"), run(startedAt="2026-12-19"),
                    run(tokens=dict(fresh=1, cached=-1, output=0)), run(status="running"),
                    run(completedAt="2026-12-19T09:00:00Z")]:
            with self.subTest(row=row), self.assertRaises(ValueError):
                review.report([row])
        with self.assertRaises(ValueError):
            review.report([])

    def test_local_run_lookup_and_manual_fallback(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "t3.sqlite"
            db = sqlite3.connect(path)
            db.executescript("""
            CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id,run_id);
            CREATE TABLE orchestration_v2_projection_provider_turns (run_attempt_id,payload_json);
            CREATE TABLE orchestration_v2_projection_runs (run_id,requested_at,completed_at,status,payload_json);
            """)
            selection = {"model": "gpt-6.3-astra", "options": [{"id":"reasoningEffort","value":"medium"}]}
            db.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)",
                       ("one", run()["startedAt"], run()["completedAt"], "completed",
                        json.dumps({"modelSelection": selection})))
            db.commit()
            db.close()
            minimal = dict(runId="one", issue="GRO-1", stage="review", attempt=1, outcome="pass")
            self.assertEqual(run(tokens=None), review.observe(minimal, path))
            with self.assertRaises(ValueError):
                review.observe(dict(minimal, runId="absent"), path)
            self.assertEqual(run(), review.observe(run(), path.parent / "missing"))
            self.assertIsNone(review.report([run(tokens=None)])["total"]["knownTokens"])

    def test_t3_only_exact_run_and_complete_turn_counters(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "t3.sqlite"
            with sqlite3.connect(path) as db:
                db.executescript("""
                CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id,run_id);
                CREATE TABLE orchestration_v2_projection_provider_turns (run_attempt_id,payload_json);
                INSERT INTO orchestration_v2_projection_run_attempts VALUES ('a','one'),('b','other');
                INSERT INTO orchestration_v2_projection_provider_turns VALUES ('b','{}');
                """)
                usage = dict(usageStatus="complete", inputTokens=10, cachedInputTokens=7,
                             outputTokens=2, reasoningTokens=1, cacheCreationTokens=2)
                for _ in range(2):
                    db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES ('a', ?)",
                               (json.dumps(dict(turnTokenUsage=usage)),))
            self.assertEqual(dict(fresh=6, cached=14, output=4), review.usage(path, "one"))
            self.assertIsNone(review.usage(path, "other"))
            self.assertIsNone(review.usage(path, "missing"))
            self.assertIsNone(review.usage(path.parent / "absent", "one"))
            with db:
                db.execute("INSERT INTO orchestration_v2_projection_run_attempts VALUES ('c','one')")
            self.assertIsNone(review.usage(path, "one"))
            db.close()
