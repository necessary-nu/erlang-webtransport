import gleam/dict
import gleeunit
import gleeunit/should
import glwebtransport/options

pub fn main() {
  gleeunit.main()
}

pub fn connect_options_shape_test() {
  let map =
    options.connect_config()
    |> options.with_transport(options.H3)
    |> options.with_verify(options.VerifyNone)
    |> options.with_timeout(3000)
    |> options.connect_to_map()

  dict.size(map)
  |> should.equal(3)
}

pub fn listener_options_shape_test() {
  let map =
    options.listener_config()
    |> options.listener_transport(options.H3)
    |> options.listener_port(4433)
    |> options.listener_certfile("cert.pem")
    |> options.listener_keyfile("key.pem")
    |> options.listener_to_map()

  dict.size(map)
  |> should.equal(4)
}
