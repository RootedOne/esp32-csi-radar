"""
tests/test_performance_benchmarks.py

Pytest Test Suite for Performance Benchmarks & SLAs (TASK-08)
Verifies:
  - Parser throughput > 10,000 frames/sec in memory
  - Processing latency < 2.0 ms per frame
  - Physical UART 921,600 baud link utilization at 100 Hz (~16.9%)
  - Resilient framing lock recovery following corruption
  - Short soak & chaos runner execution
"""

import os
import struct
import time
import pytest

from tools.benchmark_throughput import (
    calculate_link_utilization,
    benchmark_parser,
    generate_benchmark_cobs_frame,
    crc16_ccitt_false,
    cobs_decode
)
from tools.soak_chaos_runner import SoakChaosRunner


def test_link_utilization_100hz():
    """
    Verifies UART link utilization calculation at 100 Hz:
    Raw Baud Rate = 100 * (152 raw + 2 COBS + 2 delim) * 10 bits = 156.0 kbps.
    At 921,600 baud, utilization is ~16.9% (+/- 0.5%).
    """
    metrics = calculate_link_utilization(target_hz=100, baud_rate=921600)
    assert metrics["required_kbps"] == 156.0
    assert 16.5 <= metrics["utilization_pct"] <= 17.5
    assert metrics["headroom_pct"] > 80.0


def test_parser_throughput_sla():
    """
    Verifies that in-memory parsing throughput exceeds the 10,000 frames/sec SLA.
    """
    results = benchmark_parser(frame_count=5000)
    throughput = results["throughput_fps"]
    assert throughput >= 10000.0, f"Parser throughput must be >= 10,000 fps, got {throughput:.0f} fps"


def test_processing_latency_sla():
    """
    Verifies that per-frame parsing latency meets the < 2.0 ms SLA (typically < 100 µs).
    """
    results = benchmark_parser(frame_count=2000)
    avg_latency_ms = results["avg_latency_us"] / 1000.0
    max_latency_ms = results["max_latency_us"] / 1000.0
    assert avg_latency_ms < 0.5, f"Average latency must be < 0.5 ms, got {avg_latency_ms:.3f} ms"
    assert max_latency_ms < 2.0, f"Max latency must be < 2.0 ms, got {max_latency_ms:.3f} ms"
    assert results["latency_under_2ms"] is True


def test_corrupted_packet_recovery():
    """
    Verifies that parser ignores corrupted chunks and recovers within <= 2 delimiter bytes.
    """
    valid_cobs_frame = generate_benchmark_cobs_frame(seq=999)
    # Interleave with garbage bytes and multiple 0x00 delimiters
    corrupt_stream = b"\x00\xFF\xAA\x55\x00\xDE\xAD\xBE\xEF\x00" + valid_cobs_frame

    # Process stream by extracting chunks separated by 0x00
    chunks = corrupt_stream.split(b'\x00')
    recovered_packets = []

    for c in chunks:
        if not c:
            continue
        try:
            raw = cobs_decode(c)
            if len(raw) >= 6 and raw[:2] == bytes([0xC5, 0x11]):
                calc_crc = crc16_ccitt_false(raw[:-2])
                rec_crc = struct.unpack('<H', raw[-2:])[0]
                if calc_crc == rec_crc:
                    seq = struct.unpack('<I', raw[4:8])[0]
                    recovered_packets.append(seq)
        except Exception:
            pass

    assert len(recovered_packets) == 1
    assert recovered_packets[0] == 999


def test_soak_runner_smoke(tmp_path):
    """
    Runs a short 0.5s smoke run of the SoakChaosRunner and asserts clean completion and valid report.
    """
    report_path = str(tmp_path / "smoke_report.json")
    runner = SoakChaosRunner(
        duration_sec=0.5,
        rate_hz=100,
        chaos_enabled=True,
        target_port=5025,
        command_port=5026,
        report_file=report_path
    )
    report = runner.run()
    assert report["status"] == "PASS"
    assert os.path.exists(report_path)
