///|
fn main {
  let sample =
    #|{"id":"trace_demo_001","root_span_id":"span_1","start_time_ms":1798568041615,"end_time_ms":1798568041615,"spans":{"span_1":{"id":"span_1","parent_id":null,"trace_id":"trace_demo_001","name":"agent.run","start_time_ms":1798568041616,"end_time_ms":1798568041616,"duration_ms":0,"input":"look up an example","output":"Synthetic response","status":"Ok","error_message":null,"metadata":{},"events":[]},"span_2":{"id":"span_2","parent_id":"span_1","trace_id":"trace_demo_001","name":"tool.fetch","start_time_ms":1798568041616,"end_time_ms":1798568041616,"duration_ms":0,"input":"192.0.2.45","output":"Synthetic response","status":"Ok","error_message":null,"metadata":{"source":"synthetic"},"events":[{"timestamp_ms":1798568041617,"name":"received","data":"review@example.org"}]}}}
  match @mt.audit_moon_trace_jsonl(sample) {
    Ok(rep) => {
      println("=== Moon Trace Offline Adapter Demo (Pure MoonBit) ===")
      println("Structure | Privacy | Answer Provenance")
      println(
        rep.structure_verdict +
        " | " +
        rep.privacy_verdict +
        " | " +
        rep.answer_provenance_status +
        " (not_applicable=" +
        rep.answer_provenance_not_applicable.to_string() +
        ")",
      )
      println(@mt.render_batch_report_json(rep))
    }
    Err(e) => abort("audit_moon_trace_jsonl failed: " + e)
  }
}
