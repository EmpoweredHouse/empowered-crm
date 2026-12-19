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

    def test_signed_scenario_data(self):
        import subprocess
        import tempfile
        from prove_declaration import PROBE, UNIT

        # Run the real parser once, capturing each independent guard result.
        with tempfile.TemporaryDirectory() as folder:
            source = UNIT.replace("command(:add_probe)", "command(:add_probe, %{n: VALUE})")
            valid = [source.replace("VALUE", value) for value in
                     ("-1", "-9223372036854775808", "0", "[%{count: -2}]")]
            signed = source.replace("VALUE", "-1")
            valid += [signed.replace('probe" do', 'probe", actor: :member do'),
                      signed.replace("expect(:probe_added)", "answers([%{amount: -5}])")]
            invalid = [source.replace("VALUE", value) for value in
                       ("-0", "-9223372036854775809", "-1.0", "-(-1)", "1 - 2", "-(1 + 1)",
                        "-variable", "-foo()", "foo(-1)", "+1", "<<-1>>", "field(:x, -1)")]
            invalid += [UNIT.replace("generated: :uuid", "default: -1"),
                        signed.replace('probe" do', 'probe", actor: -1 do'),
                        signed.replace("n: -1", "-1 => 0"),
                        UNIT.replace('"a member adds a probe"', "-1"),
                        UNIT.replace("expect(:probe_added)", "field(:n, :integer, default: -1)")]
            for index, content in enumerate(valid + invalid):
                path = Path(folder, str(index), PROBE)
                path.parent.mkdir(parents=True)
                path.write_text(content)
            script = """
            [guard | dirs] = System.argv()
            System.argv(["guard"])
            Code.compiler_options(no_warn_undefined: :all)
            Code.require_file(guard)
            for dir <- dirs do
              File.cd!(dir, fn ->
                try do
                  DeclarationModel.guard_source("lib/crm/contracts/probe.ex")
                  IO.puts("accepted")
                rescue
                  RuntimeError -> IO.puts("refused")
                end
              end)
            end
            """
            result = subprocess.check_output(
                ["mise", "exec", "--", "elixir", "-e", script, "--", d.ROOT / "declaration_model.exs",
                 *(Path(folder, str(i)) for i in range(len(valid + invalid)))], text=True)
            self.assertEqual(result.splitlines(), ["accepted"] * len(valid) + ["refused"] * len(invalid))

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
            return {"events": [dict(stage="impact", base=base), dict(stage="specify", commands=["add_" + candidate]),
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
            Path(env["DECLARATION_RECEIPT"]).write_text('["success",["submit"],[]]\n["submit","active"]\n')

        with tempfile.TemporaryDirectory() as folder, patch.object(d, "mix", verify):
            d.check_requests(record, self.model, Path(folder))
            for scenarios in [[], self.model["scenarios"] * 2]:
                with self.assertRaisesRegex(ValueError, "ambiguous invariant"):
                    d.check_requests(record, {"scenarios": scenarios}, Path(folder))

    def test_registration_changes_only_the_two_contract_lists(self):
        path = "lib/crm/contracts/probe.ex"
        files = d.registrations("HEAD", {path: "declaration"})
        self.assertEqual(set(files), {"test/support/api_case.ex", "lib/crm_web/router.ex"})
        for name, content in files.items():
            additions = [line for line in content.splitlines(True) if "Crm.Contracts.Probe" in line]
            self.assertEqual(len(additions), 1)
            self.assertEqual(content.replace(additions[0], ""), Path(name).read_text())
        self.assertEqual(d.registrations("HEAD", {"lib/crm/contracts/companies.ex": "existing"}), {})

    def test_fixture_dependencies_are_protected(self):
        for name in ("test/support/conn_case.ex", "test/support/data_case.ex", "test/test_helper.exs",
                     "config/test.exs", "lib/crm_web/router.ex"):
            self.assertIn(name, d.PROTECTED)

    def test_normal_review_can_follow_a_declaration(self):
        from unittest.mock import patch

        normal = {"flow": "issue", "events": [
            dict(stage="impact", base="b"), dict(stage="specify", outcome="internal"),
            dict(stage="scenarios", sha="c"), dict(stage="contract_review", sha="c", outcome="pass"),
            dict(stage="build", contractBase="c", sha="d")]}
        first = {"flow": "issue", "events": [
            dict(stage="impact", base="a"), dict(stage="specify", mode="declaration", commands=["add"]),
            dict(stage="owner"), dict(stage="scenarios", sha="a"), dict(stage="build", sha="b")]}

        def git(command, *args):
            if command == "merge-base":
                return args[0]
            if command == "rev-list":
                return str(ord(args[-1]))
            self.assertEqual(command, "diff")
            return "" if args[1] == args[2] else "lib/crm/contracts/companies.ex"

        with patch.object(d, "git", git):
            self.assertEqual(d.review_chain([normal, first], "d"), [first, normal])
            with self.assertRaisesRegex(ValueError, "unreviewed"):
                d.review_chain([first], "d")

    def test_normal_review_rejects_mixed_revision_and_protected_drift(self):
        from unittest.mock import patch

        record = {"events": [
            dict(stage="impact", base="a"),
            dict(stage="contract_review", sha="b", outcome="pass"),
            dict(stage="build", contractBase="b", sha="c")]}
        source = "lib/crm/contracts/companies.ex"
        for review, build in [(source + "\n" + d.API, ""), (source, d.FIXTURE),
                              (source, d.ROUTER), (source, source)]:
            with self.subTest(review=review, build=build), patch.object(
                    d, "git", side_effect=["a", review, "existing", "b", build, ""]), self.assertRaises(ValueError):
                d.normal_revision(record)

    def test_no_registration_can_be_supplied_by_the_patch_author(self):
        for path in (d.API, d.ROUTER):
            with self.assertRaisesRegex(ValueError, "only declarations"):
                d.paths({path: "manually edited"})

    def test_registration_is_bound_to_the_review_report(self):
        from unittest.mock import patch

        prefix = {"events": [{"sha": "HEAD", "patch": "digest"}]}
        with patch.object(d, "patch", return_value={"lib/crm/contracts/probe.ex": "source"}):
            report = d.report_digest(prefix, "model")
            with patch.object(d, "registrations", return_value={d.ROUTER: "different registration"}):
                self.assertNotEqual(report, d.report_digest(prefix, "model"))

    def test_router_and_api_helper_must_match_generated_registration_exactly(self):
        from unittest.mock import patch

        for path in (d.API, d.ROUTER):
            with self.subTest(path=path), patch.object(d, "registrations", return_value={path: "list"}), \
                    patch.object(d, "git", side_effect=["base", path, "100644 blob edited\t" + path]), \
                    self.assertRaisesRegex(ValueError, "content changed"):
                d.compare("base", "tree", {})

    def test_factory_replays_both_review_routes_before_integrating(self):
        import io
        from unittest.mock import patch
        import factory
        from prove_declaration import history, milestone

        base, revision, head = ("a" * 40, "b" * 40, "c" * 40)
        with patch.object(d, "patch", return_value={}):
            declaration = history(base, ["command"], dict(mode="declaration", commands=["add"], invariants=[]),
                                  dict(sha=base, patch="d" * 64, success={"add": "ok"}, rejected={}),
                                  "model", revision, 0)
        normal = history(revision, ["query"], dict(commands=[], invariants=[]),
                         dict(sha=head, success={}, rejected={}), "checks", head, 1)
        run = milestone([declaration, normal], head)
        records = run["events"][-1]["records"]
        normal = records[0]
        with patch("sys.argv", ["factory.py", "next"]), patch("sys.stdout", io.StringIO()), \
                patch.object(d, "integrated") as integrate:
            with patch("sys.stdin", io.StringIO(json.dumps(run))):
                factory.main()
            integrate.assert_called_once_with(records, head)
            normal["events"] = [e for e in normal["events"] if e["stage"] != "contract_review"]
            with patch("sys.stdin", io.StringIO(json.dumps(run))), self.assertRaisesRegex(SystemExit, "contract_review"):
                factory.main()
            self.assertEqual(integrate.call_count, 1)

    def test_reviewed_implementation_after_declaration(self):
        from contextlib import chdir
        import subprocess
        import sys
        import tempfile
        from prove_declaration import ordinary, snapshot

        sources = {p: Path(p).read_text() for p in (d.API, d.ROUTER)}
        with tempfile.TemporaryDirectory() as folder, chdir(folder):
            d.git("init", "-q")
            for path, content in sources.items():
                Path(path).parent.mkdir(parents=True, exist_ok=True)
                Path(path).write_text(content)
            base = snapshot()
            contract = Path("lib/crm/contracts/sample.ex")
            contract.parent.mkdir(parents=True)
            contract.write_text("contract")
            revision = snapshot()
            for path, content in d.registrations(base, [str(contract)]).items():
                Path(path).write_text(content)
            build = snapshot()
            router = Path(d.ROUTER)
            marker = '      live "/people", PeopleLive'
            router.write_text(router.read_text().replace(marker, '      live "/directory", PeopleLive\n' + marker))
            page = snapshot()

            records = []
            ordinary(records, page)
            run = records[0]
            evidence = run["events"][-2]["protectedDiff"]
            run["events"] = run["events"][:-2]
            response = subprocess.check_output([sys.executable, "-B", d.ROOT / "factory.py", "next"],
                                               input=json.dumps(run), text=True)
            self.assertEqual(json.loads(response)["protectedDiff"], evidence)

            for start, checkpoint, candidate in [(base, revision, build), (build, build, page)]:
                with self.subTest(candidate=candidate):
                    events = [dict(stage="impact", base=start)]
                    if start != checkpoint:
                        events.append(dict(stage="contract_review", sha=checkpoint, outcome="pass"))
                    events.append(dict(stage="build", contractBase=checkpoint, sha=candidate, session="builder"))
                    review = dict(stage="review", outcome="pass", sha=candidate, session="reviewer",
                                  fixtureReview="inspection", protectedDiff=d.protected_diff(checkpoint, candidate))
                    record = dict(events=events + [review])
                    d.normal_revision(record)
                    for change in [dict(protectedDiff="0" * 64), dict(fixtureReview=""), dict(sha=start),
                                   dict(session="builder"), dict(outcome="fail")]:
                        with self.assertRaises(ValueError):
                            d.normal_revision(dict(events=events + [{**review, **change}]))

            original = router.read_text()
            forbidden = {
                "auth removal": original.replace("plug EhosContract.Auth.Plug", ""),
                "route deletion": original.replace(marker, ""),
                "extra code": original.replace(marker, '      live "/extra", PeopleLive; unsafe()\n' + marker),
            }
            for edit, forbidden_router in forbidden.items():
                with self.subTest(edit=edit):
                    router.write_text(forbidden_router)
                    drift = snapshot()
                    events[-1]["sha"] = drift
                    review.update(sha=drift, protectedDiff=d.protected_diff(build, drift))
                    with self.assertRaisesRegex(ValueError, "page"):
                        d.normal_revision(record)

            events[-1]["sha"] = base
            with self.assertRaisesRegex(ValueError, "unrelated implementation"):
                d.normal_revision(record)

    def test_extract_only_owner(self):
        from prove_declaration import existing, COMPANIES
        source = Path(COMPANIES).read_text()
        for name in ("probe_owner", "verify_owner"):
            self.assertEqual(existing(source, name).count("    command :"), source.count("    command :") + 1)

    def test_incomplete_or_failed_case_cannot_reuse_success(self):
        import subprocess
        import tempfile
        from unittest.mock import patch
        record = {"events": [dict(stage="specify", **self.spec), dict(stage="owner"),
                             dict(stage="scenarios", **self.cases)]}
        complete = '["success",["submit"],[]]\n["submit","active"]\n'
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, d.digest(record)).write_text(complete)
            for data in (None, "", '["success",["submit"],[]]', '["submit","active"]', complete * 2,
                         complete.replace("active", "other"), complete.replace('["submit"]', '[]'), complete):
                def incomplete(*args, env):
                    if data is not None:
                        Path(env["DECLARATION_RECEIPT"]).write_text(data)
                    if data == complete:
                        raise subprocess.CalledProcessError(1, "mix")
                with self.subTest(data=data), patch.object(d, "mix", incomplete), self.assertRaises(
                        subprocess.CalledProcessError if data == complete else ValueError):
                    d.check_requests(record, self.model, Path(folder))

    def test_external_tooling_transition_is_exact(self):
        import os
        import tempfile
        from contextlib import chdir
        from unittest.mock import patch
        from prove_declaration import ordinary, snapshot

        with tempfile.TemporaryDirectory() as folder, chdir(folder):
            root = Path(folder, "repo")
            root.mkdir()
            os.chdir(root)
            d.git("init", "-q")
            Path("anchor").write_text("before")
            first = snapshot()
            for path, status in d.TOOLING.items():
                Path(path).parent.mkdir(parents=True, exist_ok=True)
                if status == "M":
                    Path(path).write_text("before")
            base = snapshot()
            for path in d.TOOLING:
                Path(path).write_text("after")
            candidate = snapshot()
            records = []
            ordinary(records, candidate)
            record = records[0]
            record["issue"] = "GRO-251"
            with patch.object(d, "TOOLING_BASE", base), patch.dict(os.environ, {}, clear=False):
                manifest = d.tooling_manifest(record)
                external = Path(folder, "lead.json")
                os.environ["GRO_251_MANIFEST"] = str(external)
                review, play = record["events"][-2:]
                for event in (review, play):
                    event.update(manifest=d.digest(manifest), fixtureReview="fixture-" + event["stage"],
                                 protectedDiff=manifest["protectedDiff"])
                proof = dict(manifest=manifest, review=review, playtest=play, authorized=True,
                             checks=dict.fromkeys(d.TOOLING_CHECKS, 0))
                external.write_text(json.dumps(proof))
                d.normal_revision(record)
                for key in ("base", "candidate", "ancestry", "allowlist", "changes", "diff", "protectedDiff"):
                    altered = copy.deepcopy(proof)
                    altered["manifest"][key] = "wrong"
                    external.write_text(json.dumps(altered))
                    with self.assertRaises(ValueError):
                        d.normal_revision(record)
                for key, value in [("authorized", False), ("checks", {}), ("checks", dict.fromkeys(d.TOOLING_CHECKS, 1))]:
                    external.write_text(json.dumps({**proof, key: value}))
                    with self.assertRaises(ValueError):
                        d.normal_revision(record)
                for index in (-1, -2):
                    for key, value in [("session", "builder"), ("manifest", ""), ("outcome", "fail"),
                                       ("fixtureReview", ""), ("protectedDiff", ""), ("sha", base)]:
                        event = record["events"][index]
                        old = event[key]
                        event[key] = value
                        external.write_text(json.dumps(proof))
                        with self.assertRaises(ValueError):
                            d.normal_revision(record)
                        event[key] = old
                external.write_text(json.dumps(proof))
                Path(d.FIXTURE).parent.mkdir(parents=True)
                Path(d.FIXTURE).write_text("later declaration fixture")
                later = snapshot()

                def declaration(issue, start, end):
                    return dict(flow="issue", issue=issue, events=[
                        dict(stage="impact", base=start), dict(stage="specify", mode="declaration"),
                        dict(stage="handoff", sha=end)])

                prior = declaration("GRO-252", first, base)
                following = declaration("GRO-239", candidate, later)
                with patch.object(d, "reviewed", side_effect=["prior", "following"]) as reviewed, \
                        patch.object(d, "executable") as executable:
                    d.integrated([following, record, prior], later)
                    self.assertEqual([call.args[0] for call in reviewed.call_args_list], [prior, following])
                    self.assertEqual(reviewed.call_args.args[1], "prior")
                    executable.assert_called_once_with([following, prior], committed=True, expected="following")
                    with self.assertRaisesRegex(ValueError, "unreviewed"):
                        d.integrated([prior, following], later)
                    external.unlink()
                    with self.assertRaisesRegex(ValueError, "external"):
                        d.integrated([prior, record, following], later)
                # A later declaration cannot be concealed in a tooling retry.
                with self.assertRaisesRegex(ValueError, "unexpected tooling change"):
                    d.tooling_changes(candidate, later)
                edit = Path("scripts/factory.py")
                edit.write_text("retry")
                retry = snapshot()
                self.assertEqual(set(d.tooling_changes(later, retry)), {str(edit)})
                edit.chmod(0o755)
                mode = snapshot()
                with self.assertRaisesRegex(ValueError, "unexpected tooling change"):
                    d.tooling_changes(retry, mode)
                Path("other").write_text("unrelated")
                bad = snapshot()
                with self.assertRaisesRegex(ValueError, "unexpected tooling change"):
                    d.tooling_changes(mode, bad)
                Path("other").unlink()
                record["events"][2]["sha"] = snapshot()
                with self.assertRaisesRegex(ValueError, "wrong parent"):
                    d.tooling_manifest(record)

    def signed_history(self):
        import os
        import tempfile
        from contextlib import chdir
        from unittest.mock import patch
        from prove_declaration import ordinary, snapshot

        folder = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ))
        root = Path(folder, "repo")
        root.mkdir()
        self.enterContext(chdir(root))
        d.git("init", "-q")
        Path("anchor").write_text("before")
        Path("mix.lock").write_text("old")
        layout = Path("lib/crm_web/components/layouts.ex")
        layout.parent.mkdir(parents=True)
        layout.write_text("before")
        first = snapshot()
        for path, status in (d.TOOLING | d.SIGNED_TOOLING).items():
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            if status == "M":
                Path(path).write_text("base")
        base = snapshot()

        def transition(issue, inventory):
            for path in inventory:
                Path(path).write_text(issue)
            records = []
            ordinary(records, snapshot())
            record = records[0]
            record["issue"] = issue
            manifest = d.tooling_manifest(record)
            review, play = record["events"][-2:]
            for event in (review, play):
                event.update(manifest=d.digest(manifest), fixtureReview="fixture-" + event["stage"],
                             protectedDiff=manifest["protectedDiff"])
            proof = dict(manifest=manifest, review=review, playtest=play, authorized=True,
                         checks=dict.fromkeys(d.TOOLING_CHECKS, 0))
            if issue in ("GRO-274", "GRO-275"):
                proof["checks"].update(locked=0, audit=0)
            external = Path(folder, issue + ".json")
            external.write_text(json.dumps(proof))
            os.environ[issue.replace("-", "_") + "_MANIFEST"] = str(external)
            return record, external

        def declaration(issue, start, end):
            return dict(flow="issue", issue=issue, events=[
                dict(stage="impact", base=start), dict(stage="specify", mode="declaration"),
                dict(stage="handoff", sha=end)])

        prior = declaration("GRO-252", first, base)
        self.enterContext(patch.object(d, "TOOLING_BASE", base))
        original, historical = transition("GRO-251", d.TOOLING)
        Path(d.FIXTURE).parent.mkdir(parents=True)
        Path(d.FIXTURE).write_text("another declaration")
        middle = snapshot()
        between = declaration("GRO-72", original["events"][-1]["sha"], middle)
        tree = d.git("rev-parse", middle + "^{tree}")
        self.enterContext(patch.object(d, "SIGNED_BASE", middle))
        self.enterContext(patch.object(d, "SIGNED_TREE", tree))
        signed, external = transition("GRO-268", d.SIGNED_TOOLING)
        candidate = signed["events"][-1]["sha"]
        Path(d.FIXTURE).write_text("later declaration")
        later = snapshot()
        following = declaration("GRO-71", candidate, later)
        records = [following, original, between, signed, prior]
        return records, later, external, historical, transition, declaration

    def test_signed_transition_keeps_both_freezes_and_later_reviews(self):
        from unittest.mock import patch
        from prove_declaration import snapshot

        records, later, external, historical, _, _ = self.signed_history()
        following, original, between, signed, prior = records
        with patch.object(d, "reviewed", side_effect=["first", "middle", "last"]) as reviewed, \
                patch.object(d, "executable") as executable:
            d.integrated(records, later)
            self.assertEqual([call.args[:2] for call in reviewed.call_args_list],
                             [(prior, None), (between, "first"), (following, "middle")])
            executable.assert_called_once_with([following, between, prior], committed=True, expected="last")
        for missing in (original, between, signed):
            with self.assertRaises(ValueError):
                d.integrated([r for r in records if r != missing], later)
        for extra in (original, signed):
            with self.assertRaises(ValueError):
                d.integrated(records + [extra], later)
        proof = json.loads(external.read_text())
        external.unlink()
        with self.assertRaisesRegex(ValueError, "external"):
            d.normal_revision(signed)
        for bad in (json.loads(historical.read_text()),
                    {**proof, "checks": {**proof["checks"], "trustedNext": False}},
                    {**proof, "manifest": {**proof["manifest"], "changes": {}}},
                    {**proof, "review": proof["playtest"]}):
            external.write_text(json.dumps(bad))
            with self.assertRaises(ValueError):
                d.normal_revision(signed)
        external.write_text(json.dumps(proof))
        for path in ("scripts/factory.py", "scripts/declaration_model.exs"):
            edit = Path(path)
            saved = edit.read_text()
            edit.write_text("hidden change")
            drift = snapshot()
            with self.assertRaisesRegex(ValueError, "outside verified"):
                d.integrated(records, drift)
            edit.write_text(saved)
            with self.assertRaisesRegex(ValueError, "outside verified"):
                d.integrated(records, snapshot())

    def ordinary_revision(self, records, issue):
        from prove_declaration import snapshot

        base = d.git("rev-parse", "HEAD")
        domain = Path("lib/crm/domain.ex")
        domain.parent.mkdir(parents=True, exist_ok=True)
        domain.write_text(issue)
        revision = snapshot()
        records.append(dict(flow="issue", issue=issue, events=[
            dict(stage="impact", base=base), dict(stage="contract_review", outcome="pass", sha=revision),
            dict(stage="build", contractBase=revision, sha=revision), dict(stage="handoff", sha=revision)]))
        return revision

    def dependency_history(self, ordinary=False):
        from unittest.mock import patch

        records, base, _, _, transition, declaration = self.signed_history()
        if ordinary:
            base = self.ordinary_revision(records, "GRO-83")
        self.enterContext(patch.object(d, "DEPENDENCY_BASE", base))
        self.enterContext(patch.object(d, "DEPENDENCY_TREE", d.git("rev-parse", base + "^{tree}")))
        Path("payload").write_text("GRO-274")
        target = d.git("hash-object", "payload")
        Path("payload").unlink()
        pins = {path: (d.git("rev-parse", base + ":" + path), target) for path in d.DEPENDENCY_BLOBS}
        self.enterContext(patch.object(d, "DEPENDENCY_BLOBS", pins))
        self.transition = transition
        record, proof = transition("GRO-274", d.DEPENDENCY)
        return records, record, proof, declaration

    def test_dependency_history_requires_all_reviews_and_freezes_the_merge(self):
        from unittest.mock import patch
        from prove_declaration import snapshot

        earlier, repair, _, declaration = self.dependency_history()
        old = self.historical_workspace()
        child = d.git("rev-parse", "HEAD")
        merge = d.git("commit-tree", "HEAD^{tree}", "-p", d.DEPENDENCY_BASE, "-p", child, "-m", "integrate")
        d.dependency_integration(child, child)
        unrelated = d.git("commit-tree", "HEAD^{tree}", "-p", d.DEPENDENCY_BASE, "-m", "other child")
        wrong = d.git("commit-tree", "HEAD^{tree}", "-p", unrelated, "-p", child, "-m", "wrong base")
        with self.assertRaisesRegex(ValueError, "integration"):
            d.dependency_integration(child, wrong)
        Path("anchor").write_text("extra merge edit")
        d.git("add", "anchor")
        altered = d.git("commit-tree", d.git("write-tree"), "-p", d.DEPENDENCY_BASE, "-p", child, "-m", "altered")
        with self.assertRaisesRegex(ValueError, "integration"):
            d.dependency_integration(child, altered)
        d.git("reset", "--hard", merge)
        Path("lib/crm_web/components/layouts.ex").write_text("later UI work")
        Path(d.FIXTURE).write_text("next declaration")
        head = snapshot()
        following = declaration("GRO-81", merge, head)
        records = [following, repair, *earlier]
        with patch.object(d, "reviewed", side_effect=["first", "middle", "last", "next"]) as reviewed, \
                patch.object(d, "executable") as executable:
            d.integrated(records, head)
            self.assertEqual(reviewed.call_args.args[:2], (following, "last"))
            self.assertEqual([call.kwargs["historical"] for call in reviewed.call_args_list],
                             [old, old, old, None])
            executable.assert_called_once_with([following, earlier[0], earlier[2], earlier[4]],
                                               committed=True, expected="next")
        with self.assertRaises(ValueError):
            d.integrated([repair, earlier[1], earlier[3]], head)
        for record in (repair, earlier[1], earlier[3]):
            with self.assertRaises(ValueError):
                d.integrated([r for r in records if r != record], head)
            with self.assertRaises(ValueError):
                d.integrated(records + [record], head)
        for stage in ("decision", "specify"):
            invalid = copy.deepcopy(repair)
            invalid["events"].append(dict(stage=stage, mode="declaration", sha=child))
            with self.assertRaises(ValueError):
                d.integrated([invalid, *earlier], head)
        for path in ("mix.lock", "scripts/factory.py", "scripts/declaration_model.exs",
                     "docs/milestone-dispatch/declarations.md"):
            original = Path(path).read_text()
            Path(path).write_text("drift")
            drift = snapshot()
            with self.assertRaises(ValueError):
                d.integrated(records, drift)
            Path(path).write_text(original)
            restored = snapshot()
            with self.assertRaises(ValueError):
                d.integrated(records, restored)
            side = d.git("commit-tree", head + "^{tree}", "-p", head, "-p", restored, "-m", "side")
            d.git("reset", "--hard", side)
            with self.assertRaises(ValueError):
                d.integrated(records, side)
            d.git("reset", "--hard", head)

    def test_dependency_manifest_binds_lock_inventory_and_independent_results(self):
        _, record, external, _ = self.dependency_history()
        self.assertEqual(set(d.DEPENDENCY_BLOBS), {
            "mix.lock", "scripts/prove_declaration.py", "lib/crm_web/components/layouts.ex"})
        self.assertEqual(len(d.DEPENDENCY), 6)
        self.check_manifest(record, external, d.DEPENDENCY_BASE, "DEPENDENCY_TREE", d.DEPENDENCY_BLOBS)

    def postgrex_history(self):
        from unittest.mock import patch
        from prove_declaration import snapshot

        earlier, repair, _, declaration = self.dependency_history(ordinary=True)
        start = self.ordinary_revision(earlier, "GRO-84")
        Path(d.FIXTURE).write_text("between repairs")
        base = snapshot()
        self.enterContext(patch.object(d, "POSTGREX_BASE", base))
        self.enterContext(patch.object(d, "POSTGREX_TREE", d.git("rev-parse", base + "^{tree}")))
        Path("payload").write_text("GRO-275")
        target = d.git("hash-object", "payload")
        Path("payload").unlink()
        pins = {"mix.lock": (d.git("rev-parse", base + ":mix.lock"), target)}
        self.enterContext(patch.object(d, "POSTGREX_BLOBS", pins))
        update, external = self.transition("GRO-275", d.POSTGREX)
        return [update, declaration("GRO-81", start, base), repair, *earlier], external, declaration

    def test_postgrex_manifest(self):
        records, external, _ = self.postgrex_history()
        self.assertEqual(d.POSTGREX, dict.fromkeys(("mix.lock", "scripts/declarations.py",
                         "scripts/test_declarations.py", "docs/milestone-dispatch/declarations.md"), "M"))
        self.check_manifest(records[0], external, d.POSTGREX_BASE, "POSTGREX_TREE", d.POSTGREX_BLOBS)

    def check_manifest(self, record, external, base, tree_name, pins):
        import os
        from unittest.mock import patch

        key = record["issue"].replace("-", "_") + "_MANIFEST"
        local = Path("local.json").absolute()
        local.write_bytes(external.read_bytes())
        with patch.dict(os.environ, {key: str(local)}), self.assertRaises(ValueError):
            d.normal_revision(record)
        local.unlink()
        for field in ("flow", "milestone"):
            with self.assertRaises(ValueError):
                d.normal_revision({**record, field: "other"})
        proof = json.loads(external.read_text())
        d.normal_revision(record)
        handoff = copy.deepcopy(record)
        handoff["events"].append(dict(stage="handoff", outcome="pass", sha=d.git("rev-parse", "HEAD")))
        d.normal_revision(handoff)
        handoff["events"][-1]["outcome"] = "fail"
        with self.assertRaises(ValueError):
            d.normal_revision(handoff)
        external.unlink()
        with self.assertRaises(ValueError):
            d.normal_revision(record)
        for invalid in ({**proof, "authorized": False}, {**proof, "checks": {**proof["checks"], "extra": 0}},
                        {**proof, "review": proof["playtest"]},
                        json.loads((external.parent / "GRO-268.json").read_text()),
                        {**proof, "authorized": 1}, {**proof, "manifest": {**proof["manifest"], "diff": ""}},
                        {**proof, "checks": dict.fromkeys(d.TOOLING_CHECKS, 0)}):
            external.write_text(json.dumps(invalid))
            with self.assertRaises(ValueError):
                d.normal_revision(record)
        for check in proof["checks"]:
            for result in (1, False):
                external.write_text(json.dumps({**proof, "checks": {**proof["checks"], check: result}}))
                with self.assertRaises(ValueError):
                    d.normal_revision(record)
        for index, key, value in ((3, "session", "builder"), (4, "session", "review"),
                                  (3, "sha", base), (4, "outcome", "fail"), (3, "manifest", "other"),
                                  (4, "protectedDiff", ""), (3, "fixtureReview", "")):
            bad = copy.deepcopy(record)
            event = bad["events"][index]
            event[key] = value
            external.write_text(json.dumps({**proof, event["stage"]: event}))
            with self.assertRaises(ValueError):
                d.normal_revision(bad)
        for index, key, value in ((1, "changes", ["query"]), (1, "base", d.SIGNED_BASE),
                                  (2, "contractBase", d.SIGNED_BASE)):
            bad = copy.deepcopy(record)
            bad["events"][index][key] = value
            with self.assertRaises(ValueError):
                d.tooling_manifest(bad)
        with patch.object(d, tree_name, "wrong"):
            with self.assertRaises(ValueError):
                d.tooling_manifest(record)
        retry = copy.deepcopy(record)
        retry["events"].insert(3, retry["events"][2])
        with self.assertRaises(ValueError):
            d.tooling_manifest(retry)

        child = d.git("rev-parse", "HEAD")

        def reject(*parents):
            sha = d.git("commit-tree", d.git("write-tree"), *parents, "-m", "invalid")
            bad = copy.deepcopy(record)
            for event in bad["events"][2:]:
                event["sha"] = sha
            with self.assertRaises(ValueError):
                d.tooling_manifest(bad)
            d.git("reset", "--hard", child)

        reject("-p", child)
        reject("-p", base, "-p", child)
        for path in pins:
            Path(path).write_text(record["issue"] + " with unrelated edit")
            d.git("add", path)
            reject("-p", base)
            d.git("restore", "--source", base, "--staged", "--", path)
            reject("-p", base)
        for value in ("other version", "other checksum", record["issue"] + "\nsecond package", record["issue"] + " "):
            Path("mix.lock").write_text(value)
            d.git("add", "mix.lock")
            reject("-p", base)
        d.git("restore", "--source", base, "--staged", "--", "mix.lock")
        reject("-p", base)
        d.git("update-index", "--chmod=+x", "mix.lock")
        reject("-p", base)
        Path("mix.lock").unlink()
        Path("mix.lock").symlink_to("anchor")
        d.git("add", "mix.lock")
        reject("-p", base)
        d.git("mv", "mix.lock", "renamed")
        reject("-p", base)
        Path("extra").write_text("unexpected")
        d.git("add", "extra")
        reject("-p", base)

        d.git("rm", "-q", "mix.lock")
        reject("-p", base)
        d.git("restore", "--source", base, "--staged", "--", *(
            path for path in proof["manifest"]["allowlist"] if path != "mix.lock"))
        reject("-p", base)

    def test_reverted_lock_drift_in_an_ordinary_gap(self):
        from prove_declaration import snapshot

        records, base, *_ = self.signed_history()
        Path("mix.lock").write_text("unreviewed")
        with self.assertRaises(ValueError):
            d.implementation_changes(base, snapshot(), {})
        Path("mix.lock").write_text("old")
        with self.assertRaisesRegex(ValueError, "lock"):
            d.integrated(records, snapshot())

    def historical_workspace(self, second=False, current=False):
        import os

        root = Path.cwd().parent / ("middle" if second else "old")
        if current:
            root = Path.cwd()
            Path(".git/info/exclude").write_text("/deps/\n/_build/\n")
            os.environ["MIX_DEPS_PATH"] = str(root / "deps")
        else:
            root.mkdir()
        for name, version in (("phoenix_live_view", "1.2.17" if second or current else "1.2.16"),
                              ("postgrex", "0.23.1" if current else "0.22.4")):
            source = root / "deps" / name / "mix.exs"
            app = root / "_build/dev/lib" / name / "ebin" / (name + ".app")
            source.parent.mkdir(parents=True)
            app.parent.mkdir(parents=True)
            source.write_text(f'@version "{version}"')
            app.write_text(f'{{application,{name},[{{vsn,"{version}"}}]}}.')
        if current:
            return root
        (root / "mix.lock").write_text("GRO-274" if second else "old")
        os.environ["GRO_275_HISTORICAL_ROOT" if second else "GRO_274_HISTORICAL_ROOT"] = str(root)
        return root

    def test_historical_root_must_match_the_old_lock_sources_and_build(self):
        import os

        self.dependency_history()
        current = Path("deps").resolve()
        os.environ.pop("GRO_274_HISTORICAL_ROOT", None)
        with self.assertRaises(ValueError):
            d.historical_root(current)
        root = self.historical_workspace()
        self.assertEqual(d.historical_root(current), root)
        with self.assertRaises(ValueError):
            d.historical_root(root / "deps")
        for path in ("mix.lock", "deps/phoenix_live_view/mix.exs",
                     "_build/dev/lib/phoenix_live_view/ebin/phoenix_live_view.app"):
            file = root / path
            original = file.read_text()
            file.write_text("1.2.17")
            with self.assertRaises(ValueError):
                d.historical_root(current)
            file.unlink()
            with self.assertRaises(ValueError):
                d.historical_root(current)
            file.write_text(original)

    def test_postgrex_chain_and_intervals(self):
        import os
        from unittest.mock import patch
        from prove_declaration import snapshot

        records, _, declaration = self.postgrex_history()
        update, between, repair = records[:3]
        child = d.git("rev-parse", "HEAD")
        old, middle = self.historical_workspace(), self.historical_workspace(True)
        self.historical_workspace(current=True)
        compile_model = self.enterContext(patch.object(d, "isolated", return_value="model"))
        execute = self.enterContext(patch.object(d, "executable"))
        review = self.enterContext(patch.object(d, "reviewed", return_value="model"))
        d.integrated(records, child)
        self.assertEqual([call.kwargs["historical"] for call in review.call_args_list], [old] * 3 + [middle])
        execute.assert_called_once_with([r for r in records if d.opted_in(r)], committed=True, expected="model")
        execute.reset_mock()
        for missing in (update, repair, records[4], records[6]):
            with self.assertRaises(ValueError):
                d.integrated([r for r in records if r != missing], child)
            with self.assertRaises(ValueError):
                d.integrated(records + [missing], child)
        for stage in ("decision", "specify"):
            invalid = copy.deepcopy(update)
            invalid["events"].append(dict(stage=stage, mode="declaration", sha=child))
            with self.assertRaises(ValueError):
                d.integrated([invalid, *records[1:]], child)
        for root in ("", str(old), "middle", str(Path.cwd())):
            with patch.dict(os.environ, GRO_275_HISTORICAL_ROOT=root), self.assertRaises(ValueError):
                d.integrated(records, child)
        with patch.dict(os.environ, MIX_DEPS_PATH=str(middle / "deps")), self.assertRaises(ValueError):
            d.integrated(records, child)
        with patch.dict(os.environ, GRO_274_HISTORICAL_ROOT=str(middle),
                        GRO_275_HISTORICAL_ROOT=str(old)), self.assertRaises(ValueError):
            d.integrated(records, child)
        for name in ("postgrex", "phoenix_live_view"):
            for path in (middle / "deps" / name / "mix.exs",
                         middle / "_build/dev/lib" / name / "ebin" / (name + ".app")):
                saved = path.read_text()
                path.write_text("stale")
                with self.assertRaises(ValueError):
                    d.historical_root(Path("deps").resolve(), "GRO-275")
                path.unlink()
                path.symlink_to(old / path.relative_to(middle))
                with self.assertRaises(ValueError):
                    d.historical_root(Path("deps").resolve(), "GRO-275")
                path.unlink()
                path.write_text(saved)
        with self.assertRaises(ValueError):
            d.check_interval(d.DEPENDENCY_BASE, between["events"][0]["base"], d.POSTGREX_BASE,
                             d.DEPENDENCY_BLOBS["mix.lock"][0])
        with self.assertRaises(ValueError):
            d.check_interval(child, child, child, d.POSTGREX_BLOBS["mix.lock"][0])
        with self.assertRaises(ValueError):
            d.replay_revisions([update, repair], {}, d.DEPENDENCY_BASE, child, repair, update)
        for tree, first, second in (("HEAD^{tree}", child, d.POSTGREX_BASE),
                                    (d.POSTGREX_BASE + "^{tree}", d.POSTGREX_BASE, child)):
            wrong = d.git("commit-tree", tree, "-p", first, "-p", second, "-m", "wrong")
            with self.assertRaises(ValueError):
                d.dependency_integration(child, wrong)
        execute.assert_not_called()
        merge = d.git("commit-tree", "HEAD^{tree}", "-p", d.POSTGREX_BASE, "-p", child, "-m", "land")
        d.git("reset", "--hard", merge)
        Path(d.LAYOUT).write_text("UI")
        Path(d.FIXTURE).write_text("after")
        head = snapshot()
        d.integrated([declaration("GRO-82", merge, head), *records], head)
        self.assertIsNone(review.call_args.kwargs["historical"])
        execute.assert_called_once()
        last = [declaration("GRO-82", merge, head), *records]
        end = self.ordinary_revision(last, "GRO-85")
        compile_model.reset_mock()
        d.integrated(last, end)
        self.assertEqual([call.kwargs["historical"] for call in compile_model.call_args_list],
                         [old, middle, None])

    def test_reverted_edits_in_each_dependency_interval(self):
        records, _, _ = self.postgrex_history()
        child = d.git("rev-parse", "HEAD")
        for start, path in ((d.DEPENDENCY_BASE, "mix.lock"), (records[2]["events"][-1]["sha"], "scripts/factory.py"),
                            (child, "mix.lock")):
            d.git("read-tree", start)
            d.git("update-index", "--chmod=+x", path)
            drift = d.git("commit-tree", d.git("write-tree"), "-p", start, "-m", "mode")
            restored = d.git("commit-tree", start + "^{tree}", "-p", drift, "-m", "restore")
            side = d.git("commit-tree", start + "^{tree}", "-p", start, "-p", restored, "-m", "side")
            for end in (restored, side):
                with self.assertRaises(ValueError):
                    d.frozen_paths(start, end, [path])

    def test_existing_command_evidence_is_separate_from_legacy_digests(self):
        self.assertEqual(d.model_digest({**self.model, "taskReview": {"frozen": "x"}}), d.digest(self.model))
        spec = dict(mode="existing_command", commands=[], changedCommands=["create_task", "edit_task"])
        cases = dict(success={name: "good " + name for name in spec["changedCommands"]},
                     rejected={name: {"valid_task_deadline": "bad " + name} for name in spec["changedCommands"]})
        before = {"taskReview": {"frozen": "same", "additions": []}}
        after = {"taskReview": {"frozen": "same", "additions": [
            [cmd, title + cmd, refusal, not refusal]
            for cmd in spec["changedCommands"] for title, refusal in
            [("good ", None), ("bad ", "valid_task_deadline")]]}}
        d.coverage(before, after, spec, cases)
        for field, value in (("frozen", "altered"), ("additions", []),
                             ("additions", after["taskReview"]["additions"] * 2)):
            with self.assertRaises(ValueError):
                d.coverage(before, {"taskReview": dict(after["taskReview"], **{field: value})}, spec, cases)
        for i, value in enumerate(["edit_task", "other", "other", False]):
            changed = copy.deepcopy(after)
            changed["taskReview"]["additions"][0][i] = value
            with self.assertRaises(ValueError):
                d.coverage(before, changed, spec, cases)

    def test_b2_transition_preserves_the_original_declaration_and_freezes_tooling(self):
        import os
        import tempfile
        from contextlib import chdir
        from unittest.mock import patch
        from prove_declaration import ordinary, snapshot

        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        repo = folder / "repo"
        repo.mkdir()
        self.enterContext(chdir(repo))
        d.git("init", "-q")
        self.assertEqual(len(d.TASK_TOOLING), 11)
        for path in d.TASK_TOOLING:
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            Path(path).write_text("old")
        first = snapshot()
        Path(d.FIXTURE).write_text("views")
        base = snapshot()
        for path in d.TASK_TOOLING:
            Path(path).write_text("new")
        child = snapshot()
        for key, value in dict(TASK_BASE=base, TASK_TREE=d.git("rev-parse", base + "^{tree}"),
                               VIEWS_CANDIDATE=base, VIEWS_BASE=first,
                               TASK_BLOBS={d.FIXTURE: (d.git("rev-parse", base + ":" + d.FIXTURE),
                                                       d.git("rev-parse", child + ":" + d.FIXTURE))}).items():
            self.enterContext(patch.object(d, key, value))
        prior = dict(flow="issue", milestone="B2", issue="GRO-279", events=[
            dict(stage="impact", base=first), dict(stage="specify", mode="declaration"),
            dict(stage="contract_review", report="3a0ae7d3cd5dba27eea1e98653bd99ac1d89edf894f1e12a0d25a3a9bc8a4112"),
            dict(stage="build", sha=base), dict(stage="handoff", sha=base)])
        records = [prior]
        ordinary(records, child)
        transition = records[-1]
        transition.update(issue="GRO-281", milestone="B2", branch="milestone/b2")
        manifest = d.tooling_manifest(transition)
        self.assertEqual(manifest["milestone"], "B2")
        for event in transition["events"][-2:]:
            event.update(manifest=d.digest(manifest), protectedDiff=manifest["protectedDiff"],
                         fixtureReview="reviewed " + event["stage"])
        external = folder / "manifest.json"
        proof = dict(manifest=manifest, checks=dict.fromkeys(d.TOOLING_CHECKS, 0), authorized=True,
                     review=transition["events"][-2], playtest=transition["events"][-1])
        self.enterContext(patch.dict(os.environ, GRO_281_MANIFEST=str(external)))
        review = self.enterContext(patch.object(d, "reviewed", return_value="views"))
        execute = self.enterContext(patch.object(d, "executable"))
        with self.assertRaisesRegex(ValueError, "external"):
            d.integrated(records, child)
        for bad in (dict(authorized=False), dict(checks={}), dict(checks=dict.fromkeys(d.TOOLING_CHECKS, False)),
                    dict(manifest={**manifest, "diff": "bad"}), dict(playtest=proof["review"])):
            external.write_text(json.dumps({**proof, **bad}))
            with self.assertRaises(ValueError):
                d.integrated(records, child)
        external.write_text(json.dumps(proof))
        for invalid in ([prior], [transition], records + [transition], [{**prior, "issue": "GRO-1"}, transition]):
            with self.assertRaises(ValueError):
                d.integrated(invalid, child)
        stale = copy.deepcopy(prior)
        stale["events"][2]["report"] = "stale"
        with self.assertRaises(ValueError):
            d.integrated([stale, transition], child)
        with patch.object(d, "TASK_BLOBS", {d.FIXTURE: ("wrong", "wrong")}), self.assertRaises(ValueError):
            d.integrated(records, child)
        execute.assert_not_called()
        d.integrated(records, child)
        self.assertIs(review.call_args.args[0], prior)
        execute.assert_called_once_with([prior], committed=True, expected="views")
        merge = d.git("commit-tree", "HEAD^{tree}", "-p", base, "-p", child, "-m", "land")
        d.git("reset", "--hard", merge)
        d.integrated(records, merge)
        for path in ("scripts/contract_gate.py", "docs/milestone-dispatch.md", d.FIXTURE):
            Path(path).write_text("drift")
            snapshot()
            Path(path).write_text("new")
            restored = snapshot()
            side = d.git("commit-tree", "HEAD^{tree}", "-p", merge, "-p", restored, "-m", "side")
            for end in (restored, side):
                d.git("reset", "--hard", end)
                with self.assertRaises(ValueError):
                    d.integrated(records, end)
            d.git("reset", "--hard", merge)

    def test_task_normalization_only_removes_the_reviewed_delta(self):
        import subprocess

        script = """
        [guard] = System.argv()
        System.argv(["guard"])
        Code.compiler_options(no_warn_undefined: :all)
        Code.require_file(guard)
        field = %{name: :due_at, type: :timestamp, optional: true}
        kind = %{field | name: :due_kind, type: {:enum, [:calendar_day, :instant]}}
        rule = %{name: :valid_task_deadline, label: "Valid deadline"}
        unit = %{lifecycle: :active, invariants: []}
        cmd = %{name: :edit_task, by: [:member, :workflow], fields: [field], rejects: [:active]}
        event = %{name: :edited, fields: [field], schema_version: 1}
        row = %{name: :tasks, fields: [field]}
        prior = %{trigger: %{kind: :command, name: :edit_task, data: %{title: "old"}}}
        base = %{module: Crm.Contracts.Tasks, units: [unit], commands: [cmd], grants: [:member],
                 events: [event], read_models: [row], scenarios: [prior], queries: [:tasks]}
        changed = %{cmd | fields: [field, kind], rejects: [:active, rule.name]}
        proposal = %{base | units: [%{unit | invariants: [rule]}], commands: [changed],
                     events: [%{event | fields: [field, kind]}], read_models: [%{row | fields: [field, kind]}]}
        frozen = DeclarationModel.task_review([base], "before").frozen
        ^frozen = DeclarationModel.task_review([proposal], "after").frozen
        for bad <- [
          %{proposal | grants: []}, %{proposal | queries: []}, %{proposal | scenarios: []},
          put_in(proposal, [:scenarios, Access.at(0), :trigger, :data, :title], "edited"),
          put_in(proposal, [:units, Access.at(0), :lifecycle], :deleted),
          put_in(proposal, [:commands, Access.at(0), :by], [:member]),
          put_in(proposal, [:commands, Access.at(0), :rejects], [rule.name]),
          put_in(proposal, [:events, Access.at(0), :schema_version], 2),
          put_in(proposal, [:events, Access.at(0), :fields], [%{field | type: :string}, kind]),
          put_in(proposal, [:read_models, Access.at(0), :fields], [field, kind, field])
        ] do
          true = DeclarationModel.task_review([bad], "after").frozen != frozen
        end
        for key <- [:commands, :events, :read_models],
            fields <- [[field], [field, kind, kind], [field, %{kind | optional: false}],
                       [field, %{kind | type: :string}]] do
          bad = put_in(proposal, [key, Access.at(0), :fields], fields)
          try do
            DeclarationModel.task_review([bad], "after")
            raise "unexpected field accepted"
          rescue
            MatchError -> :ok
          end
        end
        """
        subprocess.run(["mise", "exec", "--", "elixir", "-e", script, "--",
                        d.ROOT / "declaration_model.exs"], check=True)

    def test_task_replay_requires_both_refusals_and_history(self):
        import tempfile
        from unittest.mock import patch
        from contract_gate import TASK_RULE, task_pairs
        from prove_declaration import TASK_CASES

        commands = list(TASK_CASES["success"])
        spec = dict(stage="specify", mode="existing_command", commands=[], changedCommands=commands)
        record = {"events": [spec, dict(stage="owner"), dict(stage="scenarios", **TASK_CASES)]}
        compiled = {"scenarios": [["crm.tasks", "task", *row] for row in task_pairs(TASK_CASES)]}
        complete = [["success", commands, []], ["history", "crm.tasks"], *[[c, TASK_RULE] for c in commands]]

        def run(*args, env):
            self.assertEqual(json.loads(env["DECLARATION_COMMANDS"]), commands)
            self.assertEqual(json.loads(env["DECLARATION_REFUSALS"]), dict.fromkeys(commands, [TASK_RULE]))
            self.assertEqual(env["DECLARATION_TASKS"], "true")
            Path(env["DECLARATION_RECEIPT"]).write_text("\n".join(map(json.dumps, entries)))

        with tempfile.TemporaryDirectory() as folder, patch.object(d, "mix", run):
            entries = complete
            d.check_requests(record, compiled, folder)
            for i in range(len(complete)):
                entries = complete[:i] + complete[i + 1:]
                with self.assertRaisesRegex(ValueError, "missing or duplicate"):
                    d.check_requests(record, compiled, folder)
            with self.assertRaisesRegex(ValueError, "task scenario drift"):
                d.check_requests(record, {"scenarios": compiled["scenarios"][:-1]}, folder)

    def test_existing_package_and_authorization_fail_closed_on_drift(self):
        from unittest.mock import patch

        spec = dict(mode="existing_command", commands=[])
        files = {d.TASKS: "tasks", d.LOCK: "lock"}
        d.check_inventory("HEAD", files, spec)
        for invalid in [{d.TASKS: "tasks"}, {d.LOCK: "lock"},
                        *({**files, extra: "edit"} for extra in
                          (d.API, d.CAPABILITIES, d.FIXTURE, "lib/crm/domain.ex", "lib/crm/contracts/people.ex"))]:
            with self.assertRaises(ValueError):
                d.check_inventory("HEAD", invalid, spec)

        models = dict(beforeModel="b" * 64, afterModel="c" * 64)
        prefix = {"events": [dict(stage="specify", **spec), dict(stage="owner"), dict(stage="scenarios")]}
        report = d.report_digest(prefix, models)
        record = {"events": prefix["events"] + [dict(stage="contract_review", report=report, **models)]}
        d.verify_report(record, models)
        d.verify_report(record, models["afterModel"])
        for field in models:
            changed = {**models, field: "a" * 64}
            with self.assertRaises(ValueError):
                d.verify_report(record, changed)
            with patch.object(d, "declaration", return_value=dict(report=report, **changed)), \
                    self.assertRaisesRegex(ValueError, "model drift"):
                d.authorize_patch(record, {"candidate": None})
        with self.assertRaises(ValueError):
            d.verify_report(record, models["beforeModel"])


class ScopedReplacementTest(unittest.TestCase):
    def test_exact_predecessors_only(self):
        from collections import Counter
        old, new = Counter("abc"), Counter("adef")
        retained = Counter("abc")
        replacements = [["command", "b", "d"], ["unit", "c", "e"]]
        d.retain_delta(retained, old, new, replacements)
        self.assertEqual(retained, new)
        for wrong in ([], replacements[:1], replacements * 2, [["unit", "x", "d"]],
                      [["command", "b", "d"], ["command", "c", "e"]]):
            with self.assertRaises(ValueError):
                d.retain_delta(old.copy(), old, new, wrong)
        with self.assertRaises(ValueError):
            d.retain_delta(Counter("xyz"), old, new, replacements)

    def test_aggregate_receipts_cannot_be_substituted(self):
        import tempfile
        from unittest.mock import patch
        from prove_declaration import example_history
        record = example_history("a"*40, "notes")
        record["events"].append(dict(stage="scenarios"))
        delta = d.specification(record)["delta"]
        scope = [delta[k] for k in ("contract", "aggregate", "command")]
        rows = [[*scope, e["title"], e["rejected"], e["rejected"] is None] for e in delta["examples"]]
        expected = [["aggregate", scope[0], scope[2], r[3], r[4]] for r in rows] + [
            ["history", scope[0], scope[2]]]

        def run(*args, env):
            self.assertEqual(json.loads(env["DECLARATION_AGGREGATE"]), delta)
            path = Path(env["DECLARATION_RECEIPT"])
            self.assertFalse(path.exists())
            path.write_text("".join(json.dumps(r) + "\n" for r in results))

        with tempfile.TemporaryDirectory() as folder, patch.object(d, "mix", run):
            results = expected
            d.check_requests(record, dict(scenarios=rows), folder)
            for results in ([], expected[1:], expected[:-1], expected*2, expected + [["wrong"]]):
                with self.assertRaisesRegex(ValueError, "missing or duplicate"):
                    d.check_requests(record, dict(scenarios=rows), folder)
            for invalid in (rows[1:], rows * 2, [rows[0], rows[0]]):
                with self.assertRaisesRegex(ValueError, "scenario drift"):
                    d.check_requests(record, dict(scenarios=invalid), folder)

    def test_scoped_replacement_is_bound_to_both_models(self):
        delta = dict(contract="crm.x", aggregate="x", command="move", state={"last": "id"})
        scope = ["crm.x", "x", "move"]
        def model(key):
            return dict(aggregateReview=dict(scope=scope, frozen="same", command=key, unit=key+"u", delta="delta"),
                        commands=[[*scope, key]], queries=[])
        before, after = model("a"), model("b")
        self.assertEqual(d.replacements(before, after, delta),
                         [["command", "a", "b"], ["row", d.digest([*scope, "a"]), d.digest([*scope, "b"])],
                          ["unit", "au", "bu"]])
        for key in ("scope", "frozen", "delta"):
            bad = copy.deepcopy(after)
            bad["aggregateReview"][key] = "unexpected"
            with self.assertRaises(ValueError):
                d.replacements(before, bad, delta)
        for bad in (dict(commands=[]), dict(commands=after["commands"]*2), dict(queries=[["move", []]])):
            with self.assertRaises(ValueError):
                d.replacements(before, {**after, **bad}, delta)

    def test_b2_requires_the_prior_histories_and_transition(self):
        from unittest.mock import patch
        from prove_declaration import example_history
        record = example_history("a"*40, "notes")
        record["milestone"] = "B2"
        with self.assertRaisesRegex(ValueError, "missing aggregate"):
            d.integrated([record], "head")
        successor = dict(issue="GRO-282", flow="issue", milestone="B2",
                         events=[dict(stage="playtest", sha="child")])
        with self.assertRaisesRegex(ValueError, "missing prior tooling"):
            d.integrated([record, successor], "head")
        with patch.object(d, "dependency_integration"), patch.object(d, "frozen_paths"):
            with self.assertRaisesRegex(ValueError, "missing prior B2"):
                d.aggregate_transition([], successor, "head")
            with self.assertRaisesRegex(ValueError, "stale prior B2"):
                d.aggregate_transition([{**successor, "issue": "GRO-236"}], successor, "head")

    def test_external_aggregate_transition_and_challenge(self):
        import os
        import tempfile
        from contextlib import chdir
        from unittest.mock import patch
        from prove_declaration import ordinary, snapshot

        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        repo = folder / "repo"
        repo.mkdir()
        self.enterContext(chdir(repo))
        d.git("init", "-q")
        self.assertEqual(len(d.AGGREGATE_TOOLING), 10)
        self.assertNotIn(d.FIXTURE, d.AGGREGATE_TOOLING)
        for path in d.AGGREGATE_TOOLING:
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            Path(path).write_text("prior")
        base = snapshot()
        inventory = d.digest({path: d.git("rev-parse", base + ":" + path) for path in d.AGGREGATE_TOOLING})
        self.enterContext(patch.multiple(d, AGGREGATE_BASE=base, AGGREGATE_INVENTORY=inventory,
                                         AGGREGATE_TREE=d.git("rev-parse", base+"^{tree}")))
        for path in d.AGGREGATE_TOOLING:
            Path(path).write_text("candidate")
        child = snapshot()
        records = []
        ordinary(records, child)
        record = records[0]
        record.update(issue="GRO-282", milestone="B2", branch="milestone/b2")
        manifest = d.tooling_manifest(record)
        review, play = record["events"][-2:]
        for event in (review, play):
            event.update(protectedDiff=manifest["protectedDiff"], manifest=d.digest(manifest),
                         fixtureReview="unchanged fixture")
        external = folder / "proof.json"
        self.enterContext(patch.dict(os.environ, GRO_282_MANIFEST=str(external)))
        proof = dict(authorized=True, manifest=manifest, checks=dict.fromkeys(d.TOOLING_CHECKS, 0),
                     review=review, playtest=play)
        with self.assertRaisesRegex(ValueError, "external"):
            d.verify_tooling(record)
        external.write_text(json.dumps(proof))
        d.verify_tooling(record)
        for change in (dict(authorized=1), dict(checks=dict.fromkeys(d.TOOLING_CHECKS, False)),
                       dict(manifest={**manifest, "changes": {}}), dict(playtest=review)):
            external.write_text(json.dumps({**proof, **change}))
            with self.assertRaises(ValueError):
                d.verify_tooling(record)
        for red in (None, "builder", "review", "tester"):
            review["impactLog"]["redSession"] = red
            external.write_text(json.dumps(proof))
            with self.assertRaises(ValueError):
                d.verify_tooling(record)
        with patch.object(d, "AGGREGATE_INVENTORY", "wrong"), self.assertRaises(ValueError):
            d.tooling_manifest(record)
        path = Path("scripts/factory.py")
        path.write_text("changed")
        snapshot()
        path.write_text("candidate")
        reverted = snapshot()
        merge = d.git("commit-tree", "HEAD^{tree}", "-p", child, "-p", reverted, "-m", "merge")
        for head in (merge, reverted):
            with self.assertRaisesRegex(ValueError, "outside verified"):
                d.frozen_paths(child, head, d.AGGREGATE_TOOLING)

    def test_only_exact_additions_normalize_in_the_compiled_aggregate(self):
        import subprocess
        from prove_declaration import example_history

        delta = example_history("a"*40, "notes")["events"][2]["delta"]
        script = """
        [guard, json] = System.argv()
        System.argv(["guard"])
        Code.require_file(guard)
        delta = Jason.decode!(json)
        model = EhosContract.Model.fetch(Crm.Contracts.Notes)
        other = EhosContract.Model.fetch(Crm.Contracts.Tasks)
        [unit] = model.units
        cmd = Enum.find(model.commands, &(&1.name == :edit_note))
        field = %{name: :expected_edit_event_id, type: :id, optional: true, personal: nil,
                  default: nil, label: nil, subject: nil}
        state = %{field | name: :edit_event_id}
        rule = %{name: :current_edit, label: "The expected event is current", source: nil}
        new = %{cmd | fields: [field | cmd.fields], rejects: [rule.name | cmd.rejects]}
        aggregate = %{unit | state: %{fields: [state | unit.state.fields]}, invariants: [rule | unit.invariants]}
        scenario = %{description: "Verified edit_event_id", target: %{name: :note, kind: :aggregate},
                     actor: nil, ended: false, sets: [], issues: [], cancels: [], rejected: nil,
                     given: [%{event: :created, data: %{title: "First"}}, %{event: :edited, data: %{title: "Second"}}],
                     expect: [%{event: :edited, data: %{title: "Third"}}],
                     trigger: %{kind: :command, name: :edit_note, data: %{title: "Third"}}}
        refusal = %{scenario | description: "Refuse current_edit", rejected: rule.name, expect: [],
                    trigger: %{scenario.trigger | data: %{title: "Third", expected_edit_event_id: "old"}}}
        change = fn command -> Enum.map(model.commands, &if(&1 == cmd, do: command, else: &1)) end
        after_model = %{model | units: [aggregate], commands: change.(new),
                       scenarios: [scenario, refusal | model.scenarios]}
        frozen = DeclarationModel.aggregate_review([model, other], "before", delta).frozen
        ^frozen = DeclarationModel.aggregate_review([after_model, other], "after", delta).frozen
        mutated = for bad <- [%{field | optional: false}, %{field | type: :string},
                              %{field | default: "hidden"}, Map.put(field, :supplied_by, :host)] do
          %{after_model | commands: change.(%{new | fields: [bad | cmd.fields]})}
        end
        mutations = mutated ++ [
          %{after_model | units: [%{aggregate | identity: [:other]}]},
          %{after_model | units: [%{aggregate | lifecycle: nil}]},
          %{after_model | units: [%{aggregate | state: %{fields: [state]}}]},
          %{after_model | commands: change.(%{new | by: [:member]})},
          %{after_model | commands: change.(%{new | rejects: [rule.name]})},
          %{after_model | commands: [new | after_model.commands]},
          %{after_model | scenarios: [scenario | after_model.scenarios]},
          %{after_model | scenarios: [scenario, refusal]},
          %{after_model | scenarios: [refusal | model.scenarios]},
          put_in(after_model, [:scenarios, Access.at(0), :given], []),
          put_in(after_model, [:scenarios, Access.at(0), :expect], []),
          put_in(after_model, [:scenarios, Access.at(1), :expect], scenario.expect),
          put_in(after_model, [:scenarios, Access.at(1), :trigger, :name], :create_note),
          put_in(after_model, [:scenarios, Access.at(1), :trigger, :data, :title], "wrong"),
          put_in(after_model, [:events, Access.at(0), :schema_version], 2),
          %{after_model | queries: [], read_models: []}, %{after_model | grants: []}
        ]
        for bad <- mutations do
          try do
            if DeclarationModel.aggregate_review([bad, other], "after", delta).frozen == frozen, do: raise("accepted drift")
          rescue
            MatchError -> :ok
          end
        end
        true = DeclarationModel.aggregate_review([after_model, %{other | grants: []}], "after", delta).frozen != frozen
        """
        subprocess.run(["mise", "exec", "--", "mix", "run", "--no-start", "-e", script, "--",
                        d.ROOT / "declaration_model.exs", json.dumps(delta)], check=True)
