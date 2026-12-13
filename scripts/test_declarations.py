import copy
import json
from pathlib import Path
import unittest

import declarations as d


class DeclarationTest(unittest.TestCase):
    def setUp(self):
        self.base = dict(commands=[], invariants=[], facts=[], values="same", scenarios=[])
        self.model = dict(commands=[["crm.x", "x", "submit", "v1"]],
                          invariants=[["crm.x", "x", "active", "v1"]], facts=[], values="same",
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
        import tempfile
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

        prefix = {"events": [dict(stage="specify", **self.spec), dict(stage="owner"),
                             dict(stage="scenarios", **self.cases)]}
        report = d.digest([prefix, d.digest(self.model)])
        history = {"events": prefix["events"] + [dict(stage="contract_review", report=report)]}

        for failed in ["precommit", "checks", "test", "domain"]:
            def run(_, command, *args, **kwargs):
                if command == failed:
                    raise subprocess.CalledProcessError(1, command)
                if command == "run":
                    model = {**self.model, "facts": ["drift"]} if failed == "domain" else self.model
                    args[-1].write_text(json.dumps(model))

            with patch.object(d, "mix", run), patch.object(d, "run_checks", lambda: run(".", "checks")):
                if failed == "domain":
                    with self.assertRaisesRegex(ValueError, "compiled candidate"):
                        d.executable([history])
                else:
                    with self.assertRaises(subprocess.CalledProcessError) as error:
                        d.executable([history])
                    self.assertEqual(error.exception.cmd, failed)

    def test_verification_contains_formatting_even_on_failure(self):
        from unittest.mock import patch
        import tempfile

        def format_file(root, command, **kwargs):
            self.assertEqual(command, "precommit")
            (root / "mix.exs").write_text("reformatted")

        original = Path("mix.exs").read_bytes()
        with tempfile.TemporaryDirectory() as folder, patch.object(d, "CACHE", Path(folder)), \
                patch.object(d, "mix", format_file), patch.object(d, "link_dependencies"):
            with self.assertRaisesRegex(ValueError, "precommit changed mix.exs"):
                d.verified_precommit()
        self.assertEqual(Path("mix.exs").read_bytes(), original)

    def test_receipt_is_specific_to_attempt_and_approval(self):
        history = {"events": [{"stage": "owner", "human": "v1"}]}
        ticket = d.ticket(history, "authorized")
        for change in [{"stage": "review", "outcome": "fail"}, {"stage": "owner", "human": "v2"}]:
            self.assertNotEqual(ticket, d.ticket({"events": history["events"] + [change]}, "authorized"))

    def test_retry_cannot_seal_with_first_attempt_authorization(self):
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

    def test_api_helper_is_protected(self):
        self.assertIn("test/support/api_case.ex", d.PROTECTED)

    def test_compiled_additions_preserve_scenario_and_domain_dependencies(self):
        before = {**self.base, "facts": ["domain", "scenario", "scenario"]}
        after = {**self.model, "facts": before["facts"] + ["new"]}
        d.coverage(before, after, self.spec, self.cases)
        for missing in ("domain", "scenario"):
            facts = after["facts"].copy()
            facts.remove(missing)
            with self.assertRaisesRegex(ValueError, "existing declaration"):
                d.coverage(before, {**after, "facts": facts}, self.spec, self.cases)

    def test_successive_reviews_cover_shared_files_only_across_reviewed_steps(self):
        from unittest.mock import patch

        def record(base, candidate):
            return {"events": [dict(stage="specify", commands=["add_" + candidate]),
                               dict(stage="owner"), dict(stage="scenarios", sha=base),
                               dict(stage="build", sha=candidate)]}

        first, second = record("a", "b"), record("c", "d")
        def git(command, *args):
            if command == "merge-base":
                return args[0]
            if command == "rev-list":
                return str(ord(args[-1]))
            self.assertEqual(command, "diff")
            return "" if args[1:3] in [("b", "c"), ("d", "e")] else d.CAPABILITIES

        with patch.object(d, "git", git):
            self.assertEqual(d.review_chain([second, first], "e"), [first, second])
            with self.assertRaisesRegex(ValueError, "unreviewed"):
                d.review_chain([first], "e")

    def test_api_requests_follow_the_reviewed_rejection_scenario(self):
        import tempfile
        from unittest.mock import patch

        record = {"events": [dict(stage="specify", **self.spec), dict(stage="owner"),
                             dict(stage="scenarios", **self.cases)]}

        def verify(_, command, *args, env):
            self.assertEqual(command, "test")
            self.assertEqual(json.loads(env["DECLARATION_REFUSALS"]), {"submit": ["active"]})
            Path(env["DECLARATION_RECEIPT"]).touch()

        with tempfile.TemporaryDirectory() as folder, patch.object(d, "mix", verify):
            d.check_requests(record, self.model, Path(folder))
            for scenarios in [[], self.model["scenarios"] * 2]:
                with self.assertRaisesRegex(ValueError, "ambiguous invariant"):
                    d.check_requests(record, {"scenarios": scenarios}, Path(folder))
