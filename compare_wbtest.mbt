///|
test "same PCM despite offset, trailing metadata and different container size" {
  let data = piece(b"data", Bytes::make(32000, 0))
  let extra = piece(b"JUNK", Bytes::make(25, 0))
  let left = riff(pcm16() + data)
  let right = riff(pcm16() + extra + data + extra)
  guard compare_pcm(left, right) is Ok(c) else { abort("Expected comparison") }
  assert_true(c.same)
  assert_eq(c.left_offset, 44)
  assert_eq(c.right_offset, 78)
  assert_eq(c.first_byte, None)
}

///|
test "mismatch is relative to data, independent of metadata" {
  let left = riff(pcm16() + piece(b"data", b"abcdef"))
  let diff = riff(piece(b"JUNK", b"x") + pcm16() + piece(b"data", b"abcxef"))
  let short = riff(pcm16() + piece(b"data", b"abcd"))
  guard compare_pcm(left, diff) is Ok(d) else {
    abort("Expected byte difference")
  }
  assert_eq(d.reason, "sample_bytes")
  assert_eq(d.first_byte, Some(3))
  assert_eq(d.first_frame, Some(1))
  guard compare_pcm(short, left) is Ok(c) else {
    abort("Expected length difference")
  }
  assert_eq(c.reason, "length")
  assert_eq(c.first_frame, Some(2))
  guard compare_pcm(left, b"") is Err(e) else {
    abort("Expected invalid input")
  }
  assert_eq(e.side, "right")
  assert_eq(e.error.code, "short_header")
}

///|
test "equal sample bytes do not override different precision or speaker metadata" {
  let left = extended(20, 3, 1)
  guard compare_pcm(left, extended(24, 3, 1)) is Ok(bits) else {
    abort("Bad format")
  }
  assert_eq(bits.reason, "valid_bits")
  guard compare_pcm(left, extended(20, 0, 1)) is Ok(mask) else {
    abort("Bad format")
  }
  assert_eq(mask.reason, "channel_mask")
}
