// Run with node examples/demo.mjs after a MoonBit release build.
// Uses one second of mono silence. No media files are opened or saved.
import assert from 'node:assert/strict'
import { inspect_json, compare_json, locate_json } from '../_build/js/release/build/wav_inspect_mbt.js'

function silence(withJunk) {
  const rate = 16000
  const extra = withJunk ? 34 : 0
  const dataStart = 44 + extra
  const bytes = Buffer.alloc(dataStart + rate * 2)
  bytes.write('RIFF', 0)
  bytes.writeUInt32LE(bytes.length - 8, 4)
  bytes.write('WAVEfmt ', 8)
  bytes.writeUInt32LE(16, 16)
  bytes.writeUInt16LE(1, 20)
  bytes.writeUInt16LE(1, 22)
  bytes.writeUInt32LE(rate, 24)
  bytes.writeUInt32LE(rate * 2, 28)
  bytes.writeUInt16LE(2, 32)
  bytes.writeUInt16LE(16, 34)
  if (withJunk) {
    // 8 bytes of header + 25 bytes of payload + one pad byte.
    bytes.write('JUNK', 36)
    bytes.writeUInt32LE(25, 40)
  }
  bytes.write('data', dataStart - 8)
  bytes.writeUInt32LE(rate * 2, dataStart - 4)
  return bytes
}

const plain = silence(false)
const tagged = silence(true)
for (const bytes of [plain, tagged]) {
  const { wave } = JSON.parse(inspect_json(bytes))
  assert.equal(wave.frames, wave.sample_rate)
  console.log('Data begins at byte ' + wave.data_offset + ', ' + wave.frames + ' PCM frames')
  console.log('  ' + wave.chunks.map(c => JSON.stringify(c.id) + ' @ ' + c.offset).join(', '))
}
const { comparison } = JSON.parse(compare_json(plain, tagged))
assert.equal(comparison.same, true)
assert.equal(comparison.left_offset, 44)
assert.equal(comparison.right_offset, 78)
console.log('Same PCM, header length differs by 34 bytes')
const { position } = JSON.parse(locate_json(tagged, 69))
assert.equal(position.region, 'pad')
console.log('Byte 69 in the longer file belongs to the JUNK pad')

// Corrupt only the declared data length. The physical file is unchanged.
const broken = Buffer.from(tagged)
broken.writeUInt32LE(32002, 74)
const { error } = JSON.parse(inspect_json(broken))
assert.equal(error.code, 'chunk_overrun')
assert.equal(error.offset, 74)
console.log('After overstating data length: ' + error.code + ' at byte ' + error.offset)
