///|
/// Positions use zero-based indexes. The frame, channel and sample byte
/// are defined exclusively within the data payload.
#derive(ToJson)
pub struct Position {
  offset : Int32
  region : String
  chunk_index : Int32?
  chunk_id : String?
  frame : Int32?
  channel : Int32?
  sample_byte : Int32?
}

///|
/// Translate an absolute file offset to a top-level RIFF region. Validate
/// the original bytes before trusting any lengths or dividing by frame size.
pub fn locate_wave(bytes : Bytes, offset : Int32) -> Result[Position, Finding] {
  let w = match inspect_wave(bytes) {
    Ok(info) => info
    Err(e) => return Err(e)
  }
  if offset < 0 || offset >= bytes.length() {
    return Err({
      code: "offset_range",
      offset,
      message: "Offset falls outside this file",
    })
  }
  if offset < 12 {
    return Ok({
      offset,
      region: "riff_header",
      chunk_index: None,
      chunk_id: None,
      frame: None,
      channel: None,
      sample_byte: None,
    })
  }
  for i in 0..<w.chunks.length() {
    let c = w.chunks[i]
    let end = c.offset + c.size
    if offset >= end + c.size % 2 {
      continue
    }
    let delta = offset - c.offset
    let region = if delta < 0 {
      "chunk_header"
    } else if offset >= end {
      "pad"
    } else if c.id == "data" {
      "pcm"
    } else {
      "payload"
    }
    let width = w.bits / 8
    let pcm = region == "pcm"
    return Ok({
      offset,
      region,
      chunk_index: Some(i),
      chunk_id: Some(c.id),
      frame: if pcm {
        Some(delta / w.frame_bytes)
      } else {
        None
      },
      channel: if pcm {
        Some(delta % w.frame_bytes / width)
      } else {
        None
      },
      sample_byte: if pcm {
        Some(delta % width)
      } else {
        None
      },
    })
  }
  Err({ code: "unmapped", offset, message: "Could not locate the byte", })
}

///|
#export_name("locate_json")
pub fn locate_json(bytes : Bytes, offset : Int32) -> String {
  let result : Json = match locate_wave(bytes, offset) {
    Ok(position) => { "ok": true, "position": ToJson::to_json(position) }
    Err(problem) => { "ok": false, "error": ToJson::to_json(problem) }
  }
  result.stringify()
}
