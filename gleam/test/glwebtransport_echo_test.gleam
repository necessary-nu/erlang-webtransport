import gleam/erlang/atom
import gleam/erlang/process
import gleeunit/should
import glwebtransport
import glwebtransport/actor
import glwebtransport/message
import glwebtransport/options
import glwebtransport/server

@external(erlang, "glwebtransport_test_certs", "generate")
fn generate_certs() -> #(String, String)

// End-to-end over a live h3 session. The listener owns each session in a
// gleam_otp actor (via `actor.handler`) that echoes stream data back; the
// client (this test process) drives the session and reads the echo with the
// raw `message` selector. Exercises the forwarder behaviour bridge, the actor
// layer, the message selector, per-session ownership, and the session API.
pub fn echo_roundtrip_test() {
  let assert Ok(_) = glwebtransport.ensure_started()
  let #(certfile, keyfile) = generate_certs()

  let listener_config =
    options.listener_config()
    |> options.listener_transport(options.H3)
    |> options.listener_port(0)
    |> options.listener_certfile(certfile)
    |> options.listener_keyfile(keyfile)

  let echo_handler =
    actor.handler(fn(session, _request) { session }, fn(session, msg) {
      case msg {
        message.StreamData(_, stream, _type, data)
        | message.StreamFin(_, stream, _type, data) -> {
          let _ = glwebtransport.send(session, stream, <<"echo: ", data:bits>>)
          actor.continue(session)
        }
        message.SessionClosed(_) -> actor.stop()
        _ -> actor.continue(session)
      }
    })

  let name = atom.create("glwt_echo_test")
  let assert Ok(_) = server.start_listener(name, listener_config, echo_handler)
  let assert Ok(#(_ip, port)) = server.listener_sockname(name)

  let connect_config =
    options.connect_config()
    |> options.with_transport(options.H3)
    |> options.with_verify(options.VerifyNone)

  let assert Ok(session) =
    glwebtransport.connect(
      "localhost",
      port,
      <<"/echo">>,
      connect_config,
      process.self(),
    )

  let assert Ok(stream) =
    glwebtransport.open_stream(session, glwebtransport.Bidi)
  let payload = <<"hello webtransport from gleam">>
  let assert Ok(Nil) = glwebtransport.send(session, stream, payload)

  collect(stream, <<>>)
  |> should.equal(<<"echo: ", payload:bits>>)

  glwebtransport.close_session(session)
  let assert Ok(Nil) = server.stop_listener(name)
}

// Client side: accumulate data on `stream` until the echo arrives.
fn collect(stream: glwebtransport.StreamId, acc: BitArray) -> BitArray {
  case message.receive(5000) {
    Ok(message.StreamData(_, s, _type, data)) if s == stream -> <<
      acc:bits,
      data:bits,
    >>
    Ok(message.StreamFin(_, s, _type, data)) if s == stream -> <<
      acc:bits,
      data:bits,
    >>
    Ok(message.SessionClosed(_)) -> acc
    Error(Nil) -> acc
    Ok(_) -> collect(stream, acc)
  }
}
