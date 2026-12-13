import copy
import unittest

import declarations as d


class DeclarationTest(unittest.TestCase):
    def setUp(self):
        self.base = dict(commands=[], invariants=[], values="same", scenarios=[])
        self.model = dict(commands=[["crm.x", "x", "submit", "v1"]],
                          invariants=[["crm.x", "x", "active", "v1"]], values="same",
                          scenarios=[["crm.x", "x", "submit", "sent", None, True],
                                     ["crm.x", "x", "submit", "closed", "active", False]])
        self.spec = dict(commands=["submit"], invariants=["active"])
        self.cases = dict(success={"submit": "sent"}, rejected={"active": "closed"})

    def test_compiled_delta_and_coverage(self):
        d.coverage(self.base, self.model, self.spec, self.cases)
        for key, value in [("commands", []), ("invariants", []), ("values", "changed"),
                           ("scenarios", self.model["scenarios"][:1]),
                           ("scenarios", self.model["scenarios"][1:])]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                d.coverage(self.base, {**self.model, key: value}, self.spec, self.cases)
        for case, field, value in [(0, 2, "other"), (0, 5, False), (0, 4, "active"),
                                   (1, 1, "other"), (1, 4, "other")]:
            model = copy.deepcopy(self.model)
            model["scenarios"][case][field] = value
            with self.assertRaises(ValueError):
                d.coverage(self.base, model, self.spec, self.cases)

    def test_mixed_or_hidden_implementation(self):
        for path in ["lib/crm/handler.ex", "lib/crm/contracts/../handler.ex",
                     "test/crm/contracts/x_test.exs", "mix.exs", "scripts/factory.py"]:
            with self.assertRaises(ValueError):
                d.paths({path: "defmodule Handler do end"})

    def test_patch_digest_cannot_be_reused_after_edits(self):
        import json
        import tempfile
        from pathlib import Path
        from unittest.mock import patch

        files = {"lib/crm/domain.ex": "original"}
        key = d.digest(files)
        with tempfile.TemporaryDirectory() as folder, patch.object(d, "CACHE", Path(folder)):
            path = d.CACHE / (key + ".json")
            path.write_text(json.dumps(files))
            self.assertEqual(d.patch({"patch": key}), files)
            path.write_text(json.dumps({"lib/crm/domain.ex": "edited"}))
            with self.assertRaisesRegex(ValueError, "digest mismatch"):
                d.patch({"patch": key})

    def test_failed_checks_cannot_seal_a_candidate(self):
        from unittest.mock import patch
        import subprocess

        for failed in ["precommit", "checks", "test"]:
            def run(_, command, *args, **kwargs):
                if command == failed:
                    raise subprocess.CalledProcessError(1, command)

            with patch.object(d, "mix", run), patch.object(d, "run_checks", lambda: run(".", "checks")):
                with self.assertRaises(subprocess.CalledProcessError):
                    d.executable(self.spec)

    def test_receipt_is_specific_to_attempt_and_approval(self):
        history = {"events": [{"stage": "owner", "human": "v1"}]}
        ticket = d.ticket(history, "authorized")
        for change in [{"stage": "review", "outcome": "fail"}, {"stage": "owner", "human": "v2"}]:
            self.assertNotEqual(ticket, d.ticket({"events": history["events"] + [change]}, "authorized"))

    def test_retry_cannot_seal_with_first_attempt_authorization(self):
        from pathlib import Path
        import tempfile
        from unittest.mock import patch

        base, candidate = "a" * 40, "b" * 40
        events = [dict(stage="specify", commands=["submit"]), dict(stage="owner"),
                  dict(stage="scenarios", sha=base), dict(stage="validate"),
                  dict(stage="contract_review")]
        retry = events + [dict(stage="build", sha=candidate), dict(stage="review", outcome="fail")]
        with tempfile.TemporaryDirectory() as folder, patch.object(d, "CACHE", Path(folder)):
            d.ticket({"events": events}, "authorized").write_text(base)
            with patch.object(d, "git", return_value=candidate), self.assertRaises(FileNotFoundError):
                d.seal({"events": retry}, dict(candidate=candidate, base=base))

    def test_reviewed_content_and_modes_are_exact(self):
        from unittest.mock import patch

        base = "a" * 40
        path = "lib/crm/domain.ex"
        for entry in ["100644 blob edited", "120000 blob symlink", "100755 blob executable"]:
            with patch.object(d, "git", side_effect=[base, path, entry + "\t" + path]):
                with self.assertRaisesRegex(ValueError, "content changed"):
                    d.compare(base, "tree", {path: "reviewed"})

    def test_replaying_a_review_on_another_report_does_not_authorize(self):
        from unittest.mock import patch

        history = {"events": [{"stage": "contract_review", "report": "reviewed"}]}
        with patch.object(d, "declaration", return_value={"report": "changed"}):
            with self.assertRaisesRegex(ValueError, "report drift"):
                d.authorize_patch(history, {"candidate": None})
