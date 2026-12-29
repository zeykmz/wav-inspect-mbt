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
  valid_bits : Int32
  format_tag : Int32
  channel_mask : UInt32
  frame_bytes : Int32
  data_offset : Int32
  data_bytes : Int32
  frames : Int32
  info_fields : Int32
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
/// Count INFO fields without decoding any text. Other metadata contents
/// remain opaque. The inspector does not decode or return individual samples.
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
  let mut valid_bits = 0
  let mut channel_mask = 0U
  let mut info_fields = 0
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
        match le16(b, offset) {
          1 => {
            if bytes != 16 && !(bytes == 18 && le16(b, offset + 16) == 0) {
              return fail(
                "unsupported_fmt_size",
                pos + 4,
                "Expected PCM fmt size 16 or 18 with cbSize zero",
              )
            }
            valid_bits = le16(b, offset + 14)
          }
          65534 => {
            // WAVEFORMATEXTENSIBLE. Validate the full GUID; a float or a
            // vendor format must not silently enter the integer PCM path.
            if bytes != 40 || le16(b, offset + 16) != 22 {
              return fail(
                "extensible_size",
                pos + 4,
                "Expected a 40-byte format with cbSize 22",
              )
            }
            let pcm = b"\x01\x00\x00\x00\x00\x00\x10\x00\x80\x00\x00\xaa\x00\x38\x9b\x71"
            for i in 0..<16 {
              if b[offset + 24 + i] != pcm[i] {
                return fail(
                  "unsupported_subformat",
                  offset + 24,
                  "Expected the integer PCM subformat GUID",
                )
              }
            }
            valid_bits = le16(b, offset + 18)
            if valid_bits == 0 || valid_bits > le16(b, offset + 14) {
              return fail(
                "valid_bits",
                offset + 18,
                "Precision must fit in the sample container",
              )
            }
            channel_mask = le32(b, offset + 20).to_uint()
            // A zero mask explicitly leaves speaker positions unspecified.
            let mut mask = channel_mask
            let mut speakers = 0
            while mask != 0U {
              mask = mask & (mask - 1U)
              speakers += 1
            }
            if speakers != 0 && speakers != le16(b, offset + 2) {
              return fail(
                "channel_mask",
                offset + 20,
                "Speaker count differs from channel count",
              )
            }
          }
          _ =>
            return fail(
              "unsupported_format", offset, "Only integer PCM is supported",
            )
        }
        fmt = offset
      }
      "LIST" => {
        if bytes < 4 {
          return fail("short_list", pos + 4, "Missing LIST type")
        }
        if tag(b, offset) == "INFO" {
          // Do not let a nested record consume a following top-level chunk,
          // or borrow the containing LIST's own pad byte.
          let mut at = offset + 4
          while at < end {
            if end - at < 8 {
              return fail(
                "short_info_header", at, "Incomplete INFO field header",
              )
            }
            if info_fields >= 4096 {
              return fail(
                "info_limit", at, "Inspection stops at 4096 INFO fields",
              )
            }
            let count = le32(b, at + 4)
            if count > (end - at - 8).to_int64() {
              return fail(
                "info_overrun",
                at + 4,
                "INFO field extends past its LIST",
              )
            }
            let field_bytes = count.to_int()
            let stop = at + 8 + field_bytes
            if field_bytes % 2 != 0 && stop == end {
              return fail(
                "missing_info_pad", stop, "Odd INFO field needs an internal pad byte",
              )
            }
            info_fields += 1
            at = stop + field_bytes % 2
          }
        }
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
    valid_bits,
    format_tag: le16(b, fmt),
    channel_mask,
    frame_bytes,
    data_offset: data,
    data_bytes: size,
    frames: size / frame_bytes,
    info_fields,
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
