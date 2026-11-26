#!/usr/bin/env python3
"""
tools/benchmark_throughput.py

Throughput & Latency Performance Benchmarking Suite (TASK-08)
Measures COBS decode + CRC-16 parsing throughput, per-frame latency SLA (< 2 ms),
and calculates physical UART link bandwidth utilization.
"""

import argparse
import json
import math
import struct
import sys
import time
from typing import Dict, Any, List

MAGIC_BYTES = bytes([0xC5, 0x11])
PKT_TYPE_CSI_DATA = 0x01
PROTOCOL_VERSION = 0x01

def crc16_ccitt_false(data: bytes) -> int:
    crc = 0xFFFF
    for byte in data:
        crc ^= (byte << 8)
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc

def cobs_encode(data: bytes) -> bytes:
    dest = bytearray()
    read_index = 0
    code_index = 0
    dest.append(1)
    code = 1

    while read_index < len(data):
        b = data[read_index]
        read_index += 1
        if b == 0:
            dest[code_index] = code
            code = 1
            code_index = len(dest)
            dest.append(1)
        else:
            dest.append(b)
            code += 1
            if code == 0xFF:
                dest[code_index] = code
                code = 1
                code_index = len(dest)
                dest.append(1)

    dest[code_index] = code
    return bytes(dest)

def cobs_decode(data: bytes) -> bytes:
    dest = bytearray()
    read_index = 0
    while read_index < len(data):
        code = data[read_index]
        read_index += 1
        if code == 0:
            raise ValueError("Zero byte encountered in COBS encoded body")
        for _ in range(1, code):
            if read_index >= len(data):
                raise ValueError("Unexpected end of COBS stream")
            dest.append(data[read_index])
            read_index += 1
        if code < 0xFF and read_index < len(data):
            dest.append(0)
    return bytes(dest)

def generate_benchmark_cobs_frame(seq: int = 1000) -> bytes:
    """Constructs a bit-accurate COBS-framed 152-byte CSI Data frame."""
    pkt = bytearray(MAGIC_BYTES)
    pkt.append(PKT_TYPE_CSI_DATA)
    pkt.append(PROTOCOL_VERSION)
    pkt.extend(struct.pack('<I', seq))
    pkt.extend(struct.pack('<Q', 100_000_000))
    pkt.extend(struct.pack('<b', -48))
    pkt.append(1)
    pkt.extend(struct.pack('<H', 100))
    pkt.extend(struct.pack('<H', 64))

    for k in range(64):
        pkt.extend(struct.pack('<bb', 30 + (k % 10), 0))

    crc = crc16_ccitt_false(bytes(pkt))
    pkt.extend(struct.pack('<H', crc))
    assert len(pkt) == 152

    encoded = cobs_encode(bytes(pkt))
    return b'\x00' + encoded + b'\x00'

def calculate_link_utilization(target_hz: int = 100, baud_rate: int = 921600) -> Dict[str, Any]:
    """
    Computes UART baud rate requirement and link utilization percentage conforming to TASK-08:
    Raw Baud Rate = target_hz * (152 raw + 2 COBS + 2 delim) * 10 bits/char = 156.0 kbps @ 100 Hz.
    At 921,600 baud, link utilization is ~16.9%.
    """
    raw_packet_bytes = 152
    cobs_overhead = 2
    delimiters = 2
    total_frame_bytes = raw_packet_bytes + cobs_overhead + delimiters  # 156 bytes
    bits_per_uart_byte = 10  # 1 start bit + 8 data bits + 1 stop bit (8N1)

    required_bps = target_hz * total_frame_bytes * bits_per_uart_byte
    required_kbps = required_bps / 1000.0
    utilization_pct = (required_bps / float(baud_rate)) * 100.0
    headroom_pct = 100.0 - utilization_pct

    return {
        "target_hz": target_hz,
        "baud_rate": baud_rate,
        "bytes_per_frame": total_frame_bytes,
        "required_baud_bps": required_bps,
        "required_kbps": round(required_kbps, 1),
        "utilization_pct": round(utilization_pct, 2),
        "headroom_pct": round(headroom_pct, 2)
    }

def benchmark_parser(frame_count: int = 10000) -> Dict[str, Any]:
    """
    Benchmarks COBS decoding, magic verification, CRC-16 computation, and payload unpacking
    over frame_count synthetic frames. Returns throughput (fps) and latency statistics.
    """
    cobs_frame = generate_benchmark_cobs_frame()
    inner_cobs = cobs_frame[1:-1]

    # Pre-warm JIT / caches
    for _ in range(500):
        raw = cobs_decode(inner_cobs)
        _ = crc16_ccitt_false(raw[:-2])

    latencies_us: List[float] = []
    start_total = time.perf_counter()

    for seq in range(frame_count):
        t0 = time.perf_counter()
        
        # 1. COBS decode
        raw = cobs_decode(inner_cobs)
        # 2. Magic verification
        assert raw[:2] == MAGIC_BYTES
        # 3. CRC-16 calculation
        calc_crc = crc16_ccitt_false(raw[:-2])
        rec_crc = struct.unpack('<H', raw[-2:])[0]
        assert calc_crc == rec_crc
        # 4. Unpack header fields
        seq_num = struct.unpack('<I', raw[4:8])[0]
        
        t1 = time.perf_counter()
        latencies_us.append((t1 - t0) * 1_000_000.0)

    total_time = time.perf_counter() - start_total
    frames_per_sec = frame_count / total_time
    avg_latency_us = sum(latencies_us) / len(latencies_us)
    min_latency_us = min(latencies_us)
    max_latency_us = max(latencies_us)
    sorted_lat = sorted(latencies_us)
    p95_latency_us = sorted_lat[int(0.95 * len(sorted_lat))]
    p99_latency_us = sorted_lat[int(0.99 * len(sorted_lat))]

    return {
        "frame_count": frame_count,
        "total_time_sec": round(total_time, 4),
        "throughput_fps": round(frames_per_sec, 2),
        "avg_latency_us": round(avg_latency_us, 2),
        "min_latency_us": round(min_latency_us, 2),
        "max_latency_us": round(max_latency_us, 2),
        "p95_latency_us": round(p95_latency_us, 2),
        "p99_latency_us": round(p99_latency_us, 2),
        "latency_under_2ms": (max_latency_us / 1000.0) < 2.0
    }

def main():
    parser = argparse.ArgumentParser(description="Throughput & Latency Performance Benchmarks")
    parser.add_argument("--target-hz", type=int, default=100, help="Target CSI frame rate in Hz (default: 100)")
    parser.add_argument("--frames", type=int, default=10000, help="Number of benchmark iterations (default: 10000)")
    parser.add_argument("--duration", type=float, default=10.0, help="Maximum duration (informational)")
    parser.add_argument("--output", type=str, default=None, help="Optional output JSON path")

    args = parser.parse_args()

    link_metrics = calculate_link_utilization(target_hz=args.target_hz)
    perf_metrics = benchmark_parser(frame_count=args.frames)

    report = {
        "link_utilization": link_metrics,
        "parser_performance": perf_metrics
    }

    print("==================================================")
    print(" CSI Wire Protocol Performance Benchmark")
    print("==================================================")
    print(" Link Utilization Analysis (UART CDC-ACM @ 921,600 Baud):")
    print(f"   Target Cadence:        {link_metrics['target_hz']} Hz")
    print(f"   Required Bandwidth:    {link_metrics['required_kbps']} kbps ({link_metrics['required_baud_bps']} baud)")
    print(f"   Link Utilization:      {link_metrics['utilization_pct']}%")
    print(f"   Link Headroom:         {link_metrics['headroom_pct']}%")
    print("--------------------------------------------------")
    print(" In-Memory Parser Throughput & Latency:")
    print(f"   Iterations:            {perf_metrics['frame_count']} frames")
    print(f"   Throughput:            {perf_metrics['throughput_fps']:,.0f} frames/sec")
    print(f"   Avg Latency:           {perf_metrics['avg_latency_us']} µs")
    print(f"   P95 Latency:           {perf_metrics['p95_latency_us']} µs")
    print(f"   P99 Latency:           {perf_metrics['p99_latency_us']} µs")
    print(f"   Max Latency:           {perf_metrics['max_latency_us']} µs (< 2.0 ms SLA: {perf_metrics['latency_under_2ms']})")
    print("==================================================")

    if args.output:
        with open(args.output, 'w') as f:
            json.dump(report, f, indent=2)
        print(f"Benchmark results written to {args.output}")

    if not perf_metrics["latency_under_2ms"] or perf_metrics["throughput_fps"] < 10000:
        print("[benchmark_throughput] Error: Performance SLA criteria not met.")
        sys.exit(1)

if __name__ == "__main__":
    main()
