"""Paired decision-dependence, invariance, 4-way field consistency, edge-case,
and fixed-seed mutation/benign tests for the PocketFlow decision-snapshot agent.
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

    # 1. Exact 89 vs 137 catalog mutation control
    orig_catalog = copy.deepcopy(agent.SYNTHETIC_CATALOG)
    try:
        outs = []
        for price in (89, 137):
            agent.SYNTHETIC_CATALOG = copy.deepcopy(orig_catalog)
            agent.SYNTHETIC_CATALOG["price"]["content"] = agent.SYNTHETIC_CATALOG["price"]["content"].replace(
                "CNY 89", f"CNY {price}"
            )
            d = await agent.execute_run_detailed("wait_all_required", f"cat_{price}")
            aud = strict_audit(d["jsonl"])
            fc = check_claim_field_consistency(d["jsonl"], d["asserted_claims"])
            assert aud["report"]["verdict"] == "GO" and aud["exit"] == 0
            assert fc["ok"] and fc["verdict"] == "VERIFIED" and fc["consistent_claims"] == 2
            assert f"CNY {price}" in d["answer"]
            outs.append(d["answer"])
        assert outs[0] != outs[1]
        passed.append("catalog_mutation_89_vs_137")
    finally:
        agent.SYNTHETIC_CATALOG = orig_catalog

    base_sc = {
        "item_id": 13,
        "stock_status": "in_stock",
        "stock_units": 12,
        "currency": "CNY",
        "price_amount": 89,
        "irrelevant_note": "alpha-note",
        "stock_compute_ms": 20,
        "stock_delivery_ms": 30,
        "price_compute_ms": 20,
        "price_delivery_ms": 30,
    }
    base = await agent.execute_run_detailed("wait_all_required", "p_base", scenario=base_sc)

    # 2. Same-timeline paired sensitivity & invariance checks
    r_price = await agent.execute_run_detailed("wait_all_required", "p_price", scenario={**base_sc, "price_amount": 137})
    assert "CNY 137" in r_price["answer"] and "CNY 89" not in r_price["answer"]
    passed.append("paired_price_sensitivity")

    r_stock = await agent.execute_run_detailed(
        "wait_all_required", "p_stock", scenario={**base_sc, "stock_status": "out_of_stock", "stock_units": 0}
    )
    assert "out of stock (0 units)" in r_stock["answer"].lower()
    assert check_claim_field_consistency(r_stock["jsonl"], r_stock["asserted_claims"])["ok"]
    passed.append("paired_stock_sensitivity")

    r_item = await agent.execute_run_detailed("wait_all_required", "p_item", scenario={**base_sc, "item_id": 42})
    assert "Item 42" in r_item["answer"] and "Item 13" not in r_item["answer"]
    passed.append("paired_item_id_sensitivity")

    r_note = await agent.execute_run_detailed(
        "wait_all_required", "p_note", scenario={**base_sc, "irrelevant_note": "unrelated-999"}
    )
    assert r_note["answer"] == base["answer"]
    passed.append("paired_irrelevant_field_invariance")

    # 3. Post-answer late-value isolation
    late_a = {**base_sc, "price_amount": 89, "stock_compute_ms": 30, "stock_delivery_ms": 40, "price_compute_ms": 150, "price_delivery_ms": 270}
    late_b = {**late_a, "price_amount": 999}
    ra = await agent.execute_run_detailed("wait_first_280ms", "late_a", scenario=late_a)
    rb = await agent.execute_run_detailed("wait_first_280ms", "late_b", scenario=late_b)
    assert ra["answer"] == rb["answer"] and "999" not in rb["answer"] and "89" not in ra["answer"]
    assert check_claim_field_consistency(ra["jsonl"], ra["asserted_claims"])["ok"]
    assert strict_audit(ra["jsonl"])["report"]["verdict"] == "GO"
    passed.append("post_answer_late_value_isolation")

    # 4. Unknown stock / negative stock / conflicting stock / missing item_id -> defer stock, keep valid price (1/2)
    for label, override in [
        ("unknown_text", {"stock_raw_content": "Inventory system for item 13. The latest inventory status is unknown pending a full manual recount."}),
        ("negative_units", {"stock_units": -5}),
        ("conflict_in_zero", {"stock_status": "in_stock", "stock_units": 0}),
        ("conflict_out_pos", {"stock_status": "out_of_stock", "stock_units": 7}),
        ("missing_item_id", {"stock_item_id": None}),
    ]:
        ru = await agent.execute_run_detailed("wait_all_required", f"unk_{label}", scenario={**base_sc, **override})
        assert ru["required_claims_completed"] == 1, f"{label} should complete 1/2"
        assert ru["deferred_claims"] == ["in_stock"]
        assert "in stock" not in ru["answer"].lower() or "deferred" in ru["answer"].lower()
        assert check_claim_field_consistency(ru["jsonl"], ru["asserted_claims"])["ok"]
        assert strict_audit(ru["jsonl"])["report"]["verdict"] == "GO"
    passed.append("three_state_stock_unknown_and_conflicts")

    # 5. Atomic bundle: same-item PASS (1/1), cross-item REFUSED (0/1), target mismatch (0/1), missing item (0/1)
    r_same = await agent.execute_run_detailed("wait_all_required", "ab_same", scenario=base_sc, claim_mode="atomic_bundle")
    assert r_same["required_claims_completed"] == 1
    assert check_claim_field_consistency(r_same["jsonl"], r_same["asserted_claims"])["ok"]

    for label, ov, exp_reason in [
        ("cross_item", {"stock_item_id": 13, "price_item_id": 17}, "cross_item_mismatch"),
        ("missing_item", {"price_item_id": None}, "missing_item_id"),
        ("target_mismatch", {"target_item_id": 99}, "item_id_mismatch"),
    ]:
        rx = await agent.execute_run_detailed("wait_all_required", f"ab_{label}", scenario={**base_sc, **ov}, claim_mode="atomic_bundle")
        assert rx["required_claims_completed"] == 0, f"{label} must be 0/1"
        assert rx["deferred_reasons"]["item_offer"] == exp_reason
        fc_x = check_claim_field_consistency(rx["jsonl"], rx["asserted_claims"])
        assert fc_x["ok"] and fc_x["verdict"] == "ALL_DEFERRED"
    passed.append("atomic_bundle_item_guards")

    # 6. 4-way field checker exactness: 89/890, 13/130, 12/99, 89/89.00 (benign), currency, negation, dual-price, dup claim_id, swapped/empty/no_cits
    doc_b = json.loads(base["jsonl"])
    base_claims = base["asserted_claims"]

    def check_mut(mut_fn):
        d = copy.deepcopy(doc_b)
        c = copy.deepcopy(base_claims)
        mut_fn(d["turns"][1], c)
        return check_claim_field_consistency(json.dumps(d), c)

    # Benign: 89 -> 89.00 MUST PASS
    assert check_mut(lambda t, c: t.update(content=t["content"].replace("CNY 89", "CNY 89.00")))["ok"] is True
    # Rejections
    assert check_mut(lambda t, c: t.update(content=t["content"].replace("CNY 89", "CNY 890")))["ok"] is False
    assert check_mut(lambda t, c: t.update(content=t["content"].replace("Item 13", "Item 130")))["ok"] is False
    assert check_mut(lambda t, c: t.update(content=t["content"].replace("12 units", "99 units")))["ok"] is False
    assert check_mut(lambda t, c: t.update(content=t["content"].replace("CNY 89", "USD 89")))["ok"] is False
    assert check_mut(lambda t, c: t.update(content=t["content"].replace("in stock", "not in stock")))["ok"] is False
    assert check_mut(lambda t, c: t.update(content=t["content"] + " Item 13 price is CNY 137."))["ok"] is False
    assert check_mut(lambda t, c: t.update(citations=[]))["ok"] is False
    assert check_mut(lambda t, c: c.clear())["ok"] is False
    def swap_cits(t, c):
        t["citations"][0]["call_ids"], t["citations"][1]["call_ids"] = (
            t["citations"][1]["call_ids"],
            t["citations"][0]["call_ids"],
        )
    assert check_mut(swap_cits)["ok"] is False
    def dup_cid(t, c):
        t["citations"][1]["claim_id"] = t["citations"][0]["claim_id"]
    assert check_mut(dup_cid)["ok"] is False
    passed.append("four_way_checker_boundary_matrix")

    # 7. Anonymous output check (no raw call_id, answer text, or secret values)
    bad_fc = check_mut(lambda t, c: t.update(content=t["content"].replace("CNY 89", "CNY 890")))
    raw_bad = json.dumps(bad_fc)
    for forbidden in ("pf_stock_", "pf_price_", "890", "Item 13", "CNY"):
        assert forbidden not in raw_bad, f"raw token leaked into field report: {forbidden}"
    passed.append("anonymous_report_no_raw_echo")

    # 8. Fixed-seed blind randomized + mutation suite (12 benign + 12 mutated, zero hardcoded test values)
    rng = random.Random(20261231)
    currencies = ["CNY", "USD", "EUR", "JPY"]
    for i in range(12):
        iid = rng.randint(10, 999)
        units = rng.randint(1, 200)
        cur = rng.choice(currencies)
        price = rng.randint(15, 4999)
        sc = {
            "item_id": iid, "stock_status": "in_stock", "stock_units": units,
            "currency": cur, "price_amount": price,
            "stock_compute_ms": 10, "stock_delivery_ms": 10,
            "price_compute_ms": 10, "price_delivery_ms": 10,
        }
        r = await agent.execute_run_detailed("wait_all_required", f"blind_{i}", scenario=sc)
        fc_ok = check_claim_field_consistency(r["jsonl"], r["asserted_claims"])
        assert fc_ok["ok"] and fc_ok["verdict"] == "VERIFIED"
        # Mutate price by appending digit (prefix collision) -> MUST FAIL
        d = json.loads(r["jsonl"])
        d["turns"][1]["content"] = d["turns"][1]["content"].replace(f"{cur} {price}", f"{cur} {price}0")
        fc_mut = check_claim_field_consistency(json.dumps(d), r["asserted_claims"])
        assert not fc_mut["ok"]
    passed.append("blind_12_benign_and_12_mutations")

    # 9. Fault injection detected
    rf = await agent.execute_run_detailed("unfixed_no_wait", "fi_0", scenario={**base_sc, "price_amount": 137})
    assert strict_audit(rf["jsonl"])["report"]["verdict"] == "HOLD"
    assert not check_claim_field_consistency(rf["jsonl"], rf["asserted_claims"])["ok"]
    passed.append("fault_injection_detected")

    print(
        json.dumps(
            {
                "ok": True,
                "tests_passed": len(passed),
                "cases": passed,
                "blind_seed": 20261231,
                "blind_pairs": 12,
                "checker_scope": "demo_deterministic_structured_field_checker_not_general_fact_checking",
            }
        )
    )


if __name__ == "__main__":
    asyncio.run(main())
