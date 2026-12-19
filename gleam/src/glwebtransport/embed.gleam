//// Embed WebTransport into an existing HTTP/3 or HTTP/2 server.
////
//// Your server owns the listener and routing; [`accept`](#accept) upgrades a
//// specific CONNECT request into a WebTransport session — the WebSocket-upgrade
//// pattern. Merge [`h3_settings`](#h3_settings) / [`h2_settings`](#h2_settings)
//// into your `quic_h3` / `h2` server config so the peer advertises
//// WebTransport support.
////
//// The HTTP/3 (`quic_h3`) or HTTP/2 connection handle is passed through as an
//// opaque `Dynamic` — your HTTP server hands it to you in its request callback.
//// As with `glwebtransport/server`, the `handler` returns the pid that owns the
//// session (e.g. a `glwebtransport/actor`).

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/option.{None}
import glwebtransport.{type Session, type WtError}
import glwebtransport/options.{type AcceptConfig, type CompatMode}
import glwebtransport/server.{type Handler}

/// HTTP/3 SETTINGS map to merge into a `quic_h3` server config (latest draft).
@external(erlang, "webtransport", "h3_settings")
pub fn h3_settings() -> Dict(Atom, Dynamic)

/// HTTP/3 SETTINGS map for a specific compatibility mode.
pub fn h3_settings_with(mode: CompatMode) -> Dict(Atom, Dynamic) {
  ffi_h3_settings(options.compat_mode_atom(mode))
}

@external(erlang, "webtransport", "h3_settings")
fn ffi_h3_settings(mode: Atom) -> Dict(Atom, Dynamic)

/// HTTP/2 SETTINGS map to merge into an `h2` server config.
@external(erlang, "webtransport", "h2_settings")
pub fn h2_settings() -> Dict(Atom, Dynamic)

/// Upgrade a CONNECT request into a WebTransport session. `conn` is the
/// HTTP/3 (`quic_h3`) or HTTP/2 connection handle from your server's request
/// callback; `stream_id` and `headers` are the CONNECT stream id and request
/// headers. The `handler` returns the pid that will own the session.
pub fn accept(
  conn: Dynamic,
  stream_id: Int,
  headers: List(#(BitArray, BitArray)),
  config: AcceptConfig,
  handler: Handler,
) -> Result(Session, WtError) {
  let opts = server.inject_handler(options.accept_to_map(config), handler, None)
  case ffi_accept(conn, stream_id, headers, opts) {
    Ok(reference) -> Ok(glwebtransport.from_reference(reference))
    Error(reason) -> Error(reason)
  }
}

@external(erlang, "webtransport", "accept")
fn ffi_accept(
  conn: Dynamic,
  stream_id: Int,
  headers: List(#(BitArray, BitArray)),
  opts: Dict(Atom, Dynamic),
) -> Result(Dynamic, WtError)
