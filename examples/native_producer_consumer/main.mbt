///|
/// Standalone pure MoonBit producer + consumer demonstration using ONLY the
/// public `baiheyuan2233/trajectlint` strict publishable APIs.
/// Self-built validation project — independent third-party adoption remains 0.

///|
struct CallEvent {
  call_id : String
  tool_name : String
  url : String
  status : String
  started_sec : Int
  finished_sec : Int
  execution_mode : String
  delivered_sec : Int // -1 means omitted
  retry_of : String
  parallel_group : String
  body : String
}

///|
struct ScenarioSpec {
  id : String
  answer_sec : Int
  cited_ids : Array[String]
  has_citation : Bool
  calls : Array[CallEvent]
  expected_verdict : String
  expected_rule : String
}

///|
fn fmt_ts(sec : Int) -> String {
  let s = if sec < 10 { "0" + sec.to_string() } else { sec.to_string() }
  "2026-12-30T10:00:" + s + "Z"
}

///|
fn json_str(s : String) -> String {
  let buf = StringBuilder()
  buf.write_char('"')
  for ch in s {
    if ch == '"' {
      buf.write_string("\\\"")
    } else if ch == '\\' {
      buf.write_string("\\\\")
    } else {
      buf.write_char(ch)
    }
  }
  buf.write_char('"')
  buf.to_string()
}

///|
fn emit_call_json(c : CallEvent) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"call_id\":")
  buf.write_string(json_str(c.call_id))
  buf.write_string(",\"tool_name\":")
  buf.write_string(json_str(c.tool_name))
  buf.write_string(",\"url\":")
  buf.write_string(json_str(c.url))
  buf.write_string(",\"status\":")
  buf.write_string(json_str(c.status))
  buf.write_string(",\"started_at\":")
  buf.write_string(json_str(fmt_ts(c.started_sec)))
  buf.write_string(",\"finished_at\":")
  buf.write_string(json_str(fmt_ts(c.finished_sec)))
  buf.write_string(",\"http_status\":")
  buf.write_string(if c.status == "success" { "200" } else { "500" })
  if c.execution_mode != "" {
    buf.write_string(",\"execution_mode\":")
    buf.write_string(json_str(c.execution_mode))
  }
  if c.delivered_sec >= 0 {
    buf.write_string(",\"delivered_at\":")
    buf.write_string(json_str(fmt_ts(c.delivered_sec)))
  }
  if c.retry_of != "" {
    buf.write_string(",\"retry_of\":")
    buf.write_string(json_str(c.retry_of))
  }
  if c.parallel_group != "" {
    buf.write_string(",\"parallel_group\":")
    buf.write_string(json_str(c.parallel_group))
  }
  buf.write_string(",\"content\":")
  buf.write_string(json_str(c.body))
  buf.write_char('}')
  buf.to_string()
}

///|
fn emit_scenario_jsonl(sp : ScenarioSpec) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"id\":")
  buf.write_string(json_str(sp.id))
  buf.write_string(",\"overall_status\":\"success\",\"unresolved_items\":[],\"referenced_call_ids\":[")
  for i = 0; i < sp.cited_ids.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(json_str(sp.cited_ids[i]))
  }
  buf.write_string("],\"turns\":[{\"turn_index\":1,\"role\":\"user\",\"timestamp\":\"2026-12-30T10:00:00Z\",\"content\":\"Please verify the synthetic source records.\"},{\"turn_index\":2,\"role\":\"assistant\",\"timestamp\":")
  buf.write_string(json_str(fmt_ts(sp.answer_sec)))
  buf.write_string(",\"content\":\"Grounded synthetic summary based on verified tool evidence.\"")
  if sp.has_citation {
    buf.write_string(",\"citations\":[{\"claim_id\":\"claim_main\",\"call_ids\":[")
    for i = 0; i < sp.cited_ids.length(); i = i + 1 {
      if i > 0 {
        buf.write_char(',')
      }
      buf.write_string(json_str(sp.cited_ids[i]))
    }
    buf.write_string("],\"role\":\"supporting\"}]")
  }
  buf.write_string(",\"tool_calls\":[")
  for i = 0; i < sp.calls.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(emit_call_json(sp.calls[i]))
  }
  buf.write_string("]}]}")
  buf.to_string()
}

///|
/// Ground-truth expectation computed independently from producer timestamps
/// (NEVER derived from TrajectLint output).
/// Unmatched/orphan citation targets, duplicate call IDs, and failed supporting calls
/// NEVER fall through to GO.
fn derive_expected(sp : ScenarioSpec) -> (String, String) {
  if !sp.has_citation || sp.cited_ids.length() == 0 {
    return ("HOLD", "R08-UNVERIFIABLE-EVIDENCE")
  }
  let seen_ids : Map[String, Int] = Map([])
  for c in sp.calls {
    let prev = match seen_ids.get(c.call_id) {
      Some(v) => v
      None => 0
    }
    if prev >= 1 {
      return ("HOLD", "R02-DUP-CALL-ID")
    }
    seen_ids.set(c.call_id, prev + 1)
  }
  for cid in sp.cited_ids {
    let mut matched = false
    for c in sp.calls {
      if c.call_id == cid {
        matched = true
        if c.status != "success" {
          return ("HOLD", "R08-FAILED-EVIDENCE")
        }
        let avail = if c.delivered_sec >= 0 {
          c.delivered_sec
        } else {
          c.finished_sec
        }
        if avail > sp.answer_sec {
          return ("HOLD", "R08-FUTURE-EVIDENCE")
        }
      }
    }
    if !matched {
      return ("HOLD", "R08-ORPHAN-ANSWER-REF")
    }
  }
  ("GO", "")
}

///|
fn verdict_str(r : @tl.ProvenanceAuditReport) -> String {
  if r.verdict is Go {
    "GO"
  } else {
    "HOLD"
  }
}

///|
fn has_rule(r : @tl.ProvenanceAuditReport, rule : String) -> Bool {
  if rule == "" {
    return true
  }
  for f in r.findings {
    if f.rule_id == rule {
      return true
    }
  }
  false
}

///|
fn check_report(
  label : String,
  id : String,
  res : Result[@tl.ProvenanceAuditReport, String],
  exp_v : String,
  exp_rule : String,
) -> Bool {
  match res {
    Ok(r) => {
      let got_v = verdict_str(r)
      let ok = got_v == exp_v && has_rule(r, exp_rule)
      if !ok {
        println(
          "FAIL " +
          label +
          "/" +
          id +
          " expected=" +
          exp_v +
          ":" +
          exp_rule +
          " got=" +
          got_v,
        )
      }
      ok
    }
    Err(e) => {
      println("ERR " + label + "/" + id + " " + e)
      false
    }
  }
}

///|
fn verify_scenario(sp : ScenarioSpec) -> Bool {
  let (exp_v, exp_rule) = derive_expected(sp)
  if exp_v != sp.expected_verdict || exp_rule != sp.expected_rule {
    println("SPEC_DRIFT " + sp.id)
    return false
  }
  let jsonl = emit_scenario_jsonl(sp)
  let ok_full = check_report(
    "full",
    sp.id,
    @tl.audit_publishable_jsonl(jsonl),
    exp_v,
    exp_rule,
  )
  let s1 = @tl.ProvenanceStreamSession::new_publishable()
  let ok_b1 = match s1.feed_jsonl(jsonl) {
    Ok(_) => check_report("b1", sp.id, s1.finish(), exp_v, exp_rule)
    Err(e) => {
      println("ERR b1/" + sp.id + " " + e)
      false
    }
  }
  let s2 = @tl.B2TwoPassSession::new_publishable()
  let ok_b2 = match s2.feed_pass1(jsonl) {
    Ok(_) =>
      match s2.begin_pass2() {
        Ok(_) =>
          match s2.feed_pass2(jsonl) {
            Ok(_) =>
              match s2.finish() {
                Ok((r, _)) =>
                  check_report("b2", sp.id, Ok(r), exp_v, exp_rule)
                Err(e) => {
                  println("ERR b2/" + sp.id + " " + e)
                  false
                }
              }
            Err(e) => {
              println("ERR b2_p2/" + sp.id + " " + e)
              false
            }
          }
        Err(e) => {
          println("ERR b2_begin/" + sp.id + " " + e)
          false
        }
      }
    Err(e) => {
      println("ERR b2_p1/" + sp.id + " " + e)
      false
    }
  }
  ok_full && ok_b1 && ok_b2
}

///|
fn main {
  let clean_body = "Synthetic verified tool payload exceeding sixty-four UTF-8 bytes with zero secrets present."
  let scenarios = [
    {
      id: "clean_chain",
      answer_sec: 10,
      cited_ids: ["call_clean_1"],
      has_citation: true,
      calls: [
        {
          call_id: "call_clean_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/clean",
          status: "success",
          started_sec: 2,
          finished_sec: 5,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: clean_body,
        },
      ],
      expected_verdict: "GO",
      expected_rule: "",
    },
    {
      id: "late_delivery_after_answer",
      answer_sec: 10,
      cited_ids: ["call_late_1"],
      has_citation: true,
      calls: [
        {
          call_id: "call_late_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/late",
          status: "success",
          started_sec: 2,
          finished_sec: 5,
          execution_mode: "async",
          delivered_sec: 14,
          retry_of: "",
          parallel_group: "",
          body: clean_body,
        },
      ],
      expected_verdict: "HOLD",
      expected_rule: "R08-FUTURE-EVIDENCE",
    },
    {
      id: "async_delivered_before_answer",
      answer_sec: 12,
      cited_ids: ["call_async_1"],
      has_citation: true,
      calls: [
        {
          call_id: "call_async_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/async",
          status: "success",
          started_sec: 1,
          finished_sec: 4,
          execution_mode: "async",
          delivered_sec: 9,
          retry_of: "",
          parallel_group: "",
          body: clean_body,
        },
      ],
      expected_verdict: "GO",
      expected_rule: "",
    },
    {
      id: "failed_with_ordered_retry",
      answer_sec: 15,
      cited_ids: ["call_retry_2"],
      has_citation: true,
      calls: [
        {
          call_id: "call_retry_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/retry",
          status: "error",
          started_sec: 2,
          finished_sec: 4,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: "Synthetic transient upstream timeout error recorded cleanly without secrets.",
        },
        {
          call_id: "call_retry_2",
          tool_name: "http_fetch",
          url: "https://docs.invalid/retry",
          status: "success",
          started_sec: 6,
          finished_sec: 10,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "call_retry_1",
          parallel_group: "",
          body: clean_body,
        },
      ],
      expected_verdict: "GO",
      expected_rule: "",
    },
    {
      id: "parallel_group_clean",
      answer_sec: 12,
      cited_ids: ["call_par_1", "call_par_2"],
      has_citation: true,
      calls: [
        {
          call_id: "call_par_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/par-a",
          status: "success",
          started_sec: 2,
          finished_sec: 6,
          execution_mode: "async",
          delivered_sec: 8,
          retry_of: "",
          parallel_group: "pg_1",
          body: clean_body,
        },
        {
          call_id: "call_par_2",
          tool_name: "http_fetch",
          url: "https://docs.invalid/par-b",
          status: "success",
          started_sec: 3,
          finished_sec: 7,
          execution_mode: "async",
          delivered_sec: 9,
          retry_of: "",
          parallel_group: "pg_1",
          body: clean_body,
        },
      ],
      expected_verdict: "GO",
      expected_rule: "",
    },
    {
      id: "missing_citation",
      answer_sec: 10,
      cited_ids: [],
      has_citation: false,
      calls: [
        {
          call_id: "call_nocite_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/nocite",
          status: "success",
          started_sec: 2,
          finished_sec: 5,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: clean_body,
        },
      ],
      expected_verdict: "HOLD",
      expected_rule: "R08-UNVERIFIABLE-EVIDENCE",
    },
    {
      id: "orphan_citation",
      answer_sec: 10,
      cited_ids: ["call_nonexistent"],
      has_citation: true,
      calls: [
        {
          call_id: "call_real_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/real",
          status: "success",
          started_sec: 2,
          finished_sec: 5,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: clean_body,
        },
      ],
      expected_verdict: "HOLD",
      expected_rule: "R08-ORPHAN-ANSWER-REF",
    },
    {
      id: "dup_call_id",
      answer_sec: 10,
      cited_ids: ["call_dup_1"],
      has_citation: true,
      calls: [
        {
          call_id: "call_dup_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/d1",
          status: "success",
          started_sec: 2,
          finished_sec: 4,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: clean_body,
        },
        {
          call_id: "call_dup_1",
          tool_name: "http_fetch",
          url: "https://docs.invalid/d2",
          status: "success",
          started_sec: 5,
          finished_sec: 7,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: "Second distinct synthetic tool payload exceeding sixty-four UTF-8 bytes cleanly.",
        },
      ],
      expected_verdict: "HOLD",
      expected_rule: "R02-DUP-CALL-ID",
    },
    {
      id: "failed_supporting_call",
      answer_sec: 10,
      cited_ids: ["call_fail_only"],
      has_citation: true,
      calls: [
        {
          call_id: "call_fail_only",
          tool_name: "http_fetch",
          url: "https://docs.invalid/fail",
          status: "error",
          started_sec: 2,
          finished_sec: 5,
          execution_mode: "sync",
          delivered_sec: -1,
          retry_of: "",
          parallel_group: "",
          body: "Synthetic failed tool call payload with no retry recovery present cleanly.",
        },
      ],
      expected_verdict: "HOLD",
      expected_rule: "R08-FAILED-EVIDENCE",
    },
    {
      id: "unmatched_target",
      answer_sec: 10,
      cited_ids: ["call_other_target"],
      has_citation: true,
      calls: [],
      expected_verdict: "HOLD",
      expected_rule: "R08-ORPHAN-ANSWER-REF",
    },
  ]
  let mut passed = 0
  for sp in scenarios {
    if verify_scenario(sp) {
      passed = passed + 1
    }
  }
  if passed == scenarios.length() {
    println(
      "NATIVE_PRODUCER_CONSUMER_OK " +
      passed.to_string() +
      "/" +
      scenarios.length().to_string(),
    )
  } else {
    println(
      "NATIVE_PRODUCER_CONSUMER_FAIL " +
      passed.to_string() +
      "/" +
      scenarios.length().to_string(),
    )
    abort("native producer-consumer verification failed")
  }
}
