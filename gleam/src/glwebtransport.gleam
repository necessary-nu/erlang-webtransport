//// Gleam bindings for [erlang-webtransport](https://github.com/benoitc/erlang-webtransport),
//// WebTransport over HTTP/3 and HTTP/2.
////
//// WebTransport is built on QUIC, so this wrapper layers on
//// [glquic](https://github.com/benoitc/erlang_quic) the same way the Erlang
//// `webtransport` application layers on `quic`: QUIC-level types
//// (`StreamId`, `Address`, error reasons) are reused from glquic rather than
//// redefined.
////
//// This module is the session API: connect as a client, open and drive
//// streams, and send datagrams. Standalone server listeners live in
//// `glwebtransport/server`; embedding into an existing HTTP server lives in
//// `glwebtransport/embed`; the asynchronous events a session delivers to its
//// owner process are decoded by `glwebtransport/message`; option maps are
//// built with `glwebtransport/options`; and `glwebtransport/actor` owns a
//// session inside a `gleam_otp` actor.
////
//// ```gleam
//// let assert Ok(_) = glwebtransport.ensure_started()
//// let config = options.connect_config() |> options.with_verify(options.VerifyNone)
//// let assert Ok(session) =
////   glwebtransport.connect("localhost", 4433, <<"/echo">>, config, process.self())
//// ```
////
//// A session is owned by a process (the `owner` passed to `connect`, or a
//// process a server hands the session to). All events — stream data,
//// datagrams, close — arrive in that process's mailbox and are read with
//// `glwebtransport/message`.

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import glquic
import glwebtransport/options.{type ConnectConfig}

/// An opaque handle to a WebTransport session. At runtime the wrapped
/// reference is the session's Erlang process id. A session is distinct from a
/// `glquic.Connection`: it rides on a QUIC (or HTTP/2) connection but is its
/// own process.
pub opaque type Session {
  Session(reference: Dynamic)
}

/// A WebTransport stream identifier (reused from glquic — QUIC stream ids).
pub type StreamId =
  glquic.StreamId

/// The `Reason` term carried in a `{error, Reason}` result (reused from
/// glquic). Inspect it with `gleam/dynamic/decode` if you need details.
pub type WtError =
  glquic.QuicError

/// Stream directionality.
pub type StreamType {
  Bidi
  Uni
}

/// Whether the session's connection negotiated 0-RTT early data. `h2` sessions
/// always report `NotSupported`; `h3` reports `Accepted`/`Rejected`/`Unknown`
/// (RFC 9001 §4.6).
pub type EarlyData {
  Accepted
  Rejected
  Unknown
  NotSupported
}

/// The CONNECT request that established a session, delivered to server-side
/// handlers and with the `Connected` message.
pub type Request {
  Request(
    path: BitArray,
    authority: BitArray,
    headers: List(#(BitArray, BitArray)),
  )
}

// --- internal helpers shared across the package ---------------------------

/// Wrap a session reference (the pid carried in a `{webtransport, Session, _}`
/// message, or returned by `connect`) as a `Session`. Package-internal: used
/// by `glwebtransport/message` and `glwebtransport/server`.
@internal
pub fn from_reference(reference: Dynamic) -> Session {
  Session(reference)
}

/// Normalise the Erlang `ok | {error, Reason}` return family into a Gleam
/// `Result(Nil, _)`. A bare `ok` atom is not `Ok(_)` (which is `{ok, _}`), so
/// anything that isn't an `{error, Reason}` tuple is treated as success.
/// Package-internal: shared with `glwebtransport/server`.
@internal
pub fn unit_result(raw: Dynamic) -> Result(Nil, WtError) {
  case decode.run(raw, error_reason_decoder()) {
    Ok(reason) -> Error(reason)
    Error(_) -> Ok(Nil)
  }
}

fn error_reason_decoder() -> decode.Decoder(Dynamic) {
  use tag <- decode.field(0, atom.decoder())
  use reason <- decode.field(1, decode.dynamic)
  case atom.to_string(tag) == "error" {
    True -> decode.success(reason)
    False -> decode.failure(reason, "an {error, Reason} tuple")
  }
}

fn discard(_value: Dynamic) -> Nil {
  Nil
}

fn type_atom(stream_type: StreamType) -> Atom {
  case stream_type {
    Bidi -> atom.create("bidi")
    Uni -> atom.create("uni")
  }
}

/// Decode the Erlang request map `#{path, authority, headers}` into a typed
/// `Request`. Total: missing fields fall back to empties. Package-internal:
/// shared with `glwebtransport/message` and `glwebtransport/server`.
@internal
pub fn decode_request(raw: Dynamic) -> Request {
  let decoder = {
    use path <- decode.optional_field(
      atom.create("path"),
      <<>>,
      decode.bit_array,
    )
    use authority <- decode.optional_field(
      atom.create("authority"),
      <<>>,
      decode.bit_array,
    )
    use headers <- decode.optional_field(
      atom.create("headers"),
      [],
      decode.list(header_decoder()),
    )
    decode.success(Request(path, authority, headers))
  }
  case decode.run(raw, decoder) {
    Ok(request) -> request
    Error(_) -> Request(<<>>, <<>>, [])
  }
}

fn header_decoder() -> decode.Decoder(#(BitArray, BitArray)) {
  use key <- decode.field(0, decode.bit_array)
  use value <- decode.field(1, decode.bit_array)
  decode.success(#(key, value))
}

// --- lifecycle ------------------------------------------------------------

/// Start the `webtransport` OTP application and its dependencies (`quic`,
/// `h2`). Call once before connecting or starting a listener. Returns the list
/// of applications started.
pub fn ensure_started() -> Result(List(Atom), Dynamic) {
  ffi_ensure_all_started(atom.create("webtransport"))
}

@external(erlang, "application", "ensure_all_started")
fn ffi_ensure_all_started(app: Atom) -> Result(List(Atom), Dynamic)

// --- client ---------------------------------------------------------------

/// Connect to a WebTransport server at `host:port`, requesting `path`. The
/// `owner` process receives all session events (see `glwebtransport/message`);
/// pass `process.self()` to receive them here.
pub fn connect(
  host: String,
  port: Int,
  path: BitArray,
  config: ConnectConfig,
  owner: Pid,
) -> Result(Session, WtError) {
  let handler_opts = put_pid(atom.create("owner"), owner, dict.new())
  let opts =
    put_map(
      atom.create("handler_opts"),
      handler_opts,
      options.connect_to_map(config),
    )
  case ffi_connect(host, port, path, opts) {
    Ok(reference) -> Ok(Session(reference))
    Error(reason) -> Error(reason)
  }
}

// A Gleam `Pid` has no `gleam/dynamic` constructor; insert it into the
// handler-opts map with the OTP `maps:put/3` BIF (typed to take the pid).
@external(erlang, "maps", "put")
fn put_pid(key: Atom, pid: Pid, map: Dict(Atom, Dynamic)) -> Dict(Atom, Dynamic)

// Likewise insert a nested map value without coercing it through `Dynamic`.
@external(erlang, "maps", "put")
fn put_map(
  key: Atom,
  value: Dict(Atom, Dynamic),
  map: Dict(Atom, Dynamic),
) -> Dict(Atom, Dynamic)

@external(erlang, "webtransport", "connect")
fn ffi_connect(
  host: String,
  port: Int,
  path: BitArray,
  opts: Dict(Atom, Dynamic),
) -> Result(Dynamic, WtError)

// --- streams --------------------------------------------------------------

/// Open a new stream on the session, returning its id.
pub fn open_stream(
  session: Session,
  stream_type: StreamType,
) -> Result(StreamId, WtError) {
  ffi_open_stream(session.reference, type_atom(stream_type))
}

@external(erlang, "webtransport", "open_stream")
fn ffi_open_stream(
  session: Dynamic,
  stream_type: Atom,
) -> Result(StreamId, WtError)

/// Send `data` on `stream`.
pub fn send(
  session: Session,
  stream: StreamId,
  data: BitArray,
) -> Result(Nil, WtError) {
  unit_result(ffi_send(session.reference, stream, data))
}

@external(erlang, "webtransport", "send")
fn ffi_send(session: Dynamic, stream: StreamId, data: BitArray) -> Dynamic

/// Send `data` on `stream` and half-close it (send FIN).
pub fn send_with_fin(
  session: Session,
  stream: StreamId,
  data: BitArray,
) -> Result(Nil, WtError) {
  unit_result(ffi_send_fin(session.reference, stream, data, atom.create("fin")))
}

@external(erlang, "webtransport", "send")
fn ffi_send_fin(
  session: Dynamic,
  stream: StreamId,
  data: BitArray,
  fin: Atom,
) -> Dynamic

/// Gracefully close a stream (send FIN).
pub fn close_stream(
  session: Session,
  stream: StreamId,
) -> Result(Nil, WtError) {
  unit_result(ffi_close_stream(session.reference, stream))
}

@external(erlang, "webtransport", "close_stream")
fn ffi_close_stream(session: Dynamic, stream: StreamId) -> Dynamic

/// Abruptly reset a stream with an application error code.
pub fn reset_stream(
  session: Session,
  stream: StreamId,
  error_code: Int,
) -> Result(Nil, WtError) {
  unit_result(ffi_reset_stream(session.reference, stream, error_code))
}

@external(erlang, "webtransport", "reset_stream")
fn ffi_reset_stream(
  session: Dynamic,
  stream: StreamId,
  error_code: Int,
) -> Dynamic

/// Ask the peer to stop sending on a stream.
pub fn stop_sending(
  session: Session,
  stream: StreamId,
  error_code: Int,
) -> Result(Nil, WtError) {
  unit_result(ffi_stop_sending(session.reference, stream, error_code))
}

@external(erlang, "webtransport", "stop_sending")
fn ffi_stop_sending(
  session: Dynamic,
  stream: StreamId,
  error_code: Int,
) -> Dynamic

// --- datagrams ------------------------------------------------------------

/// Send an unreliable datagram. Errors with `datagram_too_large` if `data`
/// exceeds the transport limit (65527 bytes h3, 65471 bytes h2).
pub fn send_datagram(session: Session, data: BitArray) -> Result(Nil, WtError) {
  unit_result(ffi_send_datagram(session.reference, data))
}

@external(erlang, "webtransport", "send_datagram")
fn ffi_send_datagram(session: Dynamic, data: BitArray) -> Dynamic

// --- session lifecycle ----------------------------------------------------

/// Signal that no new streams will be opened on this session.
pub fn drain_session(session: Session) -> Nil {
  discard(ffi_drain_session(session.reference))
}

@external(erlang, "webtransport", "drain_session")
fn ffi_drain_session(session: Dynamic) -> Dynamic

/// Close the session gracefully (error code 0, empty reason).
pub fn close_session(session: Session) -> Nil {
  discard(ffi_close_session(session.reference))
}

@external(erlang, "webtransport", "close_session")
fn ffi_close_session(session: Dynamic) -> Dynamic

/// Close the session with an application error code.
pub fn close_session_with_code(session: Session, error_code: Int) -> Nil {
  discard(ffi_close_session_code(session.reference, error_code))
}

@external(erlang, "webtransport", "close_session")
fn ffi_close_session_code(session: Dynamic, error_code: Int) -> Dynamic

/// Close the session with an application error code and a reason phrase.
/// Errors with `reason_too_long` if `reason` exceeds 1024 bytes.
pub fn close_session_with_reason(
  session: Session,
  error_code: Int,
  reason: BitArray,
) -> Result(Nil, WtError) {
  unit_result(ffi_close_session_reason(session.reference, error_code, reason))
}

@external(erlang, "webtransport", "close_session")
fn ffi_close_session_reason(
  session: Dynamic,
  error_code: Int,
  reason: BitArray,
) -> Dynamic

// --- introspection --------------------------------------------------------

/// Session counters and flow-control state: `transport`, `stream_count`,
/// `local_max_data`, `remote_max_data`, `bytes_sent`, `bytes_received`, … (see
/// `webtransport:session_info/1`).
pub fn session_info(session: Session) -> Result(Dict(Atom, Dynamic), WtError) {
  ffi_session_info(session.reference)
}

@external(erlang, "webtransport", "session_info")
fn ffi_session_info(session: Dynamic) -> Result(Dict(Atom, Dynamic), WtError)

/// Whether the session's connection negotiated 0-RTT early data.
pub fn early_data_accepted(session: Session) -> EarlyData {
  let raw = ffi_early_data_accepted(session.reference)
  case decode.run(raw, decode.bool) {
    Ok(True) -> Accepted
    Ok(False) -> Rejected
    Error(_) ->
      case decode.run(raw, atom.decoder()) {
        Ok(value) ->
          case atom.to_string(value) {
            "not_supported" -> NotSupported
            _ -> Unknown
          }
        Error(_) -> Unknown
      }
  }
}

@external(erlang, "webtransport", "early_data_accepted")
fn ffi_early_data_accepted(session: Dynamic) -> Dynamic
