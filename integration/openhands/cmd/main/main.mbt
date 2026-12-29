///|
fn main {
  let synthetic =
    #|{"permissions":"public","trajectory":[{"source":"agent","action":"run","timestamp":"2026-12-29T10:00:00","message":"Synthetic run","content":"clean","extras":{"api_key":"SynthDemo_001"}},{"source":"environment","observation":"run","timestamp":"2026-12-29T10:00:01","message":"Synthetic output","content":"ok","extras":{}}]}
  match @oh.audit_openhands(synthetic, 16384) {
    Ok(rep) => {
      println("=== OpenHands Read-Only Adapter Demo (Synthetic Fixture) ===")
      println(@oh.render_openhands_json(rep))
    }
    Err(e) => abort("audit_openhands failed: " + e)
  }
}
