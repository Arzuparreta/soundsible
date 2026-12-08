"""Symbolicating an iPhone crash report on Linux.

The phone names system frames itself and leaves the app's own as bare offsets.
The script has to put the right function on those offsets, and refuse to stay
quiet when the symbols come from a different build than the report.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

from scripts import ios_symbolicate

APP_UUID = "dabeb8d4-fab7-3df3-be8e-3b4bdc0bfec4"


def _write_report(path: Path, app_uuid: str = APP_UUID) -> Path:
    header = {"app_name": "Soundsible", "app_version": "0.48.0", "build_version": "1",
              "os_version": "iPhone OS 27.3", "timestamp": "2026-12-08 18:41:34.00 +0100"}
    body = {
        "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP", "codes": "0x1"},
        "termination": {"namespace": "SIGNAL", "indicator": "Trace/BPT trap: 5"},
        "faultingThread": 1,
        "usedImages": [
            {"name": "Soundsible", "uuid": app_uuid, "base": 4303978496},
            {"name": "MediaPlayer", "uuid": "11111111-1111-1111-1111-111111111111", "base": 1},
        ],
        "threads": [
            {"frames": [{"imageIndex": 1, "imageOffset": 16, "symbol": "idle", "symbolLocation": 4}]},
            {"queue": "*/accessQueue", "frames": [
                {"imageIndex": 0, "imageOffset": 0x17BA0},
                {"imageIndex": 1, "imageOffset": 0x18FCA4,
                 "symbol": "-[MPMediaItemArtwork jpegDataWithSize:]", "symbolLocation": 20},
            ]},
        ],
    }
    path.write_text(json.dumps(header) + "\n" + json.dumps(body, indent=2))
    return path


def _write_symbols(directory: Path) -> Path:
    # What CI writes: `nm -n` through `swift-demangle --simplified`.
    (directory / "Soundsible.symbols.txt").write_text(
        "0000000100017000 T NowPlayingPublisher.publish(for:)\n"
        "0000000100017b80 T closure #1 in NowPlayingPublisher.artwork(for:)\n"
        "0000000100017d00 T NowPlayingPublisher.clear()\n"
    )
    return directory


def _run(monkeypatch, capsys, *argv: str) -> tuple[str, str]:
    monkeypatch.setattr(sys, "argv", ["ios_symbolicate.py", *argv])
    assert ios_symbolicate.main() == 0
    captured = capsys.readouterr()
    return captured.out, captured.err


def test_names_the_app_frame_from_the_symbol_table(tmp_path, monkeypatch, capsys):
    report = _write_report(tmp_path / "crash.ips")
    symbols = _write_symbols(tmp_path)

    out, _ = _run(monkeypatch, capsys, str(report), "--symbols", str(symbols))

    # 0x100000000 + 0x17ba0 lies 0x20 bytes into the closure.
    assert "closure #1 in NowPlayingPublisher.artwork(for:) + 32" in out
    assert "-[MPMediaItemArtwork jpegDataWithSize:] + 20" in out
    assert "Thread 1 (crashed), queue */accessQueue" in out
    # Only the crashed thread unless asked for all of them.
    assert "Thread 0" not in out


def test_without_symbols_app_frames_stay_as_offsets(tmp_path, monkeypatch, capsys):
    report = _write_report(tmp_path / "crash.ips")

    out, _ = _run(monkeypatch, capsys, str(report), "--all-threads")

    assert "Soundsible  + 0x17ba0" in out
    assert "Thread 0" in out


def test_warns_when_the_dsym_belongs_to_another_build(tmp_path, monkeypatch, capsys):
    report = _write_report(tmp_path / "crash.ips", app_uuid="00000000-0000-0000-0000-000000000000")
    symbols = _write_symbols(tmp_path)
    monkeypatch.setattr(
        ios_symbolicate, "load_symbols",
        lambda directory: ios_symbolicate.Symbols(
            dwarf=None, uuid=APP_UUID, text_vmaddr=ios_symbolicate.DEFAULT_TEXT_VMADDR,
            addresses=[0x100017B80], names=["f"],
        ),
    )

    _, err = _run(monkeypatch, capsys, str(report), "--symbols", str(symbols))

    assert "belong to another build" in err


def test_rejects_a_file_that_is_not_an_ips_report(tmp_path):
    bogus = tmp_path / "crash.ips"
    bogus.write_text(json.dumps({"app_name": "Soundsible"}))

    with pytest.raises(SystemExit):
        ios_symbolicate.load_report(bogus)
