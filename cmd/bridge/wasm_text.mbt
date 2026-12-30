///|
/// JavaScript cannot construct a WasmGC arrayref directly. Keep conversion
/// state on the caller's stack, so concurrent readers need no shared buffer.
#cfg(target="wasm-gc")
#export_name("text_begin")
pub fn text_begin() -> StringBuilder {
  StringBuilder()
}

///|
#cfg(target="wasm-gc")
#export_name("text_push")
pub fn text_push(builder : StringBuilder, scalar : Int32) -> Bool {
  match scalar.to_char() {
    Some(c) => {
      builder.write_char(c)
      true
    }
    None => false
  }
}

///|
#cfg(target="wasm-gc")
#export_name("text_end")
pub fn text_end(builder : StringBuilder) -> String {
  builder.to_string()
}

///|
#cfg(target="wasm-gc")
#export_name("text_length")
pub fn text_length(text : String) -> Int32 {
  text.length()
}

///|
#cfg(target="wasm-gc")
#export_name("text_unit")
pub fn text_unit(text : String, offset : Int32) -> Int32 {
  text.at(offset).to_int()
}
