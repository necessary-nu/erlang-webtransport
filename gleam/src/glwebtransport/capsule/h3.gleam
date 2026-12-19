//// Low-level HTTP/3 WebTransport capsule codec — a typed wrapper over the
//// Erlang `wt_h3_capsule` module. Most users never need this; it is for
//// protocol testing and custom transports. The session-level flow control on
//// HTTP/3 rides these capsules on the CONNECT stream, while stream data and
//// datagrams use native QUIC framing (the stream-header and datagram helpers
//// below).

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/list

/// An HTTP/3 WebTransport capsule.
pub type Capsule {
  MaxData(value: Int)
  DataBlocked(value: Int)
  MaxStreamsBidi(value: Int)
  MaxStreamsUni(value: Int)
  StreamsBlockedBidi(value: Int)
  StreamsBlockedUni(value: Int)
  CloseSession(error_code: Int, reason: BitArray)
  DrainSession
  Unknown(type_id: Int, payload: BitArray)
}

/// Whether a native WebTransport stream is bidirectional or unidirectional.
pub type StreamKind {
  BidiStream
  UniStream
}

/// The result of [`decode`](#decode).
pub type DecodeResult {
  /// A complete capsule and the remaining unconsumed bytes.
  Decoded(capsule: Capsule, rest: BitArray)
  /// Not enough bytes yet; at least `needed` more are required.
  NeedMore(needed: Int)
  /// The bytes were malformed.
  Failed(reason: Dynamic)
}

/// The result of [`decode_stream_header`](#decode_stream_header).
pub type StreamHeaderResult {
  StreamHeader(session_id: Int, kind: StreamKind, rest: BitArray)
  StreamHeaderMore(needed: Int)
  StreamHeaderFailed(reason: Dynamic)
}

/// The result of [`decode_datagram`](#decode_datagram).
pub type DatagramResult {
  DatagramDecoded(session_id: Int, payload: BitArray)
  DatagramMore(needed: Int)
  DatagramFailed(reason: Dynamic)
}

// --- capsule encode / decode ----------------------------------------------

/// Encode a capsule to its wire bytes.
pub fn encode(capsule: Capsule) -> BitArray {
  ffi_encode(to_erlang(capsule))
}

@external(erlang, "wt_h3_capsule", "encode")
fn ffi_encode(capsule: Dynamic) -> BitArray

/// Decode the first capsule from `bytes`.
pub fn decode(bytes: BitArray) -> DecodeResult {
  let raw = ffi_decode(bytes)
  case tag_of(raw) {
    "ok" -> Decoded(from_erlang(element(raw, 1)), bits_at(raw, 2))
    "more" -> NeedMore(int_at(raw, 1))
    _ -> Failed(element(raw, 1))
  }
}

@external(erlang, "wt_h3_capsule", "decode")
fn ffi_decode(bytes: BitArray) -> Dynamic

/// Decode every complete capsule from `bytes`, returning them and any trailing
/// partial bytes.
pub fn decode_all(
  bytes: BitArray,
) -> Result(#(List(Capsule), BitArray), Dynamic) {
  let raw = ffi_decode_all(bytes)
  case tag_of(raw) {
    "ok" -> {
      let capsules = case
        decode.run(element(raw, 1), decode.list(decode.dynamic))
      {
        Ok(items) -> list.map(items, from_erlang)
        Error(_) -> []
      }
      Ok(#(capsules, bits_at(raw, 2)))
    }
    _ -> Error(element(raw, 1))
  }
}

@external(erlang, "wt_h3_capsule", "decode_all")
fn ffi_decode_all(bytes: BitArray) -> Dynamic

// --- native streams & datagrams -------------------------------------------

/// Encode a unidirectional WebTransport stream header (`0x54` + session id).
@external(erlang, "wt_h3_capsule", "encode_uni_stream_header")
pub fn encode_uni_stream_header(session_id: Int) -> BitArray

/// Encode a bidirectional WebTransport stream header (signal + session id).
@external(erlang, "wt_h3_capsule", "encode_bidi_stream_header")
pub fn encode_bidi_stream_header(session_id: Int) -> BitArray

/// Decode a native WebTransport stream header.
pub fn decode_stream_header(bytes: BitArray) -> StreamHeaderResult {
  let raw = ffi_decode_stream_header(bytes)
  case tag_of(raw) {
    "ok" -> StreamHeader(int_at(raw, 1), stream_kind(raw), bits_at(raw, 3))
    "more" -> StreamHeaderMore(int_at(raw, 1))
    _ -> StreamHeaderFailed(element(raw, 1))
  }
}

@external(erlang, "wt_h3_capsule", "decode_stream_header")
fn ffi_decode_stream_header(bytes: BitArray) -> Dynamic

/// Encode an HTTP datagram (session-id quarter-stream prefix + payload).
@external(erlang, "wt_h3_capsule", "encode_datagram")
pub fn encode_datagram(session_id: Int, payload: BitArray) -> BitArray

/// Decode an HTTP datagram into its session id and payload.
pub fn decode_datagram(bytes: BitArray) -> DatagramResult {
  let raw = ffi_decode_datagram(bytes)
  case tag_of(raw) {
    "ok" -> DatagramDecoded(int_at(raw, 1), bits_at(raw, 2))
    "more" -> DatagramMore(int_at(raw, 1))
    _ -> DatagramFailed(element(raw, 1))
  }
}

@external(erlang, "wt_h3_capsule", "decode_datagram")
fn ffi_decode_datagram(bytes: BitArray) -> Dynamic

/// Convert a session id to its quarter-stream id.
@external(erlang, "wt_h3_capsule", "quarter_stream_id")
pub fn quarter_stream_id(session_id: Int) -> Int

/// Convert a quarter-stream id back to its session id.
@external(erlang, "wt_h3_capsule", "session_id_from_quarter_stream_id")
pub fn session_id_from_quarter_stream_id(quarter_stream_id: Int) -> Int

// --- conversions ----------------------------------------------------------

fn to_erlang(capsule: Capsule) -> Dynamic {
  case capsule {
    MaxData(n) -> tagged_int("max_data", n)
    DataBlocked(n) -> tagged_int("data_blocked", n)
    MaxStreamsBidi(n) -> tagged_int("max_streams_bidi", n)
    MaxStreamsUni(n) -> tagged_int("max_streams_uni", n)
    StreamsBlockedBidi(n) -> tagged_int("streams_blocked_bidi", n)
    StreamsBlockedUni(n) -> tagged_int("streams_blocked_uni", n)
    CloseSession(code, reason) ->
      dynamic.array([
        tag("close_session"),
        dynamic.int(code),
        dynamic.bit_array(reason),
      ])
    DrainSession -> dynamic.array([tag("drain_session")])
    Unknown(type_id, payload) ->
      dynamic.array([
        tag("unknown"),
        dynamic.int(type_id),
        dynamic.bit_array(payload),
      ])
  }
}

fn from_erlang(raw: Dynamic) -> Capsule {
  case tag_of(raw) {
    "max_data" -> MaxData(int_at(raw, 1))
    "data_blocked" -> DataBlocked(int_at(raw, 1))
    "max_streams_bidi" -> MaxStreamsBidi(int_at(raw, 1))
    "max_streams_uni" -> MaxStreamsUni(int_at(raw, 1))
    "streams_blocked_bidi" -> StreamsBlockedBidi(int_at(raw, 1))
    "streams_blocked_uni" -> StreamsBlockedUni(int_at(raw, 1))
    "close_session" -> CloseSession(int_at(raw, 1), bits_at(raw, 2))
    "drain_session" -> DrainSession
    _ -> Unknown(int_at(raw, 1), bits_at(raw, 2))
  }
}

fn stream_kind(raw: Dynamic) -> StreamKind {
  case decode.run(raw, decode.at([2], atom.decoder())) {
    Ok(kind) ->
      case atom.to_string(kind) {
        "uni" -> UniStream
        _ -> BidiStream
      }
    Error(_) -> BidiStream
  }
}

// --- shared decode helpers ------------------------------------------------

fn tag(name: String) -> Dynamic {
  atom.to_dynamic(atom.create(name))
}

fn tagged_int(name: String, value: Int) -> Dynamic {
  dynamic.array([tag(name), dynamic.int(value)])
}

fn tag_of(raw: Dynamic) -> String {
  case decode.run(raw, decode.at([0], atom.decoder())) {
    Ok(name) -> atom.to_string(name)
    Error(_) -> ""
  }
}

fn element(raw: Dynamic, index: Int) -> Dynamic {
  case decode.run(raw, decode.at([index], decode.dynamic)) {
    Ok(value) -> value
    Error(_) -> raw
  }
}

fn int_at(raw: Dynamic, index: Int) -> Int {
  case decode.run(raw, decode.at([index], decode.int)) {
    Ok(value) -> value
    Error(_) -> 0
  }
}

fn bits_at(raw: Dynamic, index: Int) -> BitArray {
  case decode.run(raw, decode.at([index], decode.bit_array)) {
    Ok(value) -> value
    Error(_) -> <<>>
  }
}
