///|
#export_name("audit")
pub fn audit(input : String) -> String {
  match @lib.audit_jsonl(input) {
    Ok(r) => @lib.render_json(r)
    Err(_) => ""
  }
}

///|
#export_name("redact")
pub fn redact(input : String) -> String {
  @lib.redact_sensitive(input)
}

///|
#export_name("audit_provenance")
pub fn audit_provenance(input : String, strict : Bool) -> String {
  let cfg = if strict {
    @lib.ProvenanceConfig::strict()
  } else {
    @lib.ProvenanceConfig::default()
  }
  match @lib.audit_provenance_jsonl(input, config=cfg) {
    Ok(r) => @lib.render_provenance_json(r)
    Err(_) => ""
  }
}
