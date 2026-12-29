"""Cross-check the release CLI with Python's own PCM writer and reader.

Run after moon build --target js --release. All files live in an isolated
temporary directory. No sample library or third-party modules are required.
"""
from __future__ import annotations

import io
import itertools
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]


def fixture(channels: int, width: int, rate: int, frames: int) -> bytes:
    sink = io.BytesIO()
    with wave.open(sink, "wb") as writer:
        writer.setnchannels(channels)
        writer.setsampwidth(width)
        writer.setframerate(rate)
        writer.writeframes(bytes([128 if width == 1 else 0]) * channels * width * frames)
    data = bytearray(sink.getvalue())
    # Python's writer can omit the trailing RIFF pad on odd data lengths.
    # This tool's strict profile requires it. Normalize the outer size only.
    if len(data) % 2:
        data.append(0)
        struct.pack_into("<I", data, 4, len(data) - 8)
    return bytes(data)


def add_metadata(blob: bytes) -> bytes:
    if blob[12:16] != b"fmt " or blob[36:40] != b"data":
        raise ValueError("Unexpected layout from Python's PCM writer")
    item = b"JUNK" + struct.pack("<I", 25) + bytes(26)
    modified = bytearray(blob[:36] + item + blob[36:] + item)
    struct.pack_into("<I", modified, 4, len(modified) - 8)
    return bytes(modified)


def read_oracle(data: bytes) -> dict[str, int]:
    with wave.open(io.BytesIO(data), "rb") as reader:
        frame_bytes = reader.getnchannels() * reader.getsampwidth()
        payload = reader.readframes(reader.getnframes() + 1)
        return {
            "bits": reader.getsampwidth() * 8,
            "channels": reader.getnchannels(),
            "sample_rate": reader.getframerate(),
            "frames": reader.getnframes(),
            "frame_bytes": frame_bytes,
            "data_bytes": len(payload),
        }


def check() -> int:
    expected = {}
    with tempfile.TemporaryDirectory(prefix="wave-oracle-") as tmp:
        layouts = itertools.product((1, 2, 6), (1, 2, 3, 4), (8000, 44100, 48000), (0, 1, 37))
        for params in layouts:
            plain = fixture(*params)
            for blob, start in ((plain, 44), (add_metadata(plain), 78)):
                name = f"case-{len(expected):03}.wav"
                expected[name] = {**read_oracle(blob), "data_offset": start}
                (Path(tmp) / name).write_bytes(blob)
        tool = subprocess.run(
            ["node", str(ROOT / "cli.mjs"), "--json", "--", *expected],
            cwd=tmp, text=True, encoding="utf-8", capture_output=True, check=False,
        )
        reports = [json.loads(line) for line in tool.stdout.splitlines()]
        if tool.returncode or [row["file"] for row in reports] != list(expected):
            failures = [row for row in reports if not row["ok"]]
            raise AssertionError((tool.returncode, tool.stderr[:200], failures[:2]))
        for row in reports:
            name = row["file"]
            for key, value in expected[name].items():
                if row["wave"][key] != value:
                    raise AssertionError((name, key, value, row["wave"][key]))
    return len(expected)


if __name__ == "__main__":
    print(f"Python wave cross-check passed for {check()} generated files")
