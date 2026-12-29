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
