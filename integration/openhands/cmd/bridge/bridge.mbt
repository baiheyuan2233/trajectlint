///|
#export_name("audit_openhands_jsonl")
pub fn audit_openhands_jsonl(input : String, max_field_bytes : Int32) -> String {
  match @oh.audit_openhands(input, max_field_bytes) {
    Ok(rep) => @oh.render_openhands_json(rep)
    Err(_) => ""
  }
}
