#!/usr/bin/env python3
"""
tools/mock_esp32_simulator.py

High-Fidelity ESP32-C6 CSI Mock Simulator
Conforms strictly to docs/WIRE_PROTOCOL.md (CRC-16/CCITT-FALSE, COBS framing, Little-Endian).

Generates:
  - 152-byte CSI packets (N=64 subcarriers)
  - 43-byte NODE_STATUS telemetry packets (1.0 Hz periodic or on PING_STATUS)
  - 14-byte COMMAND_ACK response packets

Transports:
  - Wi-Fi UDP streaming to target (default 127.0.0.1:5005)
  - UDP Command listening (default 127.0.0.1:5006)
  - Virtual Serial CDC-ACM via POSIX openpty (/tmp/tty_esp32_mock)

Scenarios:
  - EMPTY: Baseline static profile + Gaussian channel noise N(0, 1.0)
  - OCCUPIED: 20% centroid attenuation + N(0, 1.2)
  - MOTION: High variance burst perturbation + N(0, 15.0)
  - BREATHING: 0.30 Hz (18.0 RPM) sinusoidal respiration modulation + N(0, 0.5)
"""

import argparse
import math
import os
import random
import select
import socket
import struct
import sys
import threading
import time
from typing import Optional, Tuple, Dict, Any

# ------------------------------------------------------------------------------
# Protocol Constants (WIRE_PROTOCOL.md)
# ------------------------------------------------------------------------------
MAGIC_BYTES = bytes([0xC5, 0x11])
PROTOCOL_MAGIC_U16 = 0x11C5
PROTOCOL_VERSION = 0x01
PROTOCOL_FRAME_DELIMITER = 0x00

PKT_TYPE_CSI_DATA    = 0x01
PKT_TYPE_COMMAND     = 0x02
PKT_TYPE_NODE_STATUS = 0x03
PKT_TYPE_COMMAND_ACK = 0x04

TRANSPORT_USB  = 0x01
TRANSPORT_UDP  = 0x02
TRANSPORT_BOTH = 0x03

TARGET_MODE_AUTO   = 0x00
TARGET_MODE_MANUAL = 0x01

CMD_SET_RATE      = 0x01
CMD_SET_TRANSPORT = 0x02
CMD_SET_TARGET_IP = 0x03
CMD_PING_STATUS   = 0x04
CMD_REBOOT        = 0x05
CMD_SET_SCENARIO  = 0x06  # Test extension for scenario switching

STATUS_SUCCESS             = 0x00
STATUS_ERR_CRC             = 0x01
STATUS_ERR_UNKNOWN_CMD     = 0x02
STATUS_ERR_INVALID_PAYLOAD = 0x03
STATUS_ERR_NODE_BUSY       = 0x04
STATUS_ERR_EXEC_FAILED     = 0x05

REBOOT_KEY = 0xDEADBEEF

SCENARIO_EMPTY     = "EMPTY"
SCENARIO_OCCUPIED  = "OCCUPIED"
SCENARIO_MOTION    = "MOTION"
SCENARIO_BREATHING = "BREATHING"

# ------------------------------------------------------------------------------
# CRC-16/CCITT-FALSE Implementation
# Poly: 0x1021, Init: 0xFFFF, RefIn: False, RefOut: False, XorOut: 0x0000
# Check on ASCII "123456789" == 0x29B1
# ------------------------------------------------------------------------------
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

# ------------------------------------------------------------------------------
# Consistent Overhead Byte Stuffing (COBS) Implementation
# Delimiter: 0x00
# ------------------------------------------------------------------------------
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

def frame_cobs(raw: bytes) -> bytes:
    return bytes([PROTOCOL_FRAME_DELIMITER]) + cobs_encode(raw) + bytes([PROTOCOL_FRAME_DELIMITER])

def deframe_cobs(framed: bytes) -> bytes:
    if not (framed.startswith(b'\x00') and framed.endswith(b'\x00')):
        raise ValueError("Framed data missing 0x00 delimiters")
    return cobs_decode(framed[1:-1])

# ------------------------------------------------------------------------------
# Packet Constructors (Conforming to docs/WIRE_PROTOCOL.md)
# ------------------------------------------------------------------------------
def build_csi_packet(
    sequence_number: int,
    timestamp_us: int,
    rssi: int,
    channel: int,
    csi_rate_hz: int,
    subcarrier_iq: list  # List of (I, Q) pairs or 128-byte list
) -> bytes:
    """Builds a 152-byte CSI Data Packet (N=64 subcarriers)."""
    num_subcarriers = 64
    pkt = bytearray()
    pkt.extend(MAGIC_BYTES)
    pkt.append(PKT_TYPE_CSI_DATA)
    pkt.append(PROTOCOL_VERSION)
    pkt.extend(struct.pack('<I', sequence_number & 0xFFFFFFFF))
    pkt.extend(struct.pack('<Q', timestamp_us & 0xFFFFFFFFFFFFFFFF))
    pkt.extend(struct.pack('<b', max(-128, min(127, rssi))))
    pkt.append(channel & 0xFF)
    pkt.extend(struct.pack('<H', csi_rate_hz & 0xFFFF))
    pkt.extend(struct.pack('<H', num_subcarriers & 0xFFFF))

    # Append 128 bytes of interleaved I/Q
    if len(subcarrier_iq) == 64 and isinstance(subcarrier_iq[0], (tuple, list)):
        for i_val, q_val in subcarrier_iq:
            pkt.extend(struct.pack('<bb', max(-128, min(127, int(i_val))), max(-128, min(127, int(q_val)))))
    elif len(subcarrier_iq) == 128:
        for val in subcarrier_iq:
            pkt.extend(struct.pack('<b', max(-128, min(127, int(val)))))
    else:
        raise ValueError(f"Invalid subcarrier data length: {len(subcarrier_iq)}")

    # Compute CRC-16 over all bytes up to now (150 bytes)
    crc = crc16_ccitt_false(bytes(pkt))
    pkt.extend(struct.pack('<H', crc))
    assert len(pkt) == 152, f"CSI packet length must be 152, got {len(pkt)}"
    return bytes(pkt)

def build_node_status_packet(
    sequence_number: int,
    timestamp_us: int,
    heap_free: int = 184320,
    uptime_ms: int = 0,
    wifi_rssi: int = -55,
    actual_hz: int = 20,
    dropped_frames: int = 0,
    transport_mode: int = TRANSPORT_BOTH,
    active_gateway_ip: int = 0x0104A8C0,  # 192.168.4.1 in Little-Endian
    target_mode: int = TARGET_MODE_AUTO
) -> bytes:
    """Builds a 43-byte fixed NODE_STATUS telemetry packet."""
    pkt = bytearray()
    pkt.extend(MAGIC_BYTES)
    pkt.append(PKT_TYPE_NODE_STATUS)
    pkt.append(PROTOCOL_VERSION)
    pkt.extend(struct.pack('<I', sequence_number & 0xFFFFFFFF))
    pkt.extend(struct.pack('<Q', timestamp_us & 0xFFFFFFFFFFFFFFFF))
    pkt.extend(struct.pack('<I', heap_free & 0xFFFFFFFF))
    pkt.extend(struct.pack('<Q', uptime_ms & 0xFFFFFFFFFFFFFFFF))
    pkt.extend(struct.pack('<b', max(-128, min(127, wifi_rssi))))
    pkt.extend(struct.pack('<H', actual_hz & 0xFFFF))
    pkt.extend(struct.pack('<I', dropped_frames & 0xFFFFFFFF))
    pkt.append(transport_mode & 0xFF)
    pkt.extend(struct.pack('<I', active_gateway_ip & 0xFFFFFFFF))
    pkt.append(target_mode & 0xFF)

    crc = crc16_ccitt_false(bytes(pkt))
    pkt.extend(struct.pack('<H', crc))
    assert len(pkt) == 43, f"NODE_STATUS packet length must be 43, got {len(pkt)}"
    return bytes(pkt)

def build_command_ack_packet(
    sequence_number: int,
    command_id: int,
    status_code: int = STATUS_SUCCESS,
    response_payload: bytes = b''
) -> bytes:
    """Builds a 14+M byte COMMAND_ACK packet."""
    pkt = bytearray()
    pkt.extend(MAGIC_BYTES)
    pkt.append(PKT_TYPE_COMMAND_ACK)
    pkt.append(PROTOCOL_VERSION)
    pkt.extend(struct.pack('<I', sequence_number & 0xFFFFFFFF))
    pkt.append(command_id & 0xFF)
    pkt.append(status_code & 0xFF)
    pkt.extend(struct.pack('<H', len(response_payload) & 0xFFFF))
    if response_payload:
        pkt.extend(response_payload)

    crc = crc16_ccitt_false(bytes(pkt))
    pkt.extend(struct.pack('<H', crc))
    return bytes(pkt)

def parse_command_packet(raw: bytes) -> Dict[str, Any]:
    """Parses and validates a Command Packet (Packet Type 0x02)."""
    if len(raw) < 13:
        raise ValueError(f"Command packet too short: {len(raw)} bytes")
    if raw[0:2] != MAGIC_BYTES:
        raise ValueError(f"Invalid magic: {raw[0:2].hex()}")
    if raw[2] != PKT_TYPE_COMMAND:
        raise ValueError(f"Not a command packet: type {raw[2]}")
    if raw[3] != PROTOCOL_VERSION:
        raise ValueError(f"Unsupported protocol version: {raw[3]}")

    payload_len = struct.unpack('<H', raw[9:11])[0]
    expected_total = 13 + payload_len
    if len(raw) != expected_total:
        raise ValueError(f"Packet length mismatch: expected {expected_total}, got {len(raw)}")

    computed_crc = crc16_ccitt_false(raw[:-2])
    received_crc = struct.unpack('<H', raw[-2:])[0]
    if computed_crc != received_crc:
        raise ValueError(f"CRC mismatch: computed 0x{computed_crc:04X}, received 0x{received_crc:04X}")

    seq = struct.unpack('<I', raw[4:8])[0]
    cmd_id = raw[8]
    payload = raw[11:11 + payload_len]

    return {
        "sequence": seq,
        "command_id": cmd_id,
        "payload_len": payload_len,
        "payload": payload
    }

# ------------------------------------------------------------------------------
# Mock Simulator Class
# ------------------------------------------------------------------------------
class MockESP32Simulator:
    def __init__(
        self,
        command_port: int = 5006,
        target_ip: str = "127.0.0.1",
        target_port: int = 5005,
        scenario: str = SCENARIO_EMPTY,
        rate_hz: int = 20,
        transport_mode: int = TRANSPORT_BOTH,
        pty_symlink: Optional[str] = "/tmp/tty_esp32_mock",
        random_seed: Optional[int] = 42
    ):
        self.command_port = command_port
        self.target_ip = target_ip
        self.target_port = target_port
        self.scenario = scenario.upper()
        self.rate_hz = max(1, min(100, rate_hz))
        self.transport_mode = transport_mode
        self.pty_symlink = pty_symlink
        self.active_gateway_ip = 0x0104A8C0  # 192.168.4.1 in Little-Endian
        self.target_mode = TARGET_MODE_AUTO

        if random_seed is not None:
            random.seed(random_seed)

        self.running = False
        self.lock = threading.Lock()

        # Telemetry metrics
        self.csi_sequence = 1
        self.telemetry_sequence = 1
        self.dropped_frames = 0
        self.heap_free = 184320
        self.start_time = 0.0

        # Sockets & PTY
        self.udp_sock: Optional[socket.socket] = None
        self.cmd_sock: Optional[socket.socket] = None
        self.pty_master: Optional[int] = None
        self.pty_slave: Optional[int] = None

        # Base subcarrier profile: H_base,k = 30 + 10 * sin(k / 8) for k = 0..63
        self.base_profile = [30.0 + 10.0 * math.sin(k / 8.0) for k in range(64)]

    def setup_pty(self):
        """Creates master/slave pty pair and optional symlink."""
        try:
            if hasattr(os, 'openpty'):
                self.pty_master, self.pty_slave = os.openpty()
                slave_name = os.ttyname(self.pty_slave)
                if self.pty_symlink:
                    try:
                        if os.path.islink(self.pty_symlink) or os.path.exists(self.pty_symlink):
                            os.unlink(self.pty_symlink)
                        os.symlink(slave_name, self.pty_symlink)
                    except Exception:
                        pass
        except Exception:
            self.pty_master = None
            self.pty_slave = None

    def setup_network(self):
        """Initializes UDP sockets with strict timeouts."""
        self.udp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp_sock.settimeout(2.0)

        self.cmd_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.cmd_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.cmd_sock.settimeout(0.05)  # Fast non-blocking poll
        try:
            self.cmd_sock.bind(("0.0.0.0", self.command_port))
        except Exception as e:
            # Fallback to localhost if 0.0.0.0 fails
            self.cmd_sock.bind(("127.0.0.1", self.command_port))

    def generate_subcarriers(self, t_sec: float) -> list:
        """
        Generates 64 subcarrier (I, Q) pairs for current scenario.
        I_k = round(H_k(t)), Q_k = 0 (or small noise), ensuring |H_k| == H_k(t).
        """
        pairs = []
        f_resp = 0.30  # 18 RPM = 0.30 Hz

        for k in range(64):
            base = self.base_profile[k]

            if self.scenario == SCENARIO_EMPTY:
                # Baseline + Gaussian noise N(0, 1.0)
                h = base + random.gauss(0.0, 1.0)
            elif self.scenario == SCENARIO_OCCUPIED:
                # 20% attenuation: 0.8 * base + N(0, 1.2)
                h = 0.8 * base + random.gauss(0.0, 1.2)
            elif self.scenario == SCENARIO_MOTION:
                # High-variance burst noise: base + N(0, 15.0)
                h = base + random.gauss(0.0, 15.0)
            elif self.scenario == SCENARIO_BREATHING:
                # Respiration sine wave: base + 2.5 * sin(2*pi*f_resp*t) + N(0, 0.5)
                sine_component = 2.5 * math.sin(2.0 * math.pi * f_resp * t_sec)
                h = base + sine_component + random.gauss(0.0, 0.5)
            else:
                h = base

            i_val = max(-127, min(127, int(round(h))))
            q_val = 0
            pairs.append((i_val, q_val))

        return pairs

    def send_frame(self, raw_packet: bytes):
        """Transmits packet via configured transport channels."""
        with self.lock:
            mode = self.transport_mode
            target_ip = self.target_ip
            target_port = self.target_port

        # Wi-Fi UDP Transport: raw datagram
        if mode in (TRANSPORT_UDP, TRANSPORT_BOTH) and self.udp_sock:
            try:
                self.udp_sock.sendto(raw_packet, (target_ip, target_port))
            except Exception:
                pass

        # USB Serial Transport: COBS framed
        if mode in (TRANSPORT_USB, TRANSPORT_BOTH) and self.pty_master is not None:
            framed = frame_cobs(raw_packet)
            try:
                os.write(self.pty_master, framed)
            except Exception:
                pass

    def handle_command_bytes(self, data: bytes, client_addr: Optional[Tuple[str, int]] = None):
        """Validates command and generates appropriate ACK."""
        # Check for plain-text scenario override (e.g. SCENARIO:MOTION)
        if data.startswith(b"SCENARIO:"):
            scen_name = data.decode('utf-8', errors='ignore').strip().split(":", 1)[1].upper()
            if scen_name in (SCENARIO_EMPTY, SCENARIO_OCCUPIED, SCENARIO_MOTION, SCENARIO_BREATHING):
                with self.lock:
                    self.scenario = scen_name
            return

        try:
            cmd = parse_command_packet(data)
        except Exception:
            # Check CRC error or length error
            if len(data) >= 13 and data[0:2] == MAGIC_BYTES:
                seq = struct.unpack('<I', data[4:8])[0]
                cid = data[8]
                ack = build_command_ack_packet(seq, cid, STATUS_ERR_CRC)
                self.send_ack(ack, client_addr)
            return

        seq = cmd["sequence"]
        cid = cmd["command_id"]
        payload = cmd["payload"]
        status = STATUS_SUCCESS

        with self.lock:
            if cid == CMD_SET_RATE:
                if len(payload) != 2:
                    status = STATUS_ERR_INVALID_PAYLOAD
                else:
                    new_hz = struct.unpack('<H', payload)[0]
                    if 1 <= new_hz <= 100:
                        self.rate_hz = new_hz
                    else:
                        status = STATUS_ERR_INVALID_PAYLOAD

            elif cid == CMD_SET_TRANSPORT:
                if len(payload) != 1:
                    status = STATUS_ERR_INVALID_PAYLOAD
                else:
                    mode = payload[0]
                    if mode in (TRANSPORT_USB, TRANSPORT_UDP, TRANSPORT_BOTH):
                        self.transport_mode = mode
                    else:
                        status = STATUS_ERR_INVALID_PAYLOAD

            elif cid == CMD_SET_TARGET_IP:
                if len(payload) != 4:
                    status = STATUS_ERR_INVALID_PAYLOAD
                else:
                    ip_int = struct.unpack('<I', payload)[0]
                    if ip_int == 0:  # 0.0.0.0 Auto-revert
                        self.target_mode = TARGET_MODE_AUTO
                        self.active_gateway_ip = 0x0104A8C0  # 192.168.4.1
                        self.target_ip = "127.0.0.1"
                    else:
                        self.target_mode = TARGET_MODE_MANUAL
                        self.active_gateway_ip = ip_int
                        b0, b1, b2, b3 = payload
                        self.target_ip = f"{b0}.{b1}.{b2}.{b3}"

            elif cid == CMD_PING_STATUS:
                if len(payload) != 0:
                    status = STATUS_ERR_INVALID_PAYLOAD
                else:
                    # Solicit immediate telemetry packet
                    status = STATUS_SUCCESS

            elif cid == CMD_REBOOT:
                if len(payload) != 4:
                    status = STATUS_ERR_INVALID_PAYLOAD
                else:
                    key = struct.unpack('<I', payload)[0]
                    if key == REBOOT_KEY:
                        status = STATUS_SUCCESS
                        self.csi_sequence = 1
                        self.start_time = time.monotonic()
                    else:
                        status = STATUS_ERR_EXEC_FAILED

            elif cid == CMD_SET_SCENARIO:
                if len(payload) != 1:
                    status = STATUS_ERR_INVALID_PAYLOAD
                else:
                    scen_code = payload[0]
                    code_to_scen = {0: SCENARIO_EMPTY, 1: SCENARIO_OCCUPIED, 2: SCENARIO_MOTION, 3: SCENARIO_BREATHING}
                    if scen_code in code_to_scen:
                        self.scenario = code_to_scen[scen_code]
                    else:
                        status = STATUS_ERR_INVALID_PAYLOAD
            else:
                status = STATUS_ERR_UNKNOWN_CMD

        ack_pkt = build_command_ack_packet(seq, cid, status)
        self.send_ack(ack_pkt, client_addr)

        # If PING_STATUS succeeded, emit telemetry immediately
        if cid == CMD_PING_STATUS and status == STATUS_SUCCESS:
            self.emit_telemetry()

    def send_ack(self, ack_pkt: bytes, client_addr: Optional[Tuple[str, int]] = None):
        """Sends ACK packet back to sender or across active transports."""
        if client_addr and self.cmd_sock:
            try:
                self.cmd_sock.sendto(ack_pkt, client_addr)
            except Exception:
                pass
        self.send_frame(ack_pkt)

    def emit_telemetry(self):
        """Builds and emits a NODE_STATUS packet."""
        now = time.monotonic()
        uptime_ms = int((now - self.start_time) * 1000)
        ts_us = int(now * 1_000_000)

        with self.lock:
            seq = self.telemetry_sequence
            self.telemetry_sequence += 1
            rate = self.rate_hz
            mode = self.transport_mode
            gw_ip = self.active_gateway_ip
            t_mode = self.target_mode
            drops = self.dropped_frames
            heap = self.heap_free

        pkt = build_node_status_packet(
            sequence_number=seq,
            timestamp_us=ts_us,
            heap_free=heap,
            uptime_ms=uptime_ms,
            wifi_rssi=-55,
            actual_hz=rate,
            dropped_frames=drops,
            transport_mode=mode,
            active_gateway_ip=gw_ip,
            target_mode=t_mode
        )
        self.send_frame(pkt)

    def run(self, duration_sec: float = 0.0):
        """Main simulation loop running at rate_hz with 1 Hz telemetry."""
        self.running = True
        self.start_time = time.monotonic()
        self.setup_network()
        self.setup_pty()

        last_telemetry_time = self.start_time
        next_frame_time = self.start_time

        try:
            while self.running:
                now = time.monotonic()
                if duration_sec > 0 and (now - self.start_time) >= duration_sec:
                    break

                # 1. Check for incoming UDP commands
                if self.cmd_sock:
                    try:
                        cmd_data, addr = self.cmd_sock.recvfrom(2048)
                        if cmd_data:
                            self.handle_command_bytes(cmd_data, addr)
                    except socket.timeout:
                        pass
                    except BlockingIOError:
                        pass
                    except Exception:
                        pass

                # 2. Check for incoming Serial commands from master PTY
                if self.pty_master is not None:
                    rlist, _, _ = select.select([self.pty_master], [], [], 0.0)
                    if rlist:
                        try:
                            incoming = os.read(self.pty_master, 1024)
                            if incoming:
                                # Deframe COBS chunks
                                parts = incoming.split(bytes([PROTOCOL_FRAME_DELIMITER]))
                                for p in parts:
                                    if p:
                                        try:
                                            raw_cmd = cobs_decode(p)
                                            self.handle_command_bytes(raw_cmd)
                                        except Exception:
                                            pass
                        except Exception:
                            pass

                # 3. Emit 1.0 Hz periodic telemetry
                now = time.monotonic()
                if now - last_telemetry_time >= 1.0:
                    self.emit_telemetry()
                    last_telemetry_time = now

                # 4. Emit CSI frame at configured sampling rate
                now = time.monotonic()
                with self.lock:
                    rate = self.rate_hz
                interval = 1.0 / rate

                if now >= next_frame_time:
                    t_sec = now - self.start_time
                    subs = self.generate_subcarriers(t_sec)
                    with self.lock:
                        seq = self.csi_sequence
                        self.csi_sequence += 1
                        ts_us = int(now * 1_000_000)

                    csi_pkt = build_csi_packet(
                        sequence_number=seq,
                        timestamp_us=ts_us,
                        rssi=-50,
                        channel=6,
                        csi_rate_hz=rate,
                        subcarrier_iq=subs
                    )
                    self.send_frame(csi_pkt)
                    next_frame_time = now + interval

                # Yield briefly
                time.sleep(max(0.0005, min(0.005, interval / 4.0)))

        finally:
            self.stop()

    def stop(self):
        """Clean shutdown of sockets and descriptors."""
        self.running = False
        if self.udp_sock:
            try:
                self.udp_sock.close()
            except Exception:
                pass
            self.udp_sock = None
        if self.cmd_sock:
            try:
                self.cmd_sock.close()
            except Exception:
                pass
            self.cmd_sock = None
        if self.pty_master is not None:
            try:
                os.close(self.pty_master)
            except Exception:
                pass
            self.pty_master = None
        if self.pty_slave is not None:
            try:
                os.close(self.pty_slave)
            except Exception:
                pass
            self.pty_slave = None
        if self.pty_symlink and os.path.islink(self.pty_symlink):
            try:
                os.unlink(self.pty_symlink)
            except Exception:
                pass

# ------------------------------------------------------------------------------
# CLI Main Entry Point
# ------------------------------------------------------------------------------
def main():
    parser = argparse.ArgumentParser(description="ESP32-C6 CSI Mock Hardware Simulator")
    parser.add_argument("--port", type=int, default=5006, help="Command listening UDP port (default: 5006)")
    parser.add_argument("--target-ip", type=str, default="127.0.0.1", help="Target IP for CSI stream (default: 127.0.0.1)")
    parser.add_argument("--target-port", type=int, default=5005, help="Target UDP port for CSI stream (default: 5005)")
    parser.add_argument("--scenario", type=str, default="EMPTY", choices=["EMPTY", "OCCUPIED", "MOTION", "BREATHING"],
                        help="RF scenario simulation mode (default: EMPTY)")
    parser.add_argument("--duration", type=float, default=0.0, help="Run duration in seconds (0 = run indefinitely)")
    parser.add_argument("--rate", type=int, default=20, help="Initial CSI frame rate in Hz (default: 20)")
    parser.add_argument("--transport", type=int, default=3, choices=[1, 2, 3], help="1=USB, 2=UDP, 3=BOTH (default: 3)")
    parser.add_argument("--pty-symlink", type=str, default="/tmp/tty_esp32_mock", help="Virtual serial symlink path")

    args = parser.parse_args()

    simulator = MockESP32Simulator(
        command_port=args.port,
        target_ip=args.target_ip,
        target_port=args.target_port,
        scenario=args.scenario,
        rate_hz=args.rate,
        transport_mode=args.transport,
        pty_symlink=args.pty_symlink
    )

    print(f"[MockESP32Simulator] Starting with Scenario={args.scenario}, Rate={args.rate}Hz, Target={args.target_ip}:{args.target_port}")
    try:
        simulator.run(duration_sec=args.duration)
    except KeyboardInterrupt:
        print("\n[MockESP32Simulator] Interrupted by user. Exiting cleanly.")
    finally:
        simulator.stop()

if __name__ == "__main__":
    main()
