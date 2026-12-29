# wav-inspect-mbt

A read-only RIFF/WAVE inspector in MoonBit. Inspect a PCM file, identify what
occupies an absolute byte offset, or compare the PCM declarations and payloads
of two files. The Node.js command line runs locally with no npm dependencies.

用 MoonBit 检查 WAV 文件的结构。工具只读文件，报告数据块位置和故障偏移。
比较模式按真实的音频区间逐字节核对，忽略区间外的元数据。所有位置从 0 开始。

## Build and try it

Use Git, a current [MoonBit toolchain](https://www.moonbitlang.com/download/)
and Node.js 20 or newer. Run from the repository root.

```sh
moon build --target js --release
node examples/demo.mjs
```

The demo generates one second of silence in memory. Two valid files have
16,000 frames each. The first data payload begins at byte 44. In the second,
a `JUNK` chunk adds an 8-byte header, a 25-byte payload and one pad byte.
The data moves to byte 78. At byte 69 the locator identifies the pad. When
the demo overstates the second data length by two bytes, the inspector
reports `chunk_overrun` at byte 74, where that length is stored.

## Command line

```sh
node cli.mjs take.wav
node cli.mjs --json take.wav export.wav
node cli.mjs --locate 78 export.wav
node cli.mjs --compare take.wav export.wav
node cli.mjs --json --compare -- left.wav right.wav
```

Use `--json` first. Put `--` before paths that start with a dash.
Inspection accepts multiple paths in order. Locate takes one decimal file
offset and one path. Compare takes exactly two paths.

| Exit | Meaning |
| --- | --- |
| 0 | Inspection or lookup succeeded, or the two PCM streams match |
| 1 | Unsupported or invalid structure, offset out of bounds, or a valid pair differs |
| 2 | Invalid arguments, unreadable input, or a file over the 64 MiB CLI limit |

An input error takes priority in a batch. JSON Lines emits one object per file
or one object per comparison. A difference has `ok: true` and
`comparison.same: false`. On a structural error, read `error.code`,
`error.offset` and `error.message`. For a bad pair, `side` identifies which
input failed. Host I/O errors can lack a byte offset. File paths appear in CLI
output, so review reports before sharing them.

## Library

MoonBit callers can use `inspect_wave`, `locate_wave` and `compare_pcm` directly.
See [the generated public interface](pkg.generated.mbti). The release JS module
exports equivalent JSON-string adapters for `Uint8Array` inputs.

```js
import { inspect_json, locate_json, compare_json } from './_build/js/release/build/wav_inspect_mbt.js'

// left and right are Uint8Array values. Pass an Int32 offset to locate_json.
const report = JSON.parse(inspect_json(left))
if (report.ok && report.wave.frames > 0) {
  const first = JSON.parse(locate_json(left, report.wave.data_offset))
  console.log(first.position.frame) // 0
}
const pair = JSON.parse(compare_json(left, right))
console.log(pair.ok ? pair.comparison.reason : pair.error.code)
```

- `wave.chunks[].offset` points past the chunk header. `size` excludes padding.
  Duration in seconds equals `frames / sample_rate`.
- `position.region` is `riff_header`, `chunk_header`, `payload`, `pad` or `pcm`.
  Only PCM bytes have a frame, interleaved channel index and byte within the sample.
- A comparison checks rate, channels, container width, valid bits and speaker mask.
  It then compares all stored PCM bytes, including unused low bits.
  `first_byte` and `first_frame` are relative to the audio payload. A length
  mismatch points to the first missing byte if the shared prefix is equal.
  Different header tags are allowed when those PCM parameters agree.

## Supported profile

Little-endian RIFF/WAVE with one `fmt ` before one `data` chunk. The file
length must match RIFF exactly. Supported integer PCM widths are 8, 16, 24
and 32 bits. Classic PCM accepts a 16-byte format or 18 bytes with zero
extension size. Extensible PCM requires 40 bytes, a 22-byte extension and
the full PCM GUID. A nonzero speaker mask must have one bit per channel.
A zero mask leaves positions unspecified. Empty audio is valid.

The inspector checks odd-length padding for presence, permits any pad value
and counts bounded `LIST/INFO` records without decoding their text. Other
metadata payloads are opaque. It rejects partial frames, float, compressed
formats, RF64, BW64 and RIFX. Limits are 4,096 top-level chunks and 4,096
INFO fields per file. Rates and offsets must fit positive and nonnegative
signed 32-bit integers respectively. The CLI reads whole regular files into
memory. Library callers set their own input-size limits.

A successful check only describes the supplied bytes. A shorter payload
can expose a valid next chunk. The original writer's intent cannot always
be inferred. The tool does not evaluate sound quality, decode audio,
repair files or establish perceptual equivalence.

## Verification

```sh
moon check --target js --deny-warn
moon test --target js
moon test --target wasm-gc
moon build --target js --release
node --test test/integration.test.mjs
node examples/demo.mjs
python test/wave_oracle.py
```

The last command is optional and uses the Python 3 standard library. It
generates temporary PCM files, reads them with `wave`, runs the CLI and
compares the results. All fixtures are synthetic. No recorded audio is required.

## License

[Apache-2.0](LICENSE). Implementation, tests and technical documentation
were developed with AI assistance.
