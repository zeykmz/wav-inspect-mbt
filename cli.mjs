#!/usr/bin/env node
// Only host I/O and presentation live here. All WAVE decisions are in MoonBit.
import { open } from 'node:fs/promises'
import { inspect_json, compare_json, locate_json } from './_build/js/release/build/wav_inspect_mbt.js'

const limit = 64 * 1024 * 1024
const usage = [
  'Usage: node cli.mjs [--json] [--] FILE.wav [FILE.wav ...]',
  '       node cli.mjs [--json] --compare [--] LEFT.wav RIGHT.wav',
  '       node cli.mjs [--json] --locate BYTE [--] FILE.wav'
].join('\n')
const args = process.argv.slice(2)
const asJson = args[0] === '--json'
if (asJson) args.shift()
if (args.length === 1 && args[0] === '--help') {
  console.log(usage)
  process.exit(0)
}
const compare = args[0] === '--compare'
const locate = args[0] === '--locate'
if (compare || locate) args.shift()
const byte = locate ? args.shift() : null
if (locate && (!/^[0-9]+$/.test(byte) || Number(byte) > 2147483647)) {
  console.error('BYTE must be a non-negative decimal integer up to 2147483647')
  process.exit(2)
}
if (args[0] === '--') args.shift()
else if (args.some(a => a.startsWith('-'))) args.length = 0
if (!args.length || (compare && args.length !== 2) || (locate && args.length !== 1)) {
  console.error(usage)
  process.exit(2)
}

async function loadFile(path) {
  const f = await open(path, 'r')
  try {
    const stat = await f.stat()
    if (!stat.isFile()) throw new Error('Expected a regular file')
    if (stat.size > limit) throw new Error('Input exceeds 64 MiB')
    const bytes = Buffer.alloc(stat.size)
    let at = 0
    while (at < bytes.length) {
      const { bytesRead } = await f.read(bytes, at, bytes.length - at, at)
      if (!bytesRead) throw new Error('File shrank while being read')
      at += bytesRead
    }
    const after = await f.stat()
    if (after.size !== stat.size || after.mtimeMs !== stat.mtimeMs) {
      throw new Error('File changed during inspection')
    }
    return bytes
  } finally {
    await f.close()
  }
}

function display(result) {
  if (asJson) return console.log(JSON.stringify(result))
  console.log(JSON.stringify(result.file) + (result.side ? ' (' + result.side + ')' : ''))
  if (!result.ok) {
    const { code, offset, message } = result.error
    console.log('  ' + code + (offset == null ? '' : ' @ byte ' + offset) + ' - ' + message)
    return
  }
  if (result.position) {
    const p = result.position
    const chunk = p.chunk_id == null ? '' : ' / chunk ' + p.chunk_index + ' (' + p.chunk_id + ')'
    console.log('  Byte ' + p.offset + ' / ' + p.region + chunk)
    if (p.frame != null) {
      console.log('  Frame ' + p.frame + ' / channel ' + p.channel + ' / sample byte ' + p.sample_byte)
    }
    return
  }
  if (result.comparison) {
    const c = result.comparison
    console.log('  ' + (c.same ? 'Same PCM' : 'Different PCM: ' + c.reason))
    console.log('  Data offsets: ' + c.left_offset + ' and ' + c.right_offset)
    if (c.first_byte != null) console.log('  First difference at PCM byte ' + c.first_byte + ' / frame ' + c.first_frame)
    return
  }
  const w = result.wave
  if (w.info_fields) console.log('  LIST/INFO fields: ' + w.info_fields + ' (values omitted)')
  if (w.format_tag === 65534) console.log('  Extensible PCM / valid bits ' + w.valid_bits + ' / speaker mask 0x' + w.channel_mask.toString(16))
  console.log('  PCM ' + w.bits + '-bit / ' + w.channels + ' ch / ' + w.sample_rate + ' Hz')
  console.log('  ' + w.frames + ' frames / ' + (w.frames / w.sample_rate).toFixed(6) + ' s')
  console.log('  chunk     payload offset           bytes')
  for (const c of w.chunks) {
    console.log('  ' + c.id + ' ' + String(c.offset).padStart(19) +
      String(c.size).padStart(16) + (c.size % 2 ? '  + 1 pad' : ''))
  }
}

async function compareFiles(paths) {
  const pair = []
  for (const file of paths) {
    try {
      pair.push(await loadFile(file))
    } catch (err) {
      display({ file: paths, ok: false, side: pair.length ? 'right' : 'left',
        error: { code: 'input', message: err.code || err.message } })
      process.exitCode = 2
      return
    }
  }
  const result = JSON.parse(compare_json(...pair))
  display({ file: paths, ...result })
  if (!result.ok || !result.comparison.same) process.exitCode = 1
}

if (compare) {
  await compareFiles(args)
} else for (const file of args) {
  let data
  try {
    data = await loadFile(file)
  } catch (err) {
    display({ file, ok: false, error: { code: 'input', message: err.code || err.message } })
    process.exitCode = 2
    continue
  }
  const result = JSON.parse(locate ? locate_json(data, Number(byte)) : inspect_json(data))
  display({ file, ...result })
  if (!result.ok && !process.exitCode) process.exitCode = 1
}
