# glwebtransport

Native [Gleam](https://gleam.run) bindings for
[erlang-webtransport](https://github.com/benoitc/erlang-webtransport) —
WebTransport over HTTP/3 ([draft-15](https://datatracker.ietf.org/doc/html/draft-ietf-webtrans-http3))
and HTTP/2 ([draft-14](https://datatracker.ietf.org/doc/html/draft-ietf-webtrans-http2)).

These bindings wrap the `webtransport` Erlang application in a type-safe Gleam
API: typed option builders, an opaque session handle, a typed `Message` union
for the events a session delivers to its owner process, and a `gleam_otp` actor
layer. WebTransport rides on QUIC, so this package layers on
[`glquic`](https://github.com/benoitc/erlang_quic) and reuses its QUIC-level
types (`StreamId`, `Address`, error reasons) rather than redefining them.

## Installation

```toml
# gleam.toml
[dependencies]
glwebtransport = ">= 0.1.0"
```

`glwebtransport` depends on the `webtransport` Hex package, which Gleam compiles
automatically via rebar3, and on `glquic`. Requires Erlang/OTP 26+.

## Modules

| Module                      | Purpose                                                          |
| --------------------------- | --------------------------------------------------------------- |
| `glwebtransport`            | Connect, streams, datagrams, session lifecycle, 0-RTT           |
| `glwebtransport/server`     | Start/stop named listeners and query them                       |
| `glwebtransport/message`    | Decode session events into a typed `Message`                    |
| `glwebtransport/options`    | Typed builders for connect / listener / accept option maps      |
| `glwebtransport/actor`      | Own a session in a `gleam_otp` actor (typed state + handler)    |
| `glwebtransport/embed`      | Embed WebTransport into an existing HTTP/3 or HTTP/2 server      |
| `glwebtransport/error`      | Application ↔ QUIC error-code mapping (`wt_error`)              |
| `glwebtransport/capsule/h3` | Low-level HTTP/3 capsule codec                                   |
| `glwebtransport/capsule/h2` | Low-level HTTP/2 capsule codec                                   |

## Client

```gleam
import gleam/erlang/process
import glwebtransport
import glwebtransport/message
import glwebtransport/options

pub fn main() {
  let assert Ok(_) = glwebtransport.ensure_started()

  let config =
    options.connect_config()
    |> options.with_transport(options.H3)
    |> options.with_verify(options.VerifyNone)

  let assert Ok(session) =
    glwebtransport.connect(
      "localhost",
      4433,
      <<"/echo">>,
      config,
      process.self(),
    )

  let assert Ok(stream) =
    glwebtransport.open_stream(session, glwebtransport.Bidi)
  let assert Ok(Nil) = glwebtransport.send(session, stream, <<"hello">>)

  read(session, stream)
  glwebtransport.close_session(session)
}

fn read(session, stream) {
  case message.receive(5000) {
    Ok(message.StreamData(_, s, _type, _data)) if s == stream -> Nil
    Ok(message.SessionClosed(_)) | Error(Nil) -> Nil
    Ok(_) -> read(session, stream)
  }
}
```

## Server

A listener is configured with a transport, port, certificate and key, plus a
handler that returns the pid that owns each new session. All `message` events
flow to that pid.

```gleam
import gleam/erlang/atom
import gleam/erlang/process
import glwebtransport
import glwebtransport/message
import glwebtransport/options
import glwebtransport/server

pub fn start() {
  let assert Ok(_) = glwebtransport.ensure_started()

  let config =
    options.listener_config()
    |> options.listener_transport(options.H3)
    |> options.listener_port(4433)
    |> options.listener_certfile("cert.pem")
    |> options.listener_keyfile("key.pem")

  server.start_listener(atom.create("echo"), config, fn(session, _request) {
    Ok(process.spawn(fn() { echo_loop(session) }))
  })
}

fn echo_loop(session) {
  case message.receive(60_000) {
    Ok(message.StreamData(_, stream, _type, data)) -> {
      let _ = glwebtransport.send(session, stream, data)
      echo_loop(session)
    }
    Ok(message.SessionClosed(_)) | Error(Nil) -> Nil
    Ok(_) -> echo_loop(session)
  }
}
```

Restrict which origins may connect with `server.start_listener_with_origin`,
returning `options.Accept` or `options.Reject(status, reason)` per CONNECT
request. By default every origin is accepted.

## The message model

A session is owned by a process (the `owner` passed to `connect`, or the pid a
listener's handler returns). Events arrive as raw `{webtransport, Session,
Event}` tuples in that process's mailbox; `glwebtransport/message` decodes them
into the typed `Message` union (`Connected`, `StreamData`, `StreamFin`,
`Datagram`, `StreamClosed`, `SessionClosed`).

`message.selector()` returns a `gleam/erlang/process.Selector(Message)` you can
merge with other selectors if a process waits on more than one source;
`message.receive(timeout)` is the convenience shortcut.

## Managed sessions (gleam_otp)

Instead of hand-rolling a receive loop, `glwebtransport/actor` runs a session
inside a [gleam_otp](https://hexdocs.pm/gleam_otp) actor — typed state plus an
event handler. It is built on `message.selector()`, so it composes with the rest
of your supervision tree; the raw API above remains available.

Server — one actor per session (`actor.handler` plugs into `start_listener`):

```gleam
import glwebtransport
import glwebtransport/actor
import glwebtransport/message
import glwebtransport/server

server.start_listener(name, config, actor.handler(
  fn(session, _request) { session },
  fn(session, msg) {
    case msg {
      message.StreamData(_, stream, _type, data) -> {
        let _ = glwebtransport.send(session, stream, data)
        actor.continue(session)
      }
      message.SessionClosed(_) -> actor.stop()
      _ -> actor.continue(session)
    }
  },
))
```

Client — the session is owned by a fresh actor from the first event:

```gleam
let assert Ok(#(session, _actor)) =
  actor.connect("localhost", 4433, <<"/echo">>, config, Nil, fn(state, msg) {
    // handle StreamData / Datagram / SessionClosed / ...
    actor.continue(state)
  })
```

## Embedding in an HTTP server

If you already run a `quic_h3` or `h2` server, `glwebtransport/embed` upgrades a
specific CONNECT request into a session — the WebSocket-upgrade pattern. Merge
`embed.h3_settings()` / `embed.h2_settings()` into your server config, then call
`embed.accept(conn, stream_id, headers, config, handler)` from your request
callback. The connection handle is passed through as an opaque `Dynamic`.

## Mapping to the Erlang API

This is a thin, faithful wrapper over `webtransport.erl`. Notable conventions:

- Binaries (paths, certificates, payloads, datagrams) are `BitArray`.
- `ok | {error, Reason}` becomes `Result(Nil, Dynamic)`; `{ok, X} | {error,
  Reason}` becomes `Result(X, Dynamic)`. The error `Reason` is left as
  `Dynamic` — decode it with `gleam/dynamic/decode` if you need it.
- QUIC-level types (`StreamId`, `Address`) and error reasons are reused from
  `glquic`.
- Arbitrary terms with no natural Gleam type (session info, session tickets,
  IP-address tuples) are exposed as `Dynamic` / `Dict(Atom, Dynamic)`.
- The server bridges the Erlang `webtransport_handler` behaviour to the message
  model with a pure-Gleam forwarder module — there is no hand-written Erlang
  glue in this package.

## Development

```sh
gleam test     # unit tests + an end-to-end h3 echo roundtrip
gleam format   # format
gleam docs build
```

The echo test generates a throwaway self-signed certificate with `openssl`, so
that binary must be on `PATH` to run the test suite.

## License

Apache-2.0, matching erlang-webtransport.
