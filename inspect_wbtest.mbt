///|
/// Generate a RIFF record in memory without reading any user audio.
fn riff(body : Bytes) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(b"RIFF")
  buf.write_int_le(body.length() + 4)
  buf.write_bytesview(b"WAVE")
  buf.write_bytesview(body)
  buf.to_bytes()
}

///|
fn piece(id : Bytes, payload : Bytes) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(id)
  buf.write_int_le(payload.length())
  buf.write_bytesview(payload)
  if payload.length() % 2 != 0 {
    buf.write_byte(0)
  }
  buf.to_bytes()
}

///|
fn pcm16() -> Bytes {
  piece(
    b"fmt ", b"\x01\x00\x01\x00\x80\x3e\x00\x00\x00\x7d\x00\x00\x02\x00\x10\x00",
  )
}

///|
fn check_fault(b : Bytes, code : String, at : Int32) -> Unit raise {
  match inspect_wave(b) {
    Ok(_) => abort("Expected a diagnostic")
    Err(e) => {
      assert_eq(e.code, code)
      assert_eq(e.offset, at)
    }
  }
}

///|
test "audio length is independent of metadata placement" {
  let audio = piece(b"data", Bytes::make(32000, 0))
  let junk = piece(b"JUNK", Bytes::make(25, 0))
  let layouts = [
    (pcm16() + audio, 44),
    (pcm16() + junk + audio, 78),
    (pcm16() + audio + junk, 44),
  ]
  for layout in layouts {
    let (body, expected) = layout
    guard inspect_wave(riff(body)) is Ok(info) else { abort("Expected PCM") }
    assert_eq(info.data_offset, expected)
    assert_eq(info.frames, 16000)
    assert_eq(info.data_bytes, 32000)
  }
}

///|
test "a legal zero-length data section is still present" {
  guard inspect_wave(riff(pcm16() + piece(b"data", b""))) is Ok(info) else {
    abort("Expected empty stream")
  }
  assert_eq(info.frames, 0)
  assert_eq(info.data_offset, 44)
}

///|
test "do not trust hostile lengths or a partial next header" {
  check_fault(b"RIFF", "short_header", 4)
  check_fault(b"RIFF\xff\xff\xff\xffWAVE", "riff_size", 4)
  check_fault(riff(b"JUNK\xff\xff\xff\xff"), "chunk_overrun", 16)
  check_fault(riff(b"JUNK\x01\x00\x00\x00x"), "missing_pad", 21)
  check_fault(riff(pcm16() + b"dat"), "short_chunk_header", 36)
}

///|
test "format and data must be in order and unambiguous" {
  let data = piece(b"data", b"\x00\x00")
  check_fault(riff(b""), "missing_fmt", 12)
  check_fault(riff(data), "fmt_before_data", 12)
  check_fault(riff(pcm16()), "missing_data", 36)
  check_fault(riff(pcm16() + pcm16()), "duplicate_fmt", 36)
  check_fault(riff(pcm16() + data + data), "duplicate_data", 46)
}

///|
test "pad bytes never complete a partial audio frame" {
  check_fault(riff(pcm16() + piece(b"data", b"abc")), "partial_frame", 46)
}

///|
test "never expose escape characters from an unknown chunk name" {
  let odd = piece(b"X\x1b\x07Z", b"x")
  let bytes = riff(odd + pcm16() + piece(b"data", b""))
  guard inspect_wave(bytes) is Ok(info) else { abort("Unexpected rejection") }
  assert_eq(info.chunks[0].id, "X..Z")
  assert_eq(info.data_offset, 54)
}

///|
fn extended(precision : Byte, mask : Byte, subtype : Byte) -> Bytes {
  let fields = b"\xfe\xff\x02\x00\x80\xbb\x00\x00\x00\x65\x04\x00\x06\x00\x18\x00\x16\x00"
  let extra = Bytes::from_array([precision, 0, mask, 0, 0, 0, subtype])
  let suffix = b"\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71"
  riff(
    piece(b"fmt ", fields + extra + suffix) + piece(b"data", Bytes::make(12, 0)),
  )
}

///|
test "extensible stereo with 20 valid bits in a 24-bit container" {
  guard inspect_wave(extended(20, 3, 1)) is Ok(w) else {
    abort("Expected extensible PCM")
  }
  assert_eq(w.frames, 2)
  assert_eq(w.data_offset, 68)
  assert_eq(w.bits, 24)
  assert_eq(w.valid_bits, 20)
  assert_eq(w.channel_mask, 3U)
}

///|
test "reject confusing extensible declarations without guessing" {
  check_fault(extended(25, 3, 1), "valid_bits", 38)
  check_fault(extended(20, 7, 1), "channel_mask", 40)
  check_fault(extended(20, 0, 3), "unsupported_subformat", 44)
}

///|
test "count INFO entries but leave unrelated LIST formats opaque" {
  let info = piece(
    b"LIST",
    b"INFO" + piece(b"ISFT", b"abc") + piece(b"ICMT", b""),
  )
  let other_list = piece(b"LIST", b"adtlxyz")
  let layout = info + pcm16() + other_list + piece(b"data", b"") + info
  guard inspect_wave(riff(layout)) is Ok(w) else { abort("Expected INFO") }
  assert_eq(w.info_fields, 4)
  assert_eq(w.frames, 0)
  assert_eq(w.chunks.length(), 5)
}

///|
test "INFO bounds include nested padding and exclude outer padding" {
  let tail = pcm16() + piece(b"data", b"")
  check_fault(riff(piece(b"LIST", b"x") + tail), "short_list", 16)
  check_fault(riff(piece(b"LIST", b"INFOxy") + tail), "short_info_header", 24)
  let past = piece(b"LIST", b"INFOINAM\xff\xff\xff\xff")
  check_fault(riff(past + tail), "info_overrun", 28)
  let unpadded = piece(b"LIST", b"INFOINAM\x01\x00\x00\x00x")
  check_fault(riff(unpadded + tail), "missing_info_pad", 33)
}
