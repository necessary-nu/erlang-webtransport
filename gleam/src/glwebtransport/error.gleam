//// WebTransport application error-code mapping (draft-15 §3.3).
////
//// Application error codes (`0..2^32-1`) used with `reset_stream`,
//// `stop_sending` and `close_session` map reversibly into the QUIC error-code
//// space so they don't collide with reserved codes. These helpers wrap the
//// Erlang `wt_error` module.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom

/// Map an application error code to its QUIC wire error code.
@external(erlang, "wt_error", "to_quic")
pub fn to_quic(app_code: Int) -> Int

/// Reverse the mapping. `Error(Nil)` if `quic_code` is outside the range
/// reserved for WebTransport application errors.
pub fn from_quic(quic_code: Int) -> Result(Int, Nil) {
  let decoder = {
    use tag <- decode.field(0, atom.decoder())
    use code <- decode.field(1, decode.int)
    case atom.to_string(tag) == "ok" {
      True -> decode.success(code)
      False -> decode.failure(0, "an {ok, AppCode} tuple")
    }
  }
  case decode.run(ffi_from_quic(quic_code), decoder) {
    Ok(code) -> Ok(code)
    Error(_) -> Error(Nil)
  }
}

@external(erlang, "wt_error", "from_quic")
fn ffi_from_quic(quic_code: Int) -> Dynamic

/// The `#(first, last)` QUIC error-code range reserved for WebTransport
/// application errors.
@external(erlang, "wt_error", "app_error_range")
pub fn app_error_range() -> #(Int, Int)
