//// WebTransport listener management: start and stop named listeners, and query
//// them.
////
//// A listener is configured with `glwebtransport/options.listener_config`
//// (transport, port, certificate, …) and a `handler` callback. The handler is
//// invoked for each new session with the session and its CONNECT request; it
//// returns the pid of the process that will own the session (typically freshly
//// spawned, or a `gleam_otp` actor — see `glwebtransport/actor`), or
//// `Error(Nil)` to refuse. All `glwebtransport/message` events then flow to
//// that pid.
////
//// ```gleam
//// let config =
////   options.listener_config()
////   |> options.listener_transport(options.H3)
////   |> options.listener_port(4433)
////   |> options.listener_certfile("cert.pem")
////   |> options.listener_keyfile("key.pem")
//// let assert Ok(_) =
////   server.start_listener(atom.create("my_server"), config, fn(session, _req) {
////     Ok(process.spawn(fn() { owner_loop(session) }))
////   })
//// ```

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}
import gleam/option.{type Option, None, Some}
import glquic
import glwebtransport.{type Request, type Session, type WtError}
import glwebtransport/options.{type ListenerConfig, type OriginCheck}

/// An opaque handle to a running listener (its supervisor pid at runtime).
pub opaque type Listener {
  Listener(reference: Dynamic)
}

/// A per-session handler: given a new session and its CONNECT request, return
/// the pid of the process that will own it, or `Error(Nil)` to refuse the
/// session.
pub type Handler =
  fn(Session, Request) -> Result(Pid, Nil)

// The forwarder Gleam module compiles to this Erlang module atom; it
// implements the `webtransport_handler` behaviour and forwards events to the
// owner pid the `Handler` returns.
const forwarder_module = "glwebtransport@forwarder"

// `maps:put/3`, typed to insert a `Handler` fun / `OriginCheck` fun / nested
// map without coercing through `Dynamic`.
@external(erlang, "maps", "put")
fn put_handler(
  key: Atom,
  handler: Handler,
  map: Dict(Atom, Dynamic),
) -> Dict(Atom, Dynamic)

@external(erlang, "maps", "put")
fn put_origin(
  key: Atom,
  origin: OriginCheck,
  map: Dict(Atom, Dynamic),
) -> Dict(Atom, Dynamic)

@external(erlang, "maps", "put")
fn put_map(
  key: Atom,
  value: Dict(Atom, Dynamic),
  map: Dict(Atom, Dynamic),
) -> Dict(Atom, Dynamic)

/// Inject the forwarder module + per-session handler (and optional origin
/// policy) into an option map. Package-internal: shared by `start_listener` and
/// `glwebtransport/embed.accept`.
@internal
pub fn inject_handler(
  base: Dict(Atom, Dynamic),
  handler: Handler,
  origin: Option(OriginCheck),
) -> Dict(Atom, Dynamic) {
  let handler_opts = put_handler(atom.create("owner_fn"), handler, dict.new())
  let handler_opts = case origin {
    Some(check) -> put_origin(atom.create("origin_fn"), check, handler_opts)
    None -> handler_opts
  }
  let opts =
    dict.insert(
      base,
      atom.create("handler"),
      atom.to_dynamic(atom.create(forwarder_module)),
    )
  put_map(atom.create("handler_opts"), handler_opts, opts)
}

/// Start a named listener. The `Handler` accepts every origin; use
/// [`start_listener_with_origin`](#start_listener_with_origin) to restrict.
pub fn start_listener(
  name: Atom,
  config: ListenerConfig,
  handler: Handler,
) -> Result(Listener, WtError) {
  wrap(ffi_start_listener(
    name,
    inject_handler(options.listener_to_map(config), handler, None),
  ))
}

/// Start a named listener with an origin policy applied to each CONNECT request
/// before the handler runs.
pub fn start_listener_with_origin(
  name: Atom,
  config: ListenerConfig,
  handler: Handler,
  origin: OriginCheck,
) -> Result(Listener, WtError) {
  wrap(ffi_start_listener(
    name,
    inject_handler(options.listener_to_map(config), handler, Some(origin)),
  ))
}

fn wrap(result: Result(Dynamic, WtError)) -> Result(Listener, WtError) {
  case result {
    Ok(reference) -> Ok(Listener(reference))
    Error(reason) -> Error(reason)
  }
}

@external(erlang, "webtransport", "start_listener")
fn ffi_start_listener(
  name: Atom,
  opts: Dict(Atom, Dynamic),
) -> Result(Dynamic, WtError)

/// Stop a named listener.
pub fn stop_listener(name: Atom) -> Result(Nil, WtError) {
  glwebtransport.unit_result(ffi_stop_listener(name))
}

@external(erlang, "webtransport", "stop_listener")
fn ffi_stop_listener(name: Atom) -> Dynamic

/// The names of all active listeners.
@external(erlang, "webtransport", "listeners")
pub fn listeners() -> List(Atom)

/// Metadata about a named listener: `transport`, `port`, `handler`, ….
@external(erlang, "webtransport", "listener_info")
pub fn listener_info(name: Atom) -> Result(Dict(Atom, Dynamic), WtError)

/// The bound `#(ip, port)` of a named listener.
@external(erlang, "webtransport", "listener_sockname")
pub fn listener_sockname(name: Atom) -> Result(glquic.Address, WtError)
