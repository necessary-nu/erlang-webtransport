//// Typed builders for WebTransport client, listener and accept option maps.
////
//// The Erlang `webtransport` API takes options as `#{atom() => term()}` maps.
//// A Gleam `Dict(Atom, Dynamic)` *is* exactly that map at runtime, so these
//// builders accumulate entries into a dict — each value built with the
//// matching `gleam/dynamic` constructor (or `atom.to_dynamic` for enum atoms),
//// and callback funs inserted via the OTP `maps:put/3` BIF. Start from
//// [`connect_config`](#connect_config) / [`listener_config`](#listener_config)
//// / [`accept_config`](#accept_config) and pipe `with_*` setters.
////
//// ```gleam
//// let config =
////   options.connect_config()
////   |> options.with_verify(False)
////   |> options.with_transport(options.H3)
//// ```

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom.{type Atom}
import gleam/list
import gleam/option.{type Option, None, Some}

/// Opaque client connect options. Build with [`connect_config`](#connect_config).
pub opaque type ConnectConfig {
  ConnectConfig(opts: Dict(Atom, Dynamic))
}

/// Opaque listener options. Build with [`listener_config`](#listener_config).
pub opaque type ListenerConfig {
  ListenerConfig(opts: Dict(Atom, Dynamic))
}

/// Opaque `accept/4` options. Build with [`accept_config`](#accept_config).
pub opaque type AcceptConfig {
  AcceptConfig(opts: Dict(Atom, Dynamic))
}

/// WebTransport transport: HTTP/2 or HTTP/3.
pub type Transport {
  H2
  H3
}

/// Address family.
pub type Family {
  Inet
  Inet6
  Any
}

/// Server-certificate verification policy (client).
pub type Verify {
  VerifyPeer
  VerifyNone
}

/// HTTP/3 WebTransport draft selection.
pub type CompatMode {
  Latest
  LegacyBrowserCompat
  Auto
}

/// A certificate selected by an SNI callback: the leaf DER, its private-key
/// term, and any intermediate DERs.
pub type SniCert {
  SniCert(cert: BitArray, key: Dynamic, cert_chain: List(BitArray))
}

/// A server's decision about an incoming CONNECT request's origin.
pub type OriginDecision {
  Accept
  Reject(status: Int, reason: BitArray)
}

/// An SNI callback: chooses a certificate for the ClientHello server name
/// (`None` when the client sent no SNI).
pub type SniCallback =
  fn(Option(BitArray)) -> Result(SniCert, Dynamic)

/// An origin policy: decides whether to accept a CONNECT request given its
/// headers.
pub type OriginCheck =
  fn(List(#(BitArray, BitArray))) -> OriginDecision

fn transport_atom(transport: Transport) -> Atom {
  case transport {
    H2 -> atom.create("h2")
    H3 -> atom.create("h3")
  }
}

fn family_atom(family: Family) -> Atom {
  case family {
    Inet -> atom.create("inet")
    Inet6 -> atom.create("inet6")
    Any -> atom.create("any")
  }
}

fn verify_atom(verify: Verify) -> Atom {
  case verify {
    VerifyPeer -> atom.create("verify_peer")
    VerifyNone -> atom.create("verify_none")
  }
}

fn compat_atom(mode: CompatMode) -> Atom {
  case mode {
    Latest -> atom.create("latest")
    LegacyBrowserCompat -> atom.create("legacy_browser_compat")
    Auto -> atom.create("auto")
  }
}

/// The Erlang atom backing a `CompatMode`. Package-internal: used by
/// `glwebtransport/embed` for `h3_settings/1`.
@internal
pub fn compat_mode_atom(mode: CompatMode) -> Atom {
  compat_atom(mode)
}

fn headers_dynamic(headers: List(#(BitArray, BitArray))) -> Dynamic {
  dynamic.list(
    list.map(headers, fn(pair) {
      let #(key, value) = pair
      dynamic.array([dynamic.bit_array(key), dynamic.bit_array(value)])
    }),
  )
}

// A Gleam fun has no `gleam/dynamic` constructor; insert it into the option
// map with the OTP `maps:put/3` BIF (typed to take the fun directly).
@external(erlang, "maps", "put")
fn put_sni(
  key: Atom,
  callback: fn(Dynamic) -> Result(Dict(Atom, Dynamic), Dynamic),
  map: Dict(Atom, Dynamic),
) -> Dict(Atom, Dynamic)

// ---------------------------------------------------------------------------
// Client connect
// ---------------------------------------------------------------------------

/// A fresh, empty client connect configuration.
pub fn connect_config() -> ConnectConfig {
  ConnectConfig(dict.new())
}

/// Set an arbitrary connect option by key name; build `value` with
/// `gleam/dynamic`.
pub fn connect_set(
  config: ConnectConfig,
  key: String,
  value: Dynamic,
) -> ConnectConfig {
  let ConnectConfig(opts) = config
  ConnectConfig(dict.insert(opts, atom.create(key), value))
}

/// Transport to connect over (default `H3`).
pub fn with_transport(
  config: ConnectConfig,
  transport: Transport,
) -> ConnectConfig {
  connect_set(config, "transport", atom.to_dynamic(transport_atom(transport)))
}

/// Server-certificate verification (default `VerifyPeer`).
pub fn with_verify(config: ConnectConfig, verify: Verify) -> ConnectConfig {
  connect_set(config, "verify", atom.to_dynamic(verify_atom(verify)))
}

/// Path to a CA certificate bundle for peer verification.
pub fn with_cacertfile(config: ConnectConfig, path: String) -> ConnectConfig {
  connect_set(config, "cacertfile", dynamic.string(path))
}

/// Client certificate path (mutual TLS).
pub fn with_certfile(config: ConnectConfig, path: String) -> ConnectConfig {
  connect_set(config, "certfile", dynamic.string(path))
}

/// Client private-key path (mutual TLS).
pub fn with_keyfile(config: ConnectConfig, path: String) -> ConnectConfig {
  connect_set(config, "keyfile", dynamic.string(path))
}

/// Extra headers on the CONNECT request.
pub fn with_headers(
  config: ConnectConfig,
  headers: List(#(BitArray, BitArray)),
) -> ConnectConfig {
  connect_set(config, "headers", headers_dynamic(headers))
}

/// Connection timeout in milliseconds (default 30000).
pub fn with_timeout(config: ConnectConfig, ms: Int) -> ConnectConfig {
  connect_set(config, "timeout", dynamic.int(ms))
}

/// HTTP/3 draft selection (default `Latest`).
pub fn with_compat_mode(
  config: ConnectConfig,
  mode: CompatMode,
) -> ConnectConfig {
  connect_set(config, "compat_mode", atom.to_dynamic(compat_atom(mode)))
}

/// Restrict the address family used to connect (h3).
pub fn with_family(config: ConnectConfig, family: Family) -> ConnectConfig {
  connect_set(config, "family", atom.to_dynamic(family_atom(family)))
}

/// Toggle RFC 8305 Happy Eyeballs for hostname connects (h3, default `True`).
pub fn with_happy_eyeballs(config: ConnectConfig, on: Bool) -> ConnectConfig {
  connect_set(config, "happy_eyeballs", dynamic.bool(on))
}

/// A 0-RTT session ticket captured from a prior connection (h3). Opaque term.
pub fn with_session_ticket(
  config: ConnectConfig,
  ticket: Dynamic,
) -> ConnectConfig {
  connect_set(config, "session_ticket", ticket)
}

/// Return the assembled option map (`#{atom() => term()}` at runtime).
pub fn connect_to_map(config: ConnectConfig) -> Dict(Atom, Dynamic) {
  let ConnectConfig(opts) = config
  opts
}

// ---------------------------------------------------------------------------
// Listener
// ---------------------------------------------------------------------------

/// A fresh, empty listener configuration. `transport`, `port`, `certfile`,
/// `keyfile` are required by `webtransport:start_listener/2` (set them with the
/// `with_*` builders); the `handler` is supplied by `glwebtransport/server`.
pub fn listener_config() -> ListenerConfig {
  ListenerConfig(dict.new())
}

/// Set an arbitrary listener option by key name; build `value` with
/// `gleam/dynamic`.
pub fn listener_set(
  config: ListenerConfig,
  key: String,
  value: Dynamic,
) -> ListenerConfig {
  let ListenerConfig(opts) = config
  ListenerConfig(dict.insert(opts, atom.create(key), value))
}

/// Transport to listen on (required).
pub fn listener_transport(
  config: ListenerConfig,
  transport: Transport,
) -> ListenerConfig {
  listener_set(config, "transport", atom.to_dynamic(transport_atom(transport)))
}

/// Port to listen on (required).
pub fn listener_port(config: ListenerConfig, port: Int) -> ListenerConfig {
  listener_set(config, "port", dynamic.int(port))
}

/// Path to the TLS certificate, PEM (required).
pub fn listener_certfile(
  config: ListenerConfig,
  path: String,
) -> ListenerConfig {
  listener_set(config, "certfile", dynamic.string(path))
}

/// Path to the TLS private key, PEM (required).
pub fn listener_keyfile(
  config: ListenerConfig,
  path: String,
) -> ListenerConfig {
  listener_set(config, "keyfile", dynamic.string(path))
}

/// Session-level flow-control window in bytes (default 1 MB).
pub fn listener_max_data(config: ListenerConfig, bytes: Int) -> ListenerConfig {
  listener_set(config, "max_data", dynamic.int(bytes))
}

/// Maximum concurrent bidirectional streams (default 100).
pub fn listener_max_streams_bidi(
  config: ListenerConfig,
  n: Int,
) -> ListenerConfig {
  listener_set(config, "max_streams_bidi", dynamic.int(n))
}

/// Maximum concurrent unidirectional streams (default 100).
pub fn listener_max_streams_uni(
  config: ListenerConfig,
  n: Int,
) -> ListenerConfig {
  listener_set(config, "max_streams_uni", dynamic.int(n))
}

/// HTTP/3 draft selection (default `Auto`).
pub fn listener_compat_mode(
  config: ListenerConfig,
  mode: CompatMode,
) -> ListenerConfig {
  listener_set(config, "compat_mode", atom.to_dynamic(compat_atom(mode)))
}

/// Restrict the listener's address family.
pub fn listener_family(
  config: ListenerConfig,
  family: Family,
) -> ListenerConfig {
  listener_set(config, "family", atom.to_dynamic(family_atom(family)))
}

/// Per-SNI certificate selection: invoked per connection with the ClientHello
/// server name. Forwarded to the underlying transport (`quic` for h3, `ssl`
/// `sni_fun` for h2).
pub fn listener_sni_callback(
  config: ListenerConfig,
  callback: SniCallback,
) -> ListenerConfig {
  let ListenerConfig(opts) = config
  ListenerConfig(put_sni(atom.create("sni_callback"), wrap_sni(callback), opts))
}

/// Return the assembled option map (`#{atom() => term()}` at runtime).
pub fn listener_to_map(config: ListenerConfig) -> Dict(Atom, Dynamic) {
  let ListenerConfig(opts) = config
  opts
}

// ---------------------------------------------------------------------------
// accept/4
// ---------------------------------------------------------------------------

/// A fresh, empty `accept/4` configuration.
pub fn accept_config() -> AcceptConfig {
  AcceptConfig(dict.new())
}

/// Set an arbitrary accept option by key name; build `value` with
/// `gleam/dynamic`.
pub fn accept_set(
  config: AcceptConfig,
  key: String,
  value: Dynamic,
) -> AcceptConfig {
  let AcceptConfig(opts) = config
  AcceptConfig(dict.insert(opts, atom.create(key), value))
}

/// Transport of the connection being upgraded (default `H3`).
pub fn accept_transport(
  config: AcceptConfig,
  transport: Transport,
) -> AcceptConfig {
  accept_set(config, "transport", atom.to_dynamic(transport_atom(transport)))
}

/// Session-level flow-control window in bytes (default 1 MB).
pub fn accept_max_data(config: AcceptConfig, bytes: Int) -> AcceptConfig {
  accept_set(config, "max_data", dynamic.int(bytes))
}

/// Maximum concurrent bidirectional streams (default 100).
pub fn accept_max_streams_bidi(config: AcceptConfig, n: Int) -> AcceptConfig {
  accept_set(config, "max_streams_bidi", dynamic.int(n))
}

/// Maximum concurrent unidirectional streams (default 100).
pub fn accept_max_streams_uni(config: AcceptConfig, n: Int) -> AcceptConfig {
  accept_set(config, "max_streams_uni", dynamic.int(n))
}

/// HTTP/3 draft selection (default `Auto`).
pub fn accept_compat_mode(
  config: AcceptConfig,
  mode: CompatMode,
) -> AcceptConfig {
  accept_set(config, "compat_mode", atom.to_dynamic(compat_atom(mode)))
}

/// Return the assembled option map (`#{atom() => term()}` at runtime).
pub fn accept_to_map(config: AcceptConfig) -> Dict(Atom, Dynamic) {
  let AcceptConfig(opts) = config
  opts
}

// ---------------------------------------------------------------------------
// SNI adapter (package-internal helper)
// ---------------------------------------------------------------------------

// Adapt a user SNI callback (typed `Option(BitArray)` in, `SniCert` out) to the
// raw Erlang shape: `fun((binary() | undefined) -> {ok, map()} | {error, _})`.
fn wrap_sni(
  callback: SniCallback,
) -> fn(Dynamic) -> Result(Dict(Atom, Dynamic), Dynamic) {
  fn(server_name: Dynamic) {
    let name = decode_server_name(server_name)
    case callback(name) {
      Ok(cert) -> Ok(sni_cert_to_map(cert))
      Error(reason) -> Error(reason)
    }
  }
}

fn decode_server_name(raw: Dynamic) -> Option(BitArray) {
  // `undefined` is an atom, not a binary, so it fails cleanly to `None`.
  case decode.run(raw, decode.bit_array) {
    Ok(name) -> Some(name)
    Error(_) -> None
  }
}

fn sni_cert_to_map(cert: SniCert) -> Dict(Atom, Dynamic) {
  let SniCert(leaf, key, chain) = cert
  dict.new()
  |> dict.insert(atom.create("cert"), dynamic.bit_array(leaf))
  |> dict.insert(atom.create("key"), key)
  |> dict.insert(
    atom.create("cert_chain"),
    dynamic.list(list.map(chain, dynamic.bit_array)),
  )
}
