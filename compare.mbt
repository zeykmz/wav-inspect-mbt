///|
/// The first unequal byte is relative to the audio payload. A length
/// difference points at the first absent byte on the shorter side.
/// Format differences are reported before comparing any sample bytes.
#derive(ToJson)
pub struct Comparison {
  same : Bool
  reason : String
  left_offset : Int32
  right_offset : Int32
  left_frames : Int32
  right_frames : Int32
  first_byte : Int32?
  first_frame : Int32?
}

///|
#derive(ToJson)
pub struct InvalidInput {
  side : String
  error : Finding
}

///|
/// Only compare streams with compatible PCM declarations. Different
/// container tags (classic vs extensible) are allowed if the declared
/// precision, speaker assignments and remaining parameters agree.
pub fn compare_pcm(
  left : Bytes,
  right : Bytes,
) -> Result[Comparison, InvalidInput] {
  let a = match inspect_wave(left) {
    Ok(w) => w
    Err(error) => return Err({ side: "left", error, })
  }
  let b = match inspect_wave(right) {
    Ok(w) => w
    Err(error) => return Err({ side: "right", error, })
  }
  fn answer(reason : String, at : Int32?) -> Result[Comparison, InvalidInput] {
    let first_frame = match at {
      Some(i) => Some(i / a.frame_bytes)
      None => None
    }
    Ok({
      same: reason == "equal",
      reason,
      left_offset: a.data_offset,
      right_offset: b.data_offset,
      left_frames: a.frames,
      right_frames: b.frames,
      first_byte: at,
      first_frame,
    })
  }
  if a.sample_rate != b.sample_rate {
    return answer("sample_rate", None)
  }
  if a.channels != b.channels {
    return answer("channels", None)
  }
  if a.bits != b.bits {
    return answer("bits", None)
  }
  if a.valid_bits != b.valid_bits {
    return answer("valid_bits", None)
  }
  if a.channel_mask != b.channel_mask {
    return answer("channel_mask", None)
  }
  let shared = if a.data_bytes < b.data_bytes {
    a.data_bytes
  } else {
    b.data_bytes
  }
  for i in 0..<shared {
    if left[a.data_offset + i] != right[b.data_offset + i] {
      return answer("sample_bytes", Some(i))
    }
  }
  if a.data_bytes != b.data_bytes {
    return answer("length", Some(shared))
  }
  answer("equal", None)
}

///|
#export_name("compare_json")
pub fn compare_json(left : Bytes, right : Bytes) -> String {
  let result : Json = match compare_pcm(left, right) {
    Ok(c) => { "ok": true, "comparison": ToJson::to_json(c) }
    Err(bad) =>
      { "ok": false, "side": bad.side, "error": ToJson::to_json(bad.error) }
  }
  result.stringify()
}
