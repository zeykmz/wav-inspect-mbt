///|
/// A chunk's offset points to the first payload byte, after its 8-byte header.
/// The declared length excludes any alignment pad.
#derive(ToJson)
pub struct Chunk {
  id : String
  offset : Int32
  size : Int32
}

///|
/// Summary of a single PCM stream. Offsets are zero-based.
#derive(ToJson)
pub struct Wave {
  channels : Int32
  sample_rate : Int32
  bits : Int32
  frame_bytes : Int32
  data_offset : Int32
  data_bytes : Int32
  frames : Int32
  chunks : Array[Chunk]
}

///|
/// A bounded diagnostic. The offset identifies the field to check.
#derive(ToJson)
pub struct Finding {
  code : String
  offset : Int32
  message : String
}

///|
fn fail(
  code : String,
  offset : Int32,
  message : String,
) -> Result[Wave, Finding] {
  Err({ code, offset, message, })
}

///|
/// Helpers are called only after checking the enclosing record's bounds.
fn le16(b : Bytes, i : Int32) -> Int32 {
  b[i].to_int() + 256 * b[i + 1].to_int()
}

///|
/// Retain unsigned lengths in a wider type until bounds have been checked.
fn le32(b : Bytes, i : Int32) -> Int64 {
  le16(b, i).to_int64() + 65536L * le16(b, i + 2).to_int64()
}

///|
/// Render unknown FourCCs without emitting terminal control codes.
fn tag(b : Bytes, i : Int32) -> String {
  let s = StringBuilder()
  for k in 0..<4 {
    let n = b[i + k].to_int()
    if n >= 32 && n <= 126 {
      s.write_char(n.to_char().unwrap())
    } else {
      s.write_char('.')
    }
  }
  s.to_string()
}

///|
/// Inspect one complete little-endian RIFF/WAVE stream.
/// This profile accepts one PCM fmt chunk followed by one data chunk.
/// Unknown top-level chunks remain in the returned layout. Their contents
/// (including LIST subchunks) and the audio samples are never decoded.
pub fn inspect_wave(b : Bytes) -> Result[Wave, Finding] {
  let n = b.length()
  if n < 12 {
    return fail("short_header", n, "Need 12 bytes for the RIFF/WAVE header")
  }
  let container = tag(b, 0)
  if container == "RIFX" || container == "RF64" || container == "BW64" {
    return fail(
      "unsupported_container", 0, "Only little-endian RIFF is supported",
    )
  }
  if container != "RIFF" {
    return fail("bad_riff", 0, "Expected RIFF")
  }
  if tag(b, 8) != "WAVE" {
    return fail("bad_wave", 8, "Expected WAVE")
  }
  if le32(b, 4) != (n - 8).to_int64() {
    return fail("riff_size", 4, "RIFF length must equal file size minus eight")
  }
  let chunks : Array[Chunk] = []
  let mut pos = 12
  let mut fmt = -1
  let mut data = -1
  let mut size = 0
  while pos < n {
    if n - pos < 8 {
      return fail("short_chunk_header", pos, "Incomplete chunk header")
    }
    if chunks.length() >= 4096 {
      return fail("layout_limit", pos, "Inspection stops at 4096 chunks")
    }
    let id = tag(b, pos)
    let offset = pos + 8
    let length = le32(b, pos + 4)
    if length > (n - offset).to_int64() {
      return fail(
        "chunk_overrun",
        pos + 4,
        "Chunk extends past the end of RIFF",
      )
    }
    let bytes = length.to_int()
    let end = offset + bytes
    if bytes % 2 == 1 && end == n {
      return fail("missing_pad", end, "Odd-length chunk needs a pad byte")
    }
    chunks.push({ id, offset, size: bytes, })
    match id {
      "fmt " => {
        if fmt >= 0 {
          return fail("duplicate_fmt", pos, "More than one fmt chunk")
        }
        if bytes < 16 {
          return fail("short_fmt", pos + 4, "PCM needs 16 format bytes")
        }
        if le16(b, offset) != 1 {
          return fail(
            "unsupported_format", offset, "Only integer PCM format 1 is supported",
          )
        }
        if bytes != 16 && !(bytes == 18 && le16(b, offset + 16) == 0) {
          return fail(
            "unsupported_fmt_size",
            pos + 4,
            "Expected PCM fmt size 16 or 18 with cbSize zero",
          )
        }
        fmt = offset
      }
      "data" => {
        if fmt < 0 {
          return fail("fmt_before_data", pos, "Expected fmt before data")
        }
        if data >= 0 {
          return fail(
            "duplicate_data", pos, "This profile supports one data chunk",
          )
        }
        data = offset
        size = bytes
      }
      _ => ()
    }
    pos = end + bytes % 2
  }
  if fmt < 0 {
    return fail("missing_fmt", n, "Missing fmt chunk")
  }
  if data < 0 {
    return fail("missing_data", n, "Missing data chunk")
  }
  let channels = le16(b, fmt + 2)
  let rate = le32(b, fmt + 4)
  let bits = le16(b, fmt + 14)
  if channels == 0 {
    return fail("channels", fmt + 2, "Channel count must be positive")
  }
  if rate == 0L || rate > 2147483647L {
    return fail("sample_rate", fmt + 4, "Sample rate outside supported range")
  }
  if bits != 8 && bits != 16 && bits != 24 && bits != 32 {
    return fail(
      "unsupported_bits",
      fmt + 14,
      "Expected 8, 16, 24 or 32 bits per sample",
    )
  }
  let frame_bytes = channels * (bits / 8)
  if le16(b, fmt + 12) != frame_bytes {
    return fail(
      "block_align",
      fmt + 12,
      "Frame bytes must match channels times sample width",
    )
  }
  if le32(b, fmt + 8) != rate * frame_bytes.to_int64() {
    return fail(
      "byte_rate",
      fmt + 8,
      "Byte rate must match sample rate times frame bytes",
    )
  }
  if size % frame_bytes != 0 {
    return fail(
      "partial_frame",
      data + size - size % frame_bytes,
      "Incomplete PCM frame at data tail",
    )
  }
  Ok({
    channels,
    sample_rate: rate.to_int(),
    bits,
    frame_bytes,
    data_offset: data,
    data_bytes: size,
    frames: size / frame_bytes,
    chunks,
  })
}

///|
/// Stable JS entry point. Accepts Uint8Array and returns a JSON string.
#export_name("inspect_json")
pub fn inspect_json(bytes : Bytes) -> String {
  let result : Json = match inspect_wave(bytes) {
    Ok(wave) => { "ok": true, "wave": ToJson::to_json(wave) }
    Err(problem) => { "ok": false, "error": ToJson::to_json(problem) }
  }
  result.stringify()
}
