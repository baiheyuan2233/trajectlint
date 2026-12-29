///|
#export_name("audit_moon_trace")
pub fn audit_moon_trace(jsonl : String) -> String {
  match @mt.audit_moon_trace_jsonl(jsonl) {
    Ok(rep) => @mt.render_batch_report_json(rep)
    Err(_) => ""
  }
}

///|
#export_name("audit_sidecar")
pub fn audit_sidecar(jsonl : String) -> String {
  match @mt.audit_sidecar_provenance(jsonl) {
    Ok(rep) => @mt.render_sidecar_json(rep)
    Err(_) => ""
  }
}
