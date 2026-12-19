//// Low-level HTTP/2 WebTransport capsule codec — a typed wrapper over the
//// Erlang `wt_h2_capsule` module. Most users never need this; it is for
//// protocol testing and custom transports. On HTTP/2 *everything* (stream
//// data, flow control, datagrams) is multiplexed as capsules on the CONNECT
//// stream, so this union is larger than the HTTP/3 one.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/list

/// An HTTP/2 WebTransport capsule.
pub type Capsule {
  Padding(bytes: BitArray)
  WtStream(stream: Int, data: BitArray)
  WtStreamFin(stream: Int, data: BitArray)
  ResetStream(stream: Int, error_code: Int)
  StopSending(stream: Int, error_code: Int)
  MaxData(value: Int)
  MaxStreamData(stream: Int, value: Int)
  MaxStreamsBidi(value: Int)
  MaxStreamsUni(value: Int)
  DataBlocked(value: Int)
  StreamDataBlocked(stream: Int, value: Int)
  StreamsBlockedBidi(value: Int)
  StreamsBlockedUni(value: Int)
  CloseSession(error_code: Int, reason: BitArray)
  DrainSession
  Datagram(payload: BitArray)
  Unknown(type_id: Int, payload: BitArray)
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

/// Encode a capsule to its wire bytes.
pub fn encode(capsule: Capsule) -> BitArray {
  ffi_encode(to_erlang(capsule))
}

@external(erlang, "wt_h2_capsule", "encode")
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

@external(erlang, "wt_h2_capsule", "decode")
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

@external(erlang, "wt_h2_capsule", "decode_all")
fn ffi_decode_all(bytes: BitArray) -> Dynamic

// --- conversions ----------------------------------------------------------

fn to_erlang(capsule: Capsule) -> Dynamic {
  case capsule {
    Padding(bytes) -> tagged_bits("padding", bytes)
    WtStream(stream, data) -> tagged_int_bits("wt_stream", stream, data)
    WtStreamFin(stream, data) -> tagged_int_bits("wt_stream_fin", stream, data)
    ResetStream(stream, code) -> tagged_int_int("reset_stream", stream, code)
    StopSending(stream, code) -> tagged_int_int("stop_sending", stream, code)
    MaxData(n) -> tagged_int("max_data", n)
    MaxStreamData(stream, n) -> tagged_int_int("max_stream_data", stream, n)
    MaxStreamsBidi(n) -> tagged_int("max_streams_bidi", n)
    MaxStreamsUni(n) -> tagged_int("max_streams_uni", n)
    DataBlocked(n) -> tagged_int("data_blocked", n)
    StreamDataBlocked(stream, n) ->
      tagged_int_int("stream_data_blocked", stream, n)
    StreamsBlockedBidi(n) -> tagged_int("streams_blocked_bidi", n)
    StreamsBlockedUni(n) -> tagged_int("streams_blocked_uni", n)
    CloseSession(code, reason) -> tagged_int_bits("close_session", code, reason)
    DrainSession -> dynamic.array([tag("drain_session")])
    Datagram(payload) -> tagged_bits("datagram", payload)
    Unknown(type_id, payload) -> tagged_int_bits("unknown", type_id, payload)
  }
}

fn from_erlang(raw: Dynamic) -> Capsule {
  case tag_of(raw) {
    "padding" -> Padding(bits_at(raw, 1))
    "wt_stream" -> WtStream(int_at(raw, 1), bits_at(raw, 2))
    "wt_stream_fin" -> WtStreamFin(int_at(raw, 1), bits_at(raw, 2))
    "reset_stream" -> ResetStream(int_at(raw, 1), int_at(raw, 2))
    "stop_sending" -> StopSending(int_at(raw, 1), int_at(raw, 2))
    "max_data" -> MaxData(int_at(raw, 1))
    "max_stream_data" -> MaxStreamData(int_at(raw, 1), int_at(raw, 2))
    "max_streams_bidi" -> MaxStreamsBidi(int_at(raw, 1))
    "max_streams_uni" -> MaxStreamsUni(int_at(raw, 1))
    "data_blocked" -> DataBlocked(int_at(raw, 1))
    "stream_data_blocked" -> StreamDataBlocked(int_at(raw, 1), int_at(raw, 2))
    "streams_blocked_bidi" -> StreamsBlockedBidi(int_at(raw, 1))
    "streams_blocked_uni" -> StreamsBlockedUni(int_at(raw, 1))
    "close_session" -> CloseSession(int_at(raw, 1), bits_at(raw, 2))
    "drain_session" -> DrainSession
    "datagram" -> Datagram(bits_at(raw, 1))
    _ -> Unknown(int_at(raw, 1), bits_at(raw, 2))
  }
}

// --- builders & decode helpers --------------------------------------------

fn tag(name: String) -> Dynamic {
  atom.to_dynamic(atom.create(name))
}

fn tagged_int(name: String, value: Int) -> Dynamic {
  dynamic.array([tag(name), dynamic.int(value)])
}

fn tagged_bits(name: String, value: BitArray) -> Dynamic {
  dynamic.array([tag(name), dynamic.bit_array(value)])
}

fn tagged_int_int(name: String, first: Int, second: Int) -> Dynamic {
  dynamic.array([tag(name), dynamic.int(first), dynamic.int(second)])
}

fn tagged_int_bits(name: String, first: Int, second: BitArray) -> Dynamic {
  dynamic.array([tag(name), dynamic.int(first), dynamic.bit_array(second)])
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
