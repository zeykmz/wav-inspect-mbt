///|
test "boundary bytes in an odd chunk, an empty chunk and a data chunk" {
  let bytes = riff(
    pcm16() + piece(b"JUNK", b"x") + piece(b"SKIP", b"") + piece(b"data", b"ab"),
  )
  let checks = [
    (0, "riff_header"),
    (11, "riff_header"),
    (12, "chunk_header"),
    (19, "chunk_header"),
    (20, "payload"),
    (35, "payload"),
    (36, "chunk_header"),
    (44, "payload"),
    (45, "pad"),
    (46, "chunk_header"),
    (53, "chunk_header"),
    (54, "chunk_header"),
    (62, "pcm"),
    (63, "pcm"),
  ]
  for item in checks {
    let (offset, region) = item
    guard locate_wave(bytes, offset) is Ok(p) else { abort("Missing byte") }
    assert_eq(p.region, region)
    if region != "pcm" {
      assert_eq(p.frame, None)
    }
  }
  for offset in [-1, 64] {
    guard locate_wave(bytes, offset) is Err(e) else {
      abort("Expected range error")
    }
    assert_eq(e.code, "offset_range")
  }
}

///|
test "the last byte of interleaved 24 bit stereo belongs to channel one" {
  guard locate_wave(extended(20, 3, 1), 79) is Ok(p) else {
    abort("Expected audio")
  }
  assert_eq(p.frame, Some(1))
  assert_eq(p.channel, Some(1))
  assert_eq(p.sample_byte, Some(2))
  assert_eq(p.chunk_id, Some("data"))
}
