//// Pure-Gleam bridge that implements the Erlang `webtransport_handler`
//// behaviour. The Erlang session process calls these callbacks; each one
//// forwards the event to the owner pid as a raw `{webtransport, Session,
//// Event}` tuple — exactly the wire format the library's own client handler
//// uses — so `glwebtransport/message` decodes both client and server paths
//// identically.
////
//// This module is wired in by `glwebtransport/server` via its compiled module
//// atom (`glwebtransport@forwarder`); it is never imported as Gleam. The owner
//// drives its session through the `glwebtransport` session API, so callbacks
//// only ever return `Ok(state)` (Erlang `{ok, State}`).

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import glwebtransport
import glwebtransport/options.{type OriginCheck, Accept, Reject}
import glwebtransport/server.{type Handler}

/// Handler state: the owner pid and the raw session pid (kept so every event
/// can be tagged with the session at tuple index 1). Opaque — the Erlang
/// session only ever round-trips it back through the callbacks.
pub opaque type State {
  State(owner: Pid, session: Dynamic)
}

@internal
pub fn init(
  session: Dynamic,
  request: Dynamic,
  opts: Dynamic,
) -> Result(State, Dynamic) {
  let handler = get_handler(atom.create("owner_fn"), opts)
  let resolved =
    handler(
      glwebtransport.from_reference(session),
      glwebtransport.decode_request(request),
    )
  case resolved {
    Ok(owner) -> {
      let state = State(owner, session)
      forward(state, two_tuple("connected", request))
      Ok(state)
    }
    Error(Nil) -> Error(atom.to_dynamic(atom.create("rejected")))
  }
}

@internal
pub fn handle_stream(
  stream: Dynamic,
  stream_type: Dynamic,
  data: Dynamic,
  state: State,
) -> Result(State, Dynamic) {
  forward(state, stream_event("stream", stream, stream_type, data))
  Ok(state)
}

@internal
pub fn handle_stream_fin(
  stream: Dynamic,
  stream_type: Dynamic,
  data: Dynamic,
  state: State,
) -> Result(State, Dynamic) {
  forward(state, stream_event("stream_fin", stream, stream_type, data))
  Ok(state)
}

@internal
pub fn handle_datagram(data: Dynamic, state: State) -> Result(State, Dynamic) {
  forward(state, two_tuple("datagram", data))
  Ok(state)
}

@internal
pub fn handle_stream_closed(
  stream: Dynamic,
  reason: Dynamic,
  state: State,
) -> Result(State, Dynamic) {
  forward(state, three_tuple("stream_closed", stream, reason))
  Ok(state)
}

@internal
pub fn terminate(_reason: Dynamic, state: State) -> Nil {
  forward(state, atom.to_dynamic(atom.create("closed")))
  Nil
}

@internal
pub fn origin_check(headers: Dynamic, opts: Dynamic) -> Dynamic {
  let origin = get_origin(atom.create("origin_fn"), opts, accept_all)
  case origin(decode_headers(headers)) {
    Accept -> atom.to_dynamic(atom.create("accept"))
    Reject(status, reason) ->
      dynamic.array([
        atom.to_dynamic(atom.create("reject")),
        dynamic.int(status),
        dynamic.bit_array(reason),
      ])
  }
}

fn accept_all(_headers: List(#(BitArray, BitArray))) -> options.OriginDecision {
  Accept
}

// --- forwarding -----------------------------------------------------------

fn forward(state: State, event: Dynamic) -> Nil {
  let _ =
    send_event(state.owner, #(
      atom.to_dynamic(atom.create("webtransport")),
      state.session,
      event,
    ))
  Nil
}

@external(erlang, "erlang", "send")
fn send_event(owner: Pid, message: #(Dynamic, Dynamic, Dynamic)) -> Dynamic

fn stream_event(
  tag: String,
  stream: Dynamic,
  stream_type: Dynamic,
  data: Dynamic,
) -> Dynamic {
  dynamic.array([atom.to_dynamic(atom.create(tag)), stream, stream_type, data])
}

fn two_tuple(tag: String, value: Dynamic) -> Dynamic {
  dynamic.array([atom.to_dynamic(atom.create(tag)), value])
}

fn three_tuple(tag: String, first: Dynamic, second: Dynamic) -> Dynamic {
  dynamic.array([atom.to_dynamic(atom.create(tag)), first, second])
}

// --- handler-opts access --------------------------------------------------

@external(erlang, "maps", "get")
fn get_handler(key: Atom, opts: Dynamic) -> Handler

@external(erlang, "maps", "get")
fn get_origin(key: Atom, opts: Dynamic, default: OriginCheck) -> OriginCheck

fn decode_headers(raw: Dynamic) -> List(#(BitArray, BitArray)) {
  case decode.run(raw, decode.list(header_decoder())) {
    Ok(headers) -> headers
    Error(_) -> []
  }
}

fn header_decoder() -> decode.Decoder(#(BitArray, BitArray)) {
  use key <- decode.field(0, decode.bit_array)
  use value <- decode.field(1, decode.bit_array)
  decode.success(#(key, value))
}
