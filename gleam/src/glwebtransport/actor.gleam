//// Own a WebTransport session inside a [gleam_otp](https://hexdocs.pm/gleam_otp)
//// actor — typed state plus an event handler — instead of a hand-rolled
//// `process.spawn` + `glwebtransport/message.receive` loop.
////
//// This is a thin layer over `glwebtransport/message.selector()`: the actor
//// installs that selector so each `{webtransport, Session, Event}` mailbox
//// message is delivered to the handler as a typed
//// `glwebtransport/message.Message`. The raw API stays available; use whichever
//// fits.
////
//// ## Server
////
//// ```gleam
//// server.start_listener(name, config, actor.handler(
////   fn(_session, _request) { 0 },
////   fn(count, msg) {
////     case msg {
////       message.StreamData(session, stream, _type, data) -> {
////         let _ = glwebtransport.send(session, stream, data)
////         actor.continue(count + 1)
////       }
////       message.SessionClosed(_) -> actor.stop()
////       _ -> actor.continue(count)
////     }
////   },
//// ))
//// ```
////
//// ## Client
////
//// ```gleam
//// let assert Ok(#(session, _actor)) =
////   actor.connect("localhost", 4433, <<"/echo">>, config, Nil, fn(state, msg) {
////     // handle StreamData / Datagram / SessionClosed / ...
////     actor.continue(state)
////   })
//// ```

import gleam/erlang/process.{type Subject}
import gleam/otp/actor as otp
import glwebtransport.{type Session, type WtError}
import glwebtransport/message.{type Message}
import glwebtransport/options.{type ConnectConfig}
import glwebtransport/server.{type Handler}

/// A handler result: continue with new state, or stop. A thin alias over
/// gleam_otp's `Next`, fixed to the WebTransport `Message` type.
pub type Next(state) =
  otp.Next(state, Message)

/// Continue with updated state.
pub fn continue(state: state) -> Next(state) {
  otp.continue(state)
}

/// Stop the session actor normally.
pub fn stop() -> Next(state) {
  otp.stop()
}

/// Stop the session actor with an error reason.
pub fn stop_abnormal(reason: String) -> Next(state) {
  otp.stop_abnormal(reason)
}

/// Why [`connect`](#connect) failed: the WebTransport connect or the actor
/// start.
pub type ConnectError {
  ConnectFailed(WtError)
  ActorFailed(otp.StartError)
}

/// Start an actor that will own a WebTransport session. It receives every
/// session event as a `Message` and handles it with `on_message`. The returned
/// `Started.pid` is what must own the session — [`handler`](#handler) and
/// [`connect`](#connect) wire that up for you.
pub fn start(
  state: state,
  on_message: fn(state, Message) -> Next(state),
) -> Result(otp.Started(Subject(Message)), otp.StartError) {
  otp.new_with_initialiser(5000, fn(subject) {
    // `selecting` overwrites the default subject selector, so re-add the
    // subject alongside the WebTransport event selector.
    let selector =
      message.selector()
      |> process.select(subject)
    otp.initialised(state)
    |> otp.selecting(selector)
    |> otp.returning(subject)
    |> Ok
  })
  |> otp.on_message(on_message)
  |> otp.start
}

/// Adapt a per-session behaviour into a `glwebtransport/server` handler: each
/// accepted session is owned by its own actor. `init` builds the starting state
/// from the session and its CONNECT request.
pub fn handler(
  init: fn(Session, glwebtransport.Request) -> state,
  on_message: fn(state, Message) -> Next(state),
) -> Handler {
  fn(session, request) {
    case start(init(session, request), on_message) {
      Ok(started) -> Ok(started.pid)
      Error(_) -> Error(Nil)
    }
  }
}

/// Connect a client whose session is owned by a freshly started actor. The
/// actor is the owner from the first event, so it observes everything the
/// session delivers. Returns the session handle (use it to open streams / send)
/// and the actor.
pub fn connect(
  host: String,
  port: Int,
  path: BitArray,
  config: ConnectConfig,
  state: state,
  on_message: fn(state, Message) -> Next(state),
) -> Result(#(Session, otp.Started(Subject(Message))), ConnectError) {
  case start(state, on_message) {
    Error(err) -> Error(ActorFailed(err))
    Ok(started) ->
      case glwebtransport.connect(host, port, path, config, started.pid) {
        Ok(session) -> Ok(#(session, started))
        Error(err) -> {
          process.send_exit(started.pid)
          Error(ConnectFailed(err))
        }
      }
  }
}
