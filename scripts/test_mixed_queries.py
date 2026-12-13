import unittest

import declarations as d
from contract_gate import ContractGate

SPEC = dict(mode="declaration", commands=["probe_owner"], invariants=[],
            queries=["probe_one", "probe_all"], queryInputs={"probe_one": {"company_id": "company-1"}})
BASE = dict(commands=[], facts=[], scenarios=[], invariants=[], values="", queries=[])
MODEL = dict(BASE, commands=[["crm.x", "x", "probe_owner", "v1"]],
             scenarios=[["crm.x", "x", "probe_owner", "ok", None, True]],
             queries=[["probe_one", ["company_id"]], ["probe_all", []]])
CASES = dict(success={"probe_owner": "ok"}, rejected={})


class MixedQueries(unittest.TestCase):
    def test_inventory_preserves_command_only_and_existing_custom_cases(self):
        old = d.capabilities("HEAD", dict(commands=SPEC["commands"]))
        mixed = d.capabilities("HEAD", SPEC)
        self.assertIn('entry("crm.probe_one", :query, %{company_id: "company-1"})', mixed)
        self.assertIn('entry("crm.probe_all", :query, %{})', mixed)
        self.assertEqual(old, "".join(line for line in mixed.splitlines(True) if "crm.probe_" not in line
                                      or "crm.probe_owner" in line))
        self.assertEqual(mixed, d.capabilities("HEAD", dict(SPEC, queries=SPEC["queries"][::-1])))

    def test_exact_delta(self):
        d.coverage(BASE, MODEL, SPEC, CASES)
        for queries in [[], MODEL["queries"][:1], MODEL["queries"] * 2,
                        MODEL["queries"] + [["extra", []]], [["probe_owner", []]],
                        [["probe_one", ["candidate_id"]], ["probe_all", []]]]:
            with self.subTest(queries=queries), self.assertRaises(ValueError):
                d.coverage(BASE, dict(MODEL, queries=queries), SPEC, CASES)
        with self.assertRaises(ValueError):
            d.coverage(BASE, MODEL, dict(commands=SPEC["commands"], invariants=[]), CASES)

    def test_invalid_reviews(self):
        for changes in [dict(queries=[]), dict(queries=["probe_one"] * 2),
                        dict(queries=["probe_owner"]), dict(queries=["bad.name"]),
                        dict(queryInputs={"unapproved": {}}), dict(commands=[])]:
            gate = ContractGate()
            gate.changes = {"command", "query"}
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                gate.apply(dict(dict(SPEC, stage="specify", outcome="pass", proposal="v1"), **changes))

    def test_existing_names_and_misclassified_capabilities_are_refused(self):
        for name in ["find_company", "add_company", "last_contacts"]:
            with self.subTest(name=name), self.assertRaises(ValueError):
                d.capabilities("HEAD", dict(SPEC, queries=[name], queryInputs={}))
        for spec in [dict(SPEC, commands=["probe_one"], queries=["probe_owner", "probe_all"],
                          queryInputs={}), dict(SPEC, queryInputs={}),
                     dict(SPEC, queryInputs={"probe_one": {"company_id": "c", "candidate_id": "x"}})]:
            with self.subTest(spec=spec), self.assertRaises(ValueError):
                d.coverage(BASE, MODEL, spec, CASES)

    def test_recomputed_patch_digest_cannot_cover_inventory_or_helper_edits(self):
        from unittest.mock import patch

        record = {"events": [dict(SPEC, stage="specify"), dict(stage="owner"),
                             dict(CASES, stage="scenarios", sha="HEAD")]}
        inventory = d.capabilities("HEAD", SPEC)
        for changed in [inventory.replace("crm.probe_all", "crm.other"),
                        inventory.replace(":query", ":command", 1),
                        inventory.replace("company-1", "other", 1),
                        inventory.replace("&query(", "&command(")]:
            files = {d.CAPABILITIES: changed}
            record["events"][-1]["patch"] = d.digest(files)
            with patch.object(d, "clean"), patch.object(d, "patch", return_value=files), \
                    self.assertRaisesRegex(ValueError, "unreviewable capability"):
                d.declaration(record)

    def test_query_metadata_does_not_change_historical_model_hashes(self):
        legacy = {key: value for key, value in MODEL.items() if key != "queries"}
        self.assertEqual(d.model_digest(MODEL), d.digest(legacy))
        self.assertNotEqual(d.model_digest(dict(MODEL, facts=["changed"])), d.digest(legacy))

    def test_declaration_impact_and_query_list_must_agree(self):
        gate = ContractGate()
        event = dict(SPEC, stage="specify", outcome="pass", proposal="v1")
        gate.changes = {"command"}
        with self.assertRaises(ValueError):
            gate.apply(event)
        gate.changes.add("query")
        gate.apply(event)
        gate.changes = {"query"}
        gate.apply(dict(stage="specify", outcome="internal", proposal="normal",
                        commands=[], invariants=[]))

    def test_three_queries_use_independent_inputs_and_reject_injected_source(self):
        spec = dict(SPEC, queries=["probe_one", "probe_all", "probe_version"],
                    queryInputs=dict(SPEC["queryInputs"], probe_version={"version": "2"}))
        model = dict(MODEL, queries=MODEL["queries"] + [["probe_version", ["version"]]])
        d.coverage(BASE, model, spec, CASES)
        inventory = d.capabilities("HEAD", spec)
        self.assertIn('entry("crm.probe_version", :query, %{version: "2"})', inventory)
        for key, value in [("version", '#{raise "bad"}'), ("version:", "1"), ("version", 1)]:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                d.capabilities("HEAD", dict(spec, queryInputs={"probe_version": {key: value}}))
