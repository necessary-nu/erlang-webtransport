import gleeunit/should
import glwebtransport/capsule/h2
import glwebtransport/capsule/h3

pub fn h3_capsule_roundtrip_test() {
  roundtrip_h3(h3.MaxData(1_048_576))
  roundtrip_h3(h3.DataBlocked(42))
  roundtrip_h3(h3.MaxStreamsBidi(100))
  roundtrip_h3(h3.StreamsBlockedUni(7))
  roundtrip_h3(h3.CloseSession(4660, <<"goodbye">>))
  roundtrip_h3(h3.DrainSession)
}

fn roundtrip_h3(capsule: h3.Capsule) {
  h3.decode(h3.encode(capsule))
  |> should.equal(h3.Decoded(capsule, <<>>))
}

pub fn h3_datagram_roundtrip_test() {
  let encoded = h3.encode_datagram(8, <<"payload">>)
  h3.decode_datagram(encoded)
  |> should.equal(h3.DatagramDecoded(8, <<"payload">>))
}

pub fn h3_stream_header_roundtrip_test() {
  h3.decode_stream_header(h3.encode_uni_stream_header(12))
  |> should.equal(h3.StreamHeader(12, h3.UniStream, <<>>))

  h3.decode_stream_header(h3.encode_bidi_stream_header(16))
  |> should.equal(h3.StreamHeader(16, h3.BidiStream, <<>>))
}

pub fn h2_capsule_roundtrip_test() {
  roundtrip_h2(h2.MaxData(65_535))
  roundtrip_h2(h2.WtStream(4, <<"chunk">>))
  roundtrip_h2(h2.WtStreamFin(4, <<"last">>))
  roundtrip_h2(h2.ResetStream(8, 12_345))
  roundtrip_h2(h2.StopSending(8, 9))
  roundtrip_h2(h2.MaxStreamData(4, 4096))
  roundtrip_h2(h2.CloseSession(0, <<>>))
  roundtrip_h2(h2.DrainSession)
  roundtrip_h2(h2.Datagram(<<"dgram">>))
}

fn roundtrip_h2(capsule: h2.Capsule) {
  h2.decode(h2.encode(capsule))
  |> should.equal(h2.Decoded(capsule, <<>>))
}
