import unittest

import benchmark


class BenchmarkTest(unittest.TestCase):
    def setUp(self):
        self.suite = benchmark.load()
        self.rows = [
            {**job["identity"], "accepted": True, "seconds": 100, "costUsd": None,
             "reviews": 1, "interventions": 0, "defects": 0, "design": 4,
             "evidence": "trial report"}
            for job in benchmark.jobs(self.suite)
        ]

    def test_matched_matrix(self):
        self.assertGreaterEqual(len(self.rows), 4)
        self.rows[0].update(accepted=False, reviews=2, seconds=200)
        result = benchmark.report(self.suite, self.rows)
        summary = result[self.rows[0]["variant"]]
        self.assertLess(summary["acceptedPct"], 100)
        self.assertLess(summary["firstPassPct"], 100)
        self.assertIsNone(summary["costPerAcceptedUsd"])
        self.assertGreater(summary["meanSeconds"], 100)

    def test_incomplete_or_duplicate_runs(self):
        for rows in [[], self.rows[:-1], self.rows + self.rows[:1]]:
            with self.assertRaises(ValueError):
                benchmark.report(self.suite, rows)

    def test_invalid_observations(self):
        for key, value in [("base", "a" * 40), ("model", "different"), ("seconds", -1),
                           ("costUsd", float("nan")), ("accepted", 1), ("reviews", False),
                           ("design", 6), ("evidence", "")]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                benchmark.report(self.suite, [{**self.rows[0], key: value}, *self.rows[1:]])

    def test_cost_includes_unsuccessful_trials(self):
        for row in self.rows:
            row.update(costUsd=2, accepted=False)
        self.rows[0]["accepted"] = True
        result = benchmark.report(self.suite, self.rows)
        self.assertEqual(result[self.rows[0]["variant"]]["costPerAcceptedUsd"],
                         len(self.suite["tasks"]) * 2)
