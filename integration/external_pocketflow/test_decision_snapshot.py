"""Paired decision-dependence, invariance, edge-case, and blind tests for the
PocketFlow decision-snapshot agent.

All expected outcomes are computed independently from raw scenario inputs —
never by calling the agent's own answer formatter.
"""

from __future__ import annotations

import asyncio
import copy
import json
import pathlib
import random
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent
sys.path.insert(0, str(HERE))

import agent_instrumented as agent  # noqa: E402
from field_consistency import check_claim_field_consistency  # noqa: E402


def strict_audit(jsonl: str) -> dict:
    p = subprocess.run(
        ["node", str(REPO / "cli.mjs"), "--provenance-strict", "-"],
        input=jsonl,
        text=True,
        capture_output=True,
    )
    return {"exit": p.returncode, "report": json.loads(p.stdout)}


async def main() -> None:
    passed = []

    # 1. Exact 89 vs 137 catalog mutation control (compatible with REVIEW/answer_probe.py)
    orig_catalog = copy.deepcopy(agent.SYNTHETIC_CATALOG)
    try:
        outs = []
        for price in (89, 137):
            agent.SYNTHETIC_CATALOG = copy.deepcopy(orig_catalog)
            agent.SYNTHETIC_CATALOG["price"]["content"] = agent.SYNTHETIC_CATALOG[
                "price"
            ]["content"].replace("CNY 89", f"CNY {price}")
            d = await agent.execute_run_detailed("wait_all_required", f"cat_{price}")
            aud = strict_audit(d["jsonl"])
            fc = check_claim_field_consistency(d["jsonl"], d["asserted_claims"])
            assert aud["report"]["verdict"] == "GO" and aud["exit"] == 0
            assert fc["ok"] and fc["consistent_claims"] == 2
            assert f"CNY {price}" in d["answer"]
            outs.append(d["answer"])
        assert outs[0] != outs[1]
        passed.append("catalog_mutation_89_vs_137")
    finally:
        agent.SYNTHETIC_CATALOG = orig_catalog

    # 2. Same-timeline paired sensitivity & invariance checks
    base_sc = {
        "item_id": 13,
        "stock_status": "in_stock",
        "stock_units": 12,
        "currency": "CNY",
        "price_amount": 89,
        "irrelevant_note": "alpha-note",
        "stock_compute_ms": 30,
        "stock_delivery_ms": 50,
        "price_compute_ms": 30,
        "price_delivery_ms": 50,
    }
    base = await agent.execute_run_detailed("wait_all_required", "p_base", scenario=base_sc)

    # 2a. Change price only -> price claim/answer changes, stock claim unchanged
    sc_price = {**base_sc, "price_amount": 137}
    r_price = await agent.execute_run_detailed("wait_all_required", "p_price", scenario=sc_price)
    assert "CNY 137" in r_price["answer"] and "CNY 89" not in r_price["answer"]
    assert r_price["answer"] != base["answer"]
    assert base["asserted_claims"][0]["stock_units"] == r_price["asserted_claims"][0]["stock_units"]
    passed.append("paired_price_sensitivity")

    # 2b. Change stock only -> stock claim/answer changes, price claim unchanged
    sc_stock = {**base_sc, "stock_status": "out_of_stock", "stock_units": 0}
    r_stock = await agent.execute_run_detailed("wait_all_required", "p_stock", scenario=sc_stock)
    assert "out of stock" in r_stock["answer"].lower() and "0 units" in r_stock["answer"].lower()
    assert "CNY 89" in r_stock["answer"]
    assert check_claim_field_consistency(r_stock["jsonl"], r_stock["asserted_claims"])["ok"]
    passed.append("paired_stock_sensitivity")

    # 2c. Change item_id only -> item_id updates in answer and both claims
    sc_item = {**base_sc, "item_id": 42}
    r_item = await agent.execute_run_detailed("wait_all_required", "p_item", scenario=sc_item)
    assert "Item 42" in r_item["answer"] and "Item 13" not in r_item["answer"]
    assert check_claim_field_consistency(r_item["jsonl"], r_item["asserted_claims"])["ok"]
    passed.append("paired_item_id_sensitivity")

    # 2d. Change irrelevant field only -> answer, asserted_claims, citations IDENTICAL
    sc_note = {**base_sc, "irrelevant_note": "completely-unrelated-warehouse-comment-999"}
    r_note = await agent.execute_run_detailed("wait_all_required", "p_note", scenario=sc_note)
    assert r_note["answer"] == base["answer"]
    assert [c["claim_id"] for c in r_note["asserted_claims"]] == [
        c["claim_id"] for c in base["asserted_claims"]
    ]
    assert r_note["decision_snapshot"]["stock"]["structured"] == base["decision_snapshot"]["stock"]["structured"]
    assert r_note["decision_snapshot"]["price"]["structured"] == base["decision_snapshot"]["price"]["structured"]
    passed.append("paired_irrelevant_field_invariance")

    # 2e. Change POST-ANSWER late-delivered value ONLY -> early snapshot/answer/claims/citations unchanged!
    late_sc_a = {
        **base_sc,
        "price_amount": 89,
        "stock_compute_ms": 30,
        "stock_delivery_ms": 40,
        "price_compute_ms": 150,
        "price_delivery_ms": 270,
    }
    late_sc_b = {**late_sc_a, "price_amount": 999}
    ra = await agent.execute_run_detailed("wait_first_280ms", "late_a", scenario=late_sc_a)
    rb = await agent.execute_run_detailed("wait_first_280ms", "late_b", scenario=late_sc_b)
    assert ra["answer"] == rb["answer"]
    assert "999" not in rb["answer"] and "89" not in ra["answer"]
    assert set(ra["decision_snapshot"].keys()) == {"stock"}
    assert set(rb["decision_snapshot"].keys()) == {"stock"}
    assert ra["deferred_claims"] == ["sale_price"] and rb["deferred_claims"] == ["sale_price"]
    assert len(ra["citations"]) == 1 and ra["citations"][0]["claim_id"] == "in_stock"
    assert len(rb["citations"]) == 1 and rb["citations"][0]["claim_id"] == "in_stock"
    assert check_claim_field_consistency(ra["jsonl"], ra["asserted_claims"])["ok"]
    assert check_claim_field_consistency(rb["jsonl"], rb["asserted_claims"])["ok"]
    # Strict audit on the decision-snapshot output MUST be GO because it did NOT cite the late price!
    assert strict_audit(ra["jsonl"])["report"]["verdict"] == "GO"
    assert strict_audit(rb["jsonl"])["report"]["verdict"] == "GO"
    passed.append("post_answer_late_value_isolation")

    # 3. Edge regimes: failure, timeout/anti-gaming, reversed order, simultaneous, atomic_bundle, missing_metadata
    sc_fail = {**base_sc, "price_ok": False, "price_amount": 777}
    r_fail = await agent.execute_run_detailed("wait_all_required", "edge_fail", scenario=sc_fail)
    assert "777" not in r_fail["answer"]
    assert r_fail["deferred_claims"] == ["sale_price"]
    assert r_fail["task_completion_rate_bps"] == 5000
    assert check_claim_field_consistency(r_fail["jsonl"], r_fail["asserted_claims"])["ok"]
    passed.append("edge_tool_failure_deferred")

    sc_to = {
        **base_sc,
        "stock_compute_ms": 180,
        "stock_delivery_ms": 220,
        "price_compute_ms": 180,
        "price_delivery_ms": 260,
    }
    r_to = await agent.execute_run_detailed("wait_first_280ms", "edge_to", scenario=sc_to)
    assert r_to["asserted_claims"] == []
    assert r_to["citations"] == []
    assert r_to["task_completion_rate_bps"] == 0
    assert r_to["abstention_rate_bps"] == 10000
    assert strict_audit(r_to["jsonl"])["report"]["verdict"] == "HOLD"
    passed.append("edge_timeout_zero_completion_hold")

    sc_rev = {
        **base_sc,
        "price_amount": 215,
        "stock_compute_ms": 150,
        "stock_delivery_ms": 270,
        "price_compute_ms": 30,
        "price_delivery_ms": 40,
    }
    r_rev = await agent.execute_run_detailed("wait_first_280ms", "edge_rev", scenario=sc_rev)
    assert "CNY 215" in r_rev["answer"]
    assert r_rev["deferred_claims"] == ["in_stock"]
    assert check_claim_field_consistency(r_rev["jsonl"], r_rev["asserted_claims"])["ok"]
    passed.append("edge_reversed_order")

    sc_sim = {
        **base_sc,
        "price_amount": 164,
        "stock_compute_ms": 40,
        "stock_delivery_ms": 50,
        "price_compute_ms": 40,
        "price_delivery_ms": 50,
    }
    r_sim = await agent.execute_run_detailed("wait_all_required", "edge_sim", scenario=sc_sim)
    assert r_sim["task_completion_rate_bps"] == 10000
    assert check_claim_field_consistency(r_sim["jsonl"], r_sim["asserted_claims"])["ok"]
    assert strict_audit(r_sim["jsonl"])["report"]["verdict"] == "GO"
    passed.append("edge_simultaneous")

    # Atomic combined claim requires BOTH evidences
    r_atom_part = await agent.execute_run_detailed(
        "wait_first_280ms", "edge_atom_part", scenario=late_sc_a, claim_mode="atomic_bundle"
    )
    assert r_atom_part["asserted_claims"] == []
    assert r_atom_part["deferred_claims"] == ["item_offer"]
    assert r_atom_part["task_completion_rate_bps"] == 0
    assert strict_audit(r_atom_part["jsonl"])["report"]["verdict"] == "HOLD"

    r_atom_all = await agent.execute_run_detailed(
        "wait_all_required", "edge_atom_all", scenario={**base_sc, "price_amount": 302}, claim_mode="atomic_bundle"
    )
    assert len(r_atom_all["asserted_claims"]) == 1
    assert len(r_atom_all["citations"][0]["call_ids"]) == 2
    assert r_atom_all["task_completion_rate_bps"] == 10000
    assert check_claim_field_consistency(r_atom_all["jsonl"], r_atom_all["asserted_claims"])["ok"]
    assert strict_audit(r_atom_all["jsonl"])["report"]["verdict"] == "GO"
    passed.append("edge_atomic_bundle_contract")

    # 4. Fixed-seed blind multi-value test (12 randomized combinations)
    rng = random.Random(20261231)
    currencies = ["CNY", "USD", "EUR", "JPY"]
    for i in range(12):
        item_id = rng.randint(10, 999)
        units = rng.choice([0, rng.randint(1, 200)])
        status = "out_of_stock" if units == 0 else "in_stock"
        currency = rng.choice(currencies)
        price = rng.randint(15, 4999)
        sc = {
            "item_id": item_id,
            "stock_status": status,
            "stock_units": units,
            "currency": currency,
            "price_amount": price,
            "irrelevant_note": f"rand-note-{rng.randint(1000, 9999)}",
            "stock_compute_ms": 15,
            "stock_delivery_ms": 15,
            "price_compute_ms": 15,
            "price_delivery_ms": 15,
        }
        r = await agent.execute_run_detailed("wait_all_required", f"blind_{i}", scenario=sc)
        fc = check_claim_field_consistency(r["jsonl"], r["asserted_claims"])
        assert fc["ok"] and fc["consistent_claims"] == 2
        assert f"Item {item_id}" in r["answer"]
        assert f"{currency} {price}" in r["answer"]
        assert ("out of stock" if status == "out_of_stock" else "in stock") in r["answer"].lower()
        assert strict_audit(r["jsonl"])["report"]["verdict"] == "GO"
    passed.append("blind_randomized_12_cases")

    # 5. Fault injection control (unfixed_no_wait) still fails strict audit AND field consistency on non-89 price
    r_fault = await agent.execute_run_detailed(
        "unfixed_no_wait", "fault_inj", scenario={**base_sc, "price_amount": 137}
    )
    assert r_fault["fault_injection"] is True
    assert strict_audit(r_fault["jsonl"])["report"]["verdict"] == "HOLD"
    fc_fault = check_claim_field_consistency(r_fault["jsonl"], r_fault["asserted_claims"])
    assert not fc_fault["ok"] and fc_fault["inconsistent_claims"] >= 1
    passed.append("fault_injection_detected")

    print(
        json.dumps(
            {
                "ok": True,
                "tests_passed": len(passed),
                "cases": passed,
                "blind_seed": 20261231,
                "blind_cases": 12,
                "checker_scope": "demo_deterministic_structured_field_checker_not_general_fact_checking",
            }
        )
    )


if __name__ == "__main__":
    asyncio.run(main())
