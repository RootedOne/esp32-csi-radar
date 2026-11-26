#!/usr/bin/env python3
"""
tools/pcap_replay_harness.py

High-Resolution CSI Trace & PCAP Replay Harness
Conforms to TASK-07 specifications and docs/WIRE_PROTOCOL.md.

Capabilities:
  - Reads raw binary frame logs, COBS-delimited streams, or standard PCAP captures
  - Validates CRC-16/CCITT-FALSE checksums across all frames
  - High-precision microsecond pacing using time.perf_counter() with speed scaling
  - Dry-run validation via --verify-only reporting packet count, zero CRC errors, and mean rate
  - Built-in sample generator for synthetic test traces
"""

import argparse
import math
import os
import socket
import struct
import sys
import time
from typing import List, Tuple, Optional

# Protocol constants
MAGIC_BYTES = bytes([0xC5, 0x11])
PKT_TYPE_CSI_DATA    = 0x01
PKT_TYPE_COMMAND     = 0x02
PKT_TYPE_NODE_STATUS = 0x03
PKT_TYPE_COMMAND_ACK = 0x04

PCAP_MAGIC_LE = 0xa1b2c3d4
PCAP_MAGIC_BE = 0xd4c3b2a1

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

def extract_packets_from_bytes(data: bytes) -> List[Tuple[bytes, int]]:
    """
    Extracts raw protocol packets and their internal timestamps (in microseconds)
    from arbitrary binary logs (raw concatenated, COBS delimited, or PCAP).
    Returns list of (packet_bytes, timestamp_us).
    """
    packets = []
    
    # 1. Check for standard PCAP file format (24-byte global header)
    if len(data) >= 24 and (
        struct.unpack('<I', data[:4])[0] in (PCAP_MAGIC_LE, PCAP_MAGIC_BE) or
        struct.unpack('>I', data[:4])[0] in (PCAP_MAGIC_LE, PCAP_MAGIC_BE)
    ):
        offset = 24
        while offset + 16 <= len(data):
            sec, usec, incl_len, _ = struct.unpack('<IIII', data[offset:offset+16])
            offset += 16
            if offset + incl_len > len(data):
                break
            frame_data = data[offset:offset+incl_len]
            offset += incl_len
            
            # Search for wire protocol magic inside PCAP frame (e.g. inside Ethernet/IP/UDP)
            m_idx = frame_data.find(MAGIC_BYTES)
            if m_idx != -1:
                pkt_candidate = frame_data[m_idx:]
                pkt = extract_single_packet(pkt_candidate)
                if pkt:
                    p_bytes, p_ts = pkt
                    ts = (sec * 1_000_000 + usec) if p_ts == 0 else p_ts
                    packets.append((p_bytes, ts))
        return packets

    # 2. Check for COBS delimited framing (0x00 ... 0x00)
    if b'\x00' in data:
        chunks = data.split(b'\x00')
        cobs_packets = []
        for c in chunks:
            if not c:
                continue
            try:
                decoded = cobs_decode(c)
                if len(decoded) >= 6 and decoded[:2] == MAGIC_BYTES:
                    ts = extract_timestamp(decoded)
                    cobs_packets.append((decoded, ts))
            except Exception:
                pass
        if len(cobs_packets) > 0:
            return cobs_packets

    # 3. Direct raw binary stream with Magic 0xC5, 0x11
    idx = 0
    while idx < len(data):
        m_idx = data.find(MAGIC_BYTES, idx)
        if m_idx == -1:
            break
        pkt = extract_single_packet(data[m_idx:])
        if pkt:
            p_bytes, ts = pkt
            packets.append((p_bytes, ts))
            idx = m_idx + len(p_bytes)
        else:
            idx = m_idx + 2

    return packets

def extract_single_packet(data: bytes) -> Optional[Tuple[bytes, int]]:
    """Inspects packet header and extracts exact packet length."""
    if len(data) < 6:
        return None
    if data[:2] != MAGIC_BYTES:
        return None
    
    ptype = data[2]
    if ptype == PKT_TYPE_CSI_DATA:
        # CSI data packet: length is 24 + 2*N bytes
        if len(data) < 22:
            return None
        num_sub = struct.unpack('<H', data[20:22])[0]
        total_len = 24 + 2 * num_sub
        if len(data) < total_len:
            return None
        pkt = data[:total_len]
        ts = struct.unpack('<Q', pkt[8:16])[0]
        return (pkt, ts)

    elif ptype == PKT_TYPE_NODE_STATUS:
        total_len = 43
        if len(data) < total_len:
            return None
        pkt = data[:total_len]
        ts = struct.unpack('<Q', pkt[8:16])[0]
        return (pkt, ts)

    elif ptype == PKT_TYPE_COMMAND_ACK:
        if len(data) < 12:
            return None
        resp_len = struct.unpack('<H', data[10:12])[0]
        total_len = 14 + resp_len
        if len(data) < total_len:
            return None
        pkt = data[:total_len]
        return (pkt, 0)

    elif ptype == PKT_TYPE_COMMAND:
        if len(data) < 11:
            return None
        plen = struct.unpack('<H', data[9:11])[0]
        total_len = 13 + plen
        if len(data) < total_len:
            return None
        pkt = data[:total_len]
        return (pkt, 0)

    return None

def extract_timestamp(data: bytes) -> int:
    """Extracts timestamp_us from CSI or NODE_STATUS packet if present."""
    if len(data) >= 16 and data[:2] == MAGIC_BYTES:
        ptype = data[2]
        if ptype in (PKT_TYPE_CSI_DATA, PKT_TYPE_NODE_STATUS):
            return struct.unpack('<Q', data[8:16])[0]
    return 0

def validate_packet_crc(pkt: bytes) -> bool:
    """Validates CRC-16/CCITT-FALSE on raw packet."""
    if len(pkt) < 4:
        return False
    calc = crc16_ccitt_false(pkt[:-2])
    rec = struct.unpack('<H', pkt[-2:])[0]
    return calc == rec

def generate_sample_binary_trace(filepath: str, num_frames: int = 100, rate_hz: int = 100):
    """Generates synthetic 100 Hz CSI binary capture file for testing."""
    os.makedirs(os.path.dirname(os.path.abspath(filepath)), exist_ok=True)
    dt_us = int(1_000_000 / rate_hz)
    base_ts = 1_000_000_000  # 1000 sec

    with open(filepath, 'wb') as f:
        for seq in range(1, num_frames + 1):
            ts = base_ts + (seq - 1) * dt_us
            # Construct 152-byte CSI frame
            hdr = bytearray(MAGIC_BYTES)
            hdr.append(PKT_TYPE_CSI_DATA)
            hdr.append(0x01)  # Version
            hdr.extend(struct.pack('<I', seq))
            hdr.extend(struct.pack('<Q', ts))
            hdr.extend(struct.pack('<b', -48))
            hdr.append(6)     # Channel 6
            hdr.extend(struct.pack('<H', rate_hz))
            hdr.extend(struct.pack('<H', 64))  # 64 subcarriers

            # 128 bytes of I/Q
            for k in range(64):
                amp = 30 + int(10 * math.sin(k / 8.0))
                hdr.extend(struct.pack('<bb', amp, 0))

            crc = crc16_ccitt_false(bytes(hdr))
            hdr.extend(struct.pack('<H', crc))
            f.write(bytes(hdr))

    print(f"[pcap_replay_harness] Generated {num_frames} frames ({rate_hz} Hz) in {filepath}")

# ------------------------------------------------------------------------------
# Main Replay & Verification Runner
# ------------------------------------------------------------------------------
def run_replay(
    input_file: str,
    target_ip: str = "127.0.0.1",
    target_port: int = 5005,
    speed: float = 1.0,
    verify_only: bool = False,
    max_count: Optional[int] = None
) -> Dict[str, Any]:
    if not os.path.exists(input_file):
        raise FileNotFoundError(f"Input file not found: {input_file}")

    with open(input_file, 'rb') as f:
        raw_data = f.read()

    packets = extract_packets_from_bytes(raw_data)
    if max_count is not None and max_count > 0:
        packets = packets[:max_count]

    total_packets = len(packets)
    valid_packets = 0
    crc_errors = 0
    timestamps = []

    for pkt_bytes, ts in packets:
        if validate_packet_crc(pkt_bytes):
            valid_packets += 1
            if ts > 0:
                timestamps.append(ts)
        else:
            crc_errors += 1

    # Calculate mean rate from timestamps if available
    mean_rate_hz = 0.0
    if len(timestamps) >= 2:
        duration_us = timestamps[-1] - timestamps[0]
        if duration_us > 0:
            mean_rate_hz = (len(timestamps) - 1) / (duration_us / 1_000_000.0)

    summary = {
        "input_file": input_file,
        "total_packets": total_packets,
        "valid_packets": valid_packets,
        "crc_errors": crc_errors,
        "mean_rate_hz": round(mean_rate_hz, 2)
    }

    print("==================================================")
    print(" PCAP / Trace Replay Harness Validation Report")
    print("==================================================")
    print(f" Input File:        {input_file}")
    print(f" Extracted Packets: {total_packets}")
    print(f" Valid Packets:     {valid_packets}")
    print(f" CRC Errors:        {crc_errors}")
    print(f" Calculated Rate:   {mean_rate_hz:.2f} Hz")
    print("==================================================")

    if verify_only:
        print("[pcap_replay_harness] Dry-run verification complete. No packets sent.")
        return summary

    if valid_packets == 0:
        print("[pcap_replay_harness] No valid packets to replay.")
        return summary

    # Transmission loop
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(2.0)
    print(f"[pcap_replay_harness] Streaming {valid_packets} packets to {target_ip}:{target_port} at {speed}x speed...")

    start_perf = time.perf_counter()
    first_ts = timestamps[0] if timestamps else 0

    try:
        for idx, (pkt_bytes, ts) in enumerate(packets):
            if not validate_packet_crc(pkt_bytes):
                continue

            if ts > 0 and first_ts > 0 and speed > 0:
                target_elapsed = ((ts - first_ts) / 1_000_000.0) / speed
                actual_elapsed = time.perf_counter() - start_perf
                delay = target_elapsed - actual_elapsed
                if delay > 0.0001:
                    time.sleep(delay)

            sock.sendto(pkt_bytes, (target_ip, target_port))

    finally:
        sock.close()

    print("[pcap_replay_harness] Replay complete.")
    return summary

def main():
    parser = argparse.ArgumentParser(description="High-Resolution PCAP / Trace Replay Harness")
    parser.add_argument("--input", type=str, required=False, default="tests/data/sample_100hz_csi.bin",
                        help="Path to binary CSI frame log or PCAP file")
    parser.add_argument("--target-ip", type=str, default="127.0.0.1", help="Target UDP destination IP")
    parser.add_argument("--target-port", type=int, default=5005, help="Target UDP destination port")
    parser.add_argument("--speed", type=float, default=1.0, help="Replay speed multiplier (e.g. 1.0, 2.0)")
    parser.add_argument("--verify-only", action="store_true", help="Perform dry-run integrity verification only")
    parser.add_argument("--count", type=int, default=None, help="Maximum number of packets to process")
    parser.add_argument("--generate-sample", action="store_true", help="Generate sample synthetic trace if file missing")

    args = parser.parse_args()

    if args.generate_sample or not os.path.exists(args.input) or os.path.getsize(args.input) == 0:
        generate_sample_binary_trace(args.input, num_frames=200, rate_hz=100)

    try:
        summary = run_replay(
            input_file=args.input,
            target_ip=args.target_ip,
            target_port=args.target_port,
            speed=args.speed,
            verify_only=args.verify_only,
            max_count=args.count
        )
        if summary["crc_errors"] > 0:
            sys.exit(1)
    except Exception as e:
        print(f"[pcap_replay_harness] Error: {e}")
        sys.exit(1)

if __name__ == "__main__":
    main()
