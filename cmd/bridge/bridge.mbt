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

///|
#export_name("audit_publishable")
pub fn audit_publishable(input : String) -> String {
  match @lib.audit_publishable_jsonl(input) {
    Ok(r) => @lib.render_provenance_json(r)
    Err(_) => ""
  }
}

///|
let stream_sessions : Map[Int32, (@lib.ProvenanceStreamSession, Bool)] = Map([])

///|
let stream_next_handle : Ref[Int32] = Ref(1)

///|
#export_name("stream_begin")
pub fn stream_begin(strict : Bool) -> Int32 {
  let h = stream_next_handle.val
  stream_next_handle.val = h + 1
  let cfg = if strict {
    @lib.ProvenanceConfig::strict()
  } else {
    @lib.ProvenanceConfig::default()
  }
  stream_sessions.set(h, (@lib.ProvenanceStreamSession::new(config=cfg), false))
  h
}

///|
#export_name("stream_begin_publishable")
pub fn stream_begin_publishable() -> Int32 {
  let h = stream_next_handle.val
  stream_next_handle.val = h + 1
  stream_sessions.set(
    h,
    (@lib.ProvenanceStreamSession::new_publishable(), false),
  )
  h
}

///|
#export_name("stream_begin_base")
pub fn stream_begin_base() -> Int32 {
  let h = stream_next_handle.val
  stream_next_handle.val = h + 1
  stream_sessions.set(h, (@lib.ProvenanceStreamSession::new_base(), true))
  h
}

///|
#export_name("stream_feed")
pub fn stream_feed(handle : Int32, chunk : String) -> String {
  match stream_sessions.get(handle) {
    Some((sess, _)) =>
      match sess.feed_jsonl(chunk) {
        Ok(_) => ""
        Err(e) => e
      }
    None => "invalid stream handle"
  }
}

///|
#export_name("stream_finish")
pub fn stream_finish(handle : Int32) -> String {
  match stream_sessions.get(handle) {
    Some((sess, is_base)) => {
      stream_sessions.remove(handle)
      match sess.finish() {
        Ok(r) =>
          if is_base {
            let base_json = @lib.render_json(r.base)
            let trunc = sess.truncated_findings_count()
            if trunc > 0 && base_json.has_suffix("}") {
              let trimmed = base_json[:base_json.length() - 1].to_owned()
              trimmed + ",\"truncated_findings\":" + trunc.to_string() + "}"
            } else {
              base_json
            }
          } else {
            @lib.render_provenance_json_with_rule_counts(
              r,
              sess.rule_counts_snapshot(),
              sess.truncated_findings_count(),
            )
          }
        Err(_) => ""
      }
    }
    None => ""
  }
}

///|
#export_name("stream_abort")
pub fn stream_abort(handle : Int32) -> Unit {
  match stream_sessions.get(handle) {
    Some((sess, _)) => {
      sess.abort()
      stream_sessions.remove(handle)
    }
    None => ()
  }
}

///|
#export_name("b2_scan_dup_ids")
pub fn b2_scan_dup_ids(input : String) -> String {
  @lib.b2_scan_dup_ids_json(input)
}

///|
#export_name("b2_stream_begin")
pub fn b2_stream_begin(token_json : String, strict : Bool) -> Int32 {
  let (dups, snap_len, h1, h2) = match
    @lib.b2_parse_snapshot_token(token_json) {
    Ok(v) => v
    Err(_) => return -1
  }
  let h = stream_next_handle.val
  stream_next_handle.val = h + 1
  let cfg = if strict {
    @lib.ProvenanceConfig::strict()
  } else {
    @lib.ProvenanceConfig::default()
  }
  stream_sessions.set(
    h,
    (
      @lib.ProvenanceStreamSession::new_with_known_dups_snapshot(
        dups,
        snap_len,
        h1,
        h2,
        config=cfg,
      ),
      false,
    ),
  )
  h
}

///|
let b2_sessions : Map[Int32, @lib.B2TwoPassSession] = Map([])

///|
#export_name("b2_begin")
pub fn b2_begin(strict : Bool) -> Int32 {
  let h = stream_next_handle.val
  stream_next_handle.val = h + 1
  let cfg = if strict {
    @lib.ProvenanceConfig::strict()
  } else {
    @lib.ProvenanceConfig::default()
  }
  b2_sessions.set(h, @lib.B2TwoPassSession::new(config=cfg))
  h
}

///|
#export_name("b2_begin_publishable")
pub fn b2_begin_publishable() -> Int32 {
  let h = stream_next_handle.val
  stream_next_handle.val = h + 1
  b2_sessions.set(h, @lib.B2TwoPassSession::new_publishable())
  h
}

///|
#export_name("b2_feed_pass1")
pub fn b2_feed_pass1(handle : Int32, chunk : String) -> String {
  match b2_sessions.get(handle) {
    Some(sess) =>
      match sess.feed_pass1(chunk) {
        Ok(_) => ""
        Err(e) => e
      }
    None => "invalid b2 handle"
  }
}

///|
#export_name("b2_begin_pass2")
pub fn b2_begin_pass2(handle : Int32) -> String {
  match b2_sessions.get(handle) {
    Some(sess) =>
      match sess.begin_pass2() {
        Ok(_) => ""
        Err(e) => e
      }
    None => "invalid b2 handle"
  }
}

///|
#export_name("b2_feed_pass2")
pub fn b2_feed_pass2(handle : Int32, chunk : String) -> String {
  match b2_sessions.get(handle) {
    Some(sess) =>
      match sess.feed_pass2(chunk) {
        Ok(_) => ""
        Err(e) => e
      }
    None => "invalid b2 handle"
  }
}

///|
#export_name("b2_finish")
pub fn b2_finish(handle : Int32) -> String {
  match b2_sessions.get(handle) {
    Some(sess) => {
      b2_sessions.remove(handle)
      match sess.finish() {
        Ok((r, trunc)) =>
          @lib.render_provenance_json_with_rule_counts(
            r,
            sess.rule_counts_snapshot(),
            trunc,
          )
        Err(_) => ""
      }
    }
    None => ""
  }
}

///|
#export_name("b2_abort")
pub fn b2_abort(handle : Int32) -> Unit {
  match b2_sessions.get(handle) {
    Some(sess) => {
      sess.abort()
      b2_sessions.remove(handle)
    }
    None => ()
  }
}

///|
#export_name("replay_wait")
pub fn replay_wait(input : String) -> String {
  match @lib.replay_wait_jsonl(input) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("replay_wait_partial")
pub fn replay_wait_partial(input : String) -> String {
  match @lib.replay_wait_partial_jsonl(input) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("diagnose_causal")
pub fn diagnose_causal(input : String) -> String {
  match @lib.diagnose_causal_jsonl(input) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("minimize_fault")
pub fn minimize_fault(
  input : String,
  target_rule : String,
  seed : Int32,
) -> String {
  match @lib.minimize_fault_jsonl(input, target_rule, seed) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("minimize_fault_repro")
pub fn minimize_fault_repro(
  input : String,
  target_rule : String,
  seed : Int32,
) -> String {
  match @lib.minimize_fault_repro_jsonl(input, target_rule, seed) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("compare_policies")
pub fn compare_policies(input : String) -> String {
  match @lib.compare_policies_jsonl(input) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("compare_policies_split")
pub fn compare_policies_split(
  history_jsonl : String,
  eval_jsonl : String,
) -> String {
  match @lib.compare_policies_split_jsonl(history_jsonl, eval_jsonl) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}

///|
#export_name("verify_field_bindings")
pub fn verify_field_bindings(input : String) -> String {
  match @lib.verify_field_bindings_json(input) {
    Ok(r) => @json.to_json(r).stringify()
    Err(_) => ""
  }
}
