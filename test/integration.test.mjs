import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, writeFileSync, readFileSync, unlinkSync, rmdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { inspect_json, compare_json, locate_json } from '../_build/js/release/build/wav_inspect_mbt.js'

// Independent oracle: write a record with Buffer's little-endian primitives.
// Payloads contain only synthetic silence.
const scan = bytes => JSON.parse(inspect_json(bytes))
const put32 = x => { const b = Buffer.alloc(4); b.writeUInt32LE(x); return b }
const chunk = (id, b) => Buffer.concat([Buffer.from(id), put32(b.length), b, Buffer.alloc(b.length & 1)])
const file = (...pieces) => {
  const body = Buffer.concat([Buffer.from('WAVE'), ...pieces])
  return Buffer.concat([Buffer.from('RIFF'), put32(body.length), body])
}
function format(bits, ch, rate) {
  const b = Buffer.alloc(16)
  const align = ch * (bits / 8)
  b.writeUInt16LE(1, 0)
  b.writeUInt16LE(ch, 2)
  b.writeUInt32LE(rate, 4)
  b.writeUInt32LE(rate * align, 8)
  b.writeUInt16LE(align, 12)
  b.writeUInt16LE(bits, 14)
  return chunk('fmt ', b)
}

test('PCM layout matrix: length, odd padding, frame size, offset after metadata', () => {
  for (const bits of [8, 16, 24, 32]) for (const ch of [1, 2, 6]) {
    for (const n of [0, 1, 3, 127]) for (const frames of [0, 1, 5, 1024]) {
      const bytes = frames * ch * bits / 8
      const meta = chunk('JUNK', Buffer.alloc(n))
      const audio = chunk('data', Buffer.alloc(bytes))
      const wave = file(format(bits, ch, 44100), meta, audio, meta)
      const answer = scan(wave)
      assert.equal(answer.ok, true)
      const w = answer.wave
      assert.equal(w.frames, frames)
      assert.equal(w.data_offset, 44 + meta.length)
      assert.equal(w.data_bytes, bytes)
      assert.equal(w.chunks.at(-1).offset + n + (n & 1), wave.length)
      assert.equal(w.sample_rate, 44100)
    }
  }
})

const example = file(format(16, 1, 16000), chunk('data', Buffer.alloc(8)))
test('every proper prefix and every bit of a 32-bit payload length is checked', () => {
  for (let i = 0; i < example.length; i++) {
    const b = Buffer.from(example.subarray(0, i))
    if (i >= 12) b.writeUInt32LE(i - 8, 4)
    assert.equal(scan(b).ok, false)
  }
  // A shorter declaration must leave less than a whole chunk header here.
  const short = file(format(16, 1, 16000), chunk('data', Buffer.alloc(6)))
  for (let i = 0; i < 32; i++) {
    const b = Buffer.from(short)
    b.writeUInt32LE((6 ^ (1 << i)) >>> 0, 40)
    assert.equal(scan(b).ok, false)
  }
})

test('a second valid interpretation cannot be labeled truncated', () => {
  // Eight bytes can also encode a complete empty JUNK record. The file
  // alone cannot prove which interpretation the original writer intended.
  const stream = file(format(16, 1, 16000), chunk('data', chunk('JUNK', Buffer.alloc(0))))
  assert.equal(scan(stream).wave.frames, 4)
  stream.writeUInt32LE(0, 40)
  const { wave } = scan(stream)
  assert.equal(wave.frames, 0)
  assert.equal(wave.chunks.at(-1).id, 'JUNK')
})

test('exact error location for format corruption and unsupported containers', () => {
  for (const [offset, replacement, code] of [
    [0, Buffer.from('RF64'), 'unsupported_container'],
    [8, Buffer.from('AVI '), 'bad_wave'],
    [20, Buffer.from([3]), 'unsupported_format'],
    [22, Buffer.alloc(2), 'channels'],
    [24, Buffer.alloc(4), 'sample_rate'],
    [28, Buffer.alloc(4), 'byte_rate'],
    [32, Buffer.alloc(2), 'block_align'],
    [34, Buffer.from([12]), 'unsupported_bits']
  ]) {
    const b = Buffer.from(example)
    replacement.copy(b, offset)
    const answer = scan(b)
    assert.equal(answer.error.code, code)
    assert.equal(answer.error.offset, offset)
  }
})

test('layout cap applies before allocating unbounded chunk entries', () => {
  const pieces = Array(4095).fill(chunk('JUNK', Buffer.alloc(0)))
  assert.equal(scan(file(...pieces, format(16, 1, 8000), chunk('data', Buffer.alloc(2)))).error.code, 'layout_limit')
  pieces.pop()
  assert.equal(scan(file(...pieces, format(16, 1, 8000), chunk('data', Buffer.alloc(2)))).ok, true)
})

test('real CLI: Unicode paths, mixed outcomes, stable order, no rewrite', () => {
  const dir = mkdtempSync(join(tmpdir(), 'wav-inspect-'))
  const good = join(dir, '样本 带空格.wav')
  const bad = join(dir, 'short.wav')
  const gone = join(dir, 'unavailable.wav')
  const cli = fileURLToPath(new URL('../cli.mjs', import.meta.url))
  const run = (...args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' })
  try {
    writeFileSync(good, example)
    writeFileSync(bad, example.subarray(0, 11))
    const multi = run('--json', bad, good, gone)
    assert.equal(multi.status, 2)
    const records = multi.stdout.trim().split('\n').map(line => JSON.parse(line))
    assert.deepEqual(records.map(r => r.file), [bad, good, gone])
    assert.equal(records[0].error.code, 'short_header')
    assert.equal(records[1].wave.frames, 4)
    assert.equal(records[2].error.code, 'input')
    assert.equal(run(bad).status, 1)
    const one = run(good)
    assert.equal(one.status, 0)
    assert.match(one.stdout, /4 frames/)
    const equal = run('--json', '--compare', good, good)
    assert.equal(equal.status, 0)
    assert.equal(JSON.parse(equal.stdout).comparison.same, true)
    const invalid = run('--json', '--compare', good, bad)
    assert.equal(invalid.status, 1)
    assert.equal(JSON.parse(invalid.stdout).side, 'right')
    assert.equal(run('--compare', good).status, 2)
    assert.equal(run('--locate', '4294967296', good).status, 2)
    assert.equal(run('--locate', '52', good).status, 1)
    const byte = run('--json', '--locate', '47', good)
    assert.equal(byte.status, 0)
    assert.equal(JSON.parse(byte.stdout).position.frame, 1)
    assert.deepEqual(readFileSync(good), example)
  } finally {
    for (const f of [good, bad]) {
      try { unlinkSync(f) } catch (e) { if (e.code !== 'ENOENT') throw e }
    }
    rmdirSync(dir)
  }
})

test('INFO content stays private and the field limit spans multiple lists', () => {
  const meta = n => chunk('LIST', Buffer.concat([Buffer.from('INFO'),
    ...Array(n).fill(chunk('ICMT', Buffer.from('private example text')))]))
  const wav = n => file(meta(2048), format(8, 1, 8000), chunk('data', Buffer.alloc(1)), meta(n))
  const report = scan(wav(2048))
  assert.equal(report.wave.info_fields, 4096)
  assert.doesNotMatch(JSON.stringify(report), /private example text/)
  assert.equal(scan(wav(2049)).error.code, 'info_limit')
})

test('PCM comparison skips odd pads, honors rate and finds the first missing frame', () => {
  const make = (size, rate = 8000) => file(format(8, 1, rate), chunk('data', Buffer.alloc(size)))
  const compare = (a, b) => JSON.parse(compare_json(a, b)).comparison
  const audio = make(3)
  const differentPad = Buffer.from(audio)
  differentPad[differentPad.length - 1] = 7
  assert.equal(compare(audio, differentPad).same, true)
  assert.equal(compare(make(0), make(0)).same, true)
  assert.equal(compare(audio, make(3, 16000)).reason, 'sample_rate')
  assert.equal(compare(audio, make(2)).first_frame, 2)
  differentPad[44] = 9
  assert.equal(compare(audio, differentPad).first_byte, 0)
})

test('every byte in a multichannel layout maps to its region, frame and channel', () => {
  const b = file(format(24, 6, 48000), chunk('JUNK', Buffer.alloc(25)), chunk('data', Buffer.alloc(54)))
  const regions = { riff_header: 0, chunk_header: 0, pad: 0, payload: 0, pcm: 0 }
  for (let i = 0; i < b.length; i++) {
    const p = JSON.parse(locate_json(b, i)).position
    assert.equal(p.offset, i)
    regions[p.region]++
    if (i >= 78) {
      assert.equal(p.frame, Math.floor((i - 78) / 18))
      assert.equal(p.channel, Math.floor((i - 78) / 3) % 6)
      assert.equal(p.sample_byte, (i - 78) % 3)
    }
  }
  assert.deepEqual(regions, { riff_header: 12, chunk_header: 24, pad: 1, payload: 41, pcm: 54 })
})
