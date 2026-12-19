//// Typed decoding of the asynchronous events a WebTransport session delivers
//// to its owner process.
////
//// Both the client (the library's default handler) and the server (this
//// package's forwarder) send raw Erlang `{webtransport, Session, Event}`
//// tuples to the owner's mailbox. Build a [`selector`](#selector) (or call
//// [`receive`](#receive)) to read them as a typed [`Message`](#Message):
////
//// ```gleam
//// fn loop(session) {
////   case message.receive(5000) {
////     Ok(message.StreamData(_, stream, _type, data)) -> {
////       let _ = glwebtransport.send(session, stream, data)
////       loop(session)
////     }
////     Ok(message.SessionClosed(_)) | Error(Nil) -> Nil
////     Ok(_) -> loop(session)
////   }
//// }
//// ```
////
//// For `gleam_otp` actors, compose [`selector`](#selector) into the actor's
//// selector — see `glwebtransport/actor`.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/process.{type Selector}
import glwebtransport.{
  type Request, type Session, type StreamId, type StreamType, Bidi, Uni,
}

/// Why a stream closed, as delivered with [`StreamClosed`](#Message).
pub type StreamCloseReason {
  /// The peer finished the stream (received FIN).
  ClosedNormal
  /// The peer reset the stream with an application error code.
  Reset(error_code: Int)
  /// An internal error closed the stream; `reason` is the raw term.
  StreamError(reason: Dynamic)
  /// The peer asked us to stop sending with an application error code.
  PeerStopSending(error_code: Int)
}

/// An event from a WebTransport session. `UnknownMessage` carries any tuple
/// that doesn't match a known event, so a receive loop never crashes on an
/// unexpected message.
pub type Message {
  /// A session was established (delivered to server-side owners). Carries the
  /// CONNECT request.
  Connected(session: Session, request: Request)
  /// Application data arrived on a stream.
  StreamData(
    session: Session,
    stream: StreamId,
    stream_type: StreamType,
    data: BitArray,
  )
  /// Application data arrived with the FIN flag (last data on the stream).
  StreamFin(
    session: Session,
    stream: StreamId,
    stream_type: StreamType,
    data: BitArray,
  )
  /// An unreliable datagram arrived.
  Datagram(session: Session, data: BitArray)
  /// A stream closed or was reset by the peer.
  StreamClosed(session: Session, stream: StreamId, reason: StreamCloseReason)
  /// The session terminated.
  SessionClosed(session: Session)
  /// A `{webtransport, _, _}` tuple that didn't match any known event.
  UnknownMessage(raw: Dynamic)
}

/// A selector that turns `{webtransport, Session, Event}` mailbox messages into
/// typed [`Message`](#Message) values. Add it to a larger selector, or just use
/// [`receive`](#receive).
pub fn selector() -> Selector(Message) {
  process.new_selector()
  |> process.select_record(atom.create("webtransport"), 2, decode_message)
}

/// Wait up to `timeout` milliseconds for the next session event. Returns
/// `Error(Nil)` on timeout.
pub fn receive(timeout: Int) -> Result(Message, Nil) {
  process.selector_receive(selector(), timeout)
}

fn decode_message(message: Dynamic) -> Message {
  let session = glwebtransport.from_reference(element(message, 1))
  let event = element(message, 2)
  case decode.run(event, atom.decoder()) {
    // A bare atom event: the only one is `closed`.
    Ok(name) ->
      case atom.to_string(name) {
        "closed" -> SessionClosed(session)
        _ -> UnknownMessage(message)
      }
    // A tagged tuple event: dispatch on its first element.
    Error(_) ->
      case decode.run(event, decode.at([0], atom.decoder())) {
        Ok(tag) -> dispatch(atom.to_string(tag), session, event, message)
        Error(_) -> UnknownMessage(message)
      }
  }
}

fn dispatch(
  tag: String,
  session: Session,
  event: Dynamic,
  raw: Dynamic,
) -> Message {
  case tag {
    "connected" ->
      run_or_unknown(event, raw, {
        use request <- decode.field(1, decode.dynamic)
        decode.success(Connected(
          session,
          glwebtransport.decode_request(request),
        ))
      })
    "stream" ->
      stream_message(event, raw, fn(id, stream_type, data) {
        StreamData(session, id, stream_type, data)
      })
    "stream_fin" ->
      stream_message(event, raw, fn(id, stream_type, data) {
        StreamFin(session, id, stream_type, data)
      })
    "datagram" -> one_bits(event, raw, fn(data) { Datagram(session, data) })
    "stream_closed" ->
      run_or_unknown(event, raw, {
        use id <- decode.field(1, decode.int)
        decode.success(StreamClosed(
          session,
          id,
          close_reason(element(event, 2)),
        ))
      })
    _ -> UnknownMessage(raw)
  }
}

fn stream_message(
  event: Dynamic,
  raw: Dynamic,
  build: fn(StreamId, StreamType, BitArray) -> Message,
) -> Message {
  let decoder = {
    use id <- decode.field(1, decode.int)
    use type_name <- decode.field(2, atom.decoder())
    use data <- decode.field(3, decode.bit_array)
    decode.success(#(id, stream_type(atom.to_string(type_name)), data))
  }
  case decode.run(event, decoder) {
    Ok(#(id, stream_type, data)) -> build(id, stream_type, data)
    Error(_) -> UnknownMessage(raw)
  }
}

fn stream_type(name: String) -> StreamType {
  case name {
    "uni" -> Uni
    _ -> Bidi
  }
}

fn close_reason(raw: Dynamic) -> StreamCloseReason {
  case decode.run(raw, atom.decoder()) {
    Ok(name) ->
      case atom.to_string(name) {
        "normal" -> ClosedNormal
        _ -> StreamError(raw)
      }
    Error(_) ->
      case decode.run(raw, decode.at([0], atom.decoder())) {
        Ok(tag) ->
          case atom.to_string(tag) {
            "reset" -> reason_code(raw, Reset)
            "stop_sending" -> reason_code(raw, PeerStopSending)
            "error" -> StreamError(element(raw, 1))
            _ -> StreamError(raw)
          }
        Error(_) -> StreamError(raw)
      }
  }
}

fn reason_code(
  raw: Dynamic,
  build: fn(Int) -> StreamCloseReason,
) -> StreamCloseReason {
  case decode.run(raw, decode.at([1], decode.int)) {
    Ok(code) -> build(code)
    Error(_) -> StreamError(raw)
  }
}

// --- decode helpers -------------------------------------------------------

fn element(data: Dynamic, index: Int) -> Dynamic {
  case decode.run(data, decode.at([index], decode.dynamic)) {
    Ok(value) -> value
    Error(_) -> data
  }
}

fn run_or_unknown(
  event: Dynamic,
  raw: Dynamic,
  decoder: decode.Decoder(Message),
) -> Message {
  case decode.run(event, decoder) {
    Ok(message) -> message
    Error(_) -> UnknownMessage(raw)
  }
}

fn one_bits(
  event: Dynamic,
  raw: Dynamic,
  build: fn(BitArray) -> Message,
) -> Message {
  case decode.run(event, decode.at([1], decode.bit_array)) {
    Ok(data) -> build(data)
    Error(_) -> UnknownMessage(raw)
  }
}
