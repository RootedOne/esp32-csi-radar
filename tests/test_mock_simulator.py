"""
tests/test_mock_simulator.py

Pytest Test Suite for ESP32-C6 Mock Hardware Simulator (TASK-07)
Validates CRC-16, COBS framing, scenario generation, and command round-trips
against docs/WIRE_PROTOCOL.md Section 7.
"""

import math
import socket
import struct
import sys
import time
import pytest

from tools.mock_esp32_simulator import (
    crc16_ccitt_false,
    cobs_encode,
    cobs_decode,
    frame_cobs,
    deframe_cobs,
    build_csi_packet,
    build_node_status_packet,
    build_command_ack_packet,
    parse_command_packet,
    MockESP32Simulator,
    MAGIC_BYTES,
    PROTOCOL_VERSION,
    PKT_TYPE_CSI_DATA,
    PKT_TYPE_COMMAND,
    PKT_TYPE_NODE_STATUS,
    PKT_TYPE_COMMAND_ACK,
    CMD_SET_RATE,
    CMD_SET_TRANSPORT,
    CMD_SET_TARGET_IP,
    CMD_PING_STATUS,
    CMD_REBOOT,
    STATUS_SUCCESS,
    STATUS_ERR_CRC,
    STATUS_ERR_UNKNOWN_CMD,
    STATUS_ERR_INVALID_PAYLOAD,
    STATUS_ERR_EXEC_FAILED,
    SCENARIO_EMPTY,
    SCENARIO_OCCUPIED,
    SCENARIO_MOTION,
    SCENARIO_BREATHING,
    REBOOT_KEY
)

# Golden Test Vectors from WIRE_PROTOCOL.md Section 7
TV1_RAW_HEX = "c5110101e903000080f0fa0200000000c406140004000afb0cfc0bfa09fdf2e0"
TV1_COBS_HEX = "0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000"

TV2_RAW_HEX = (
    "c5110101d007000000e1f50500000000d00114004000c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02000002fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec20115"
)
TV2_COBS_HEX = (
    "0007c5110101d007010104e1f50501010104d00114024041c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02014102fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec2011500"
)

TV3_RAW_HEX = "c511020165000000010200320046d7"
TV3_COBS_HEX = "0006c511020165010103010202320346d700"

TV4_RAW_HEX = "c511020166000000020100032ca2"
TV4_COBS_HEX = "0006c511020166010103020104032ca200"

TV5_RAW_HEX = "c511020167000000030400c0a801640890"
TV5_COBS_HEX = "0006c511020167010103030407c0a80164089000"

TV6_RAW_HEX = "c51102016800000003040000000000b1a3"
TV6_COBS_HEX = "0006c51102016801010303040101010103b1a300"

TV7_RAW_HEX = "c5110201690000000400000fae"
TV7_COBS_HEX = "0006c5110201690101020401030fae00"

TV8_RAW_HEX = "c51102016a000000050400efbeadde4c56"
TV8_COBS_HEX = "0006c51102016a010103050407efbeadde4c5600"

TV9_RAW_HEX = "c511040165000000010000006985"
TV9_COBS_HEX = "0006c51104016501010201010103698500"

TV10_RAW_HEX = "c51103012a000000b018dcdf0200000000d002003930000000000000c914000000000003c0a8040100a17e"
TV10_COBS_HEX = "0006c51103012a010106b018dcdf0201010103d002033930010101010103c914010101010603c0a8040103a17e00"


def test_crc16_standard_check():
    """Verifies CRC-16/CCITT-FALSE on ASCII string '123456789' equals 0x29B1."""
    check_str = b"123456789"
    assert crc16_ccitt_false(check_str) == 0x29B1


def test_golden_vectors_tv1_tv2():
    """Verifies TV1 (compact CSI) and TV2 (HT20 CSI N=64) CRC and COBS framing."""
    tv1_raw = bytes.fromhex(TV1_RAW_HEX)
    assert len(tv1_raw) == 32
    assert crc16_ccitt_false(tv1_raw[:-2]) == struct.unpack('<H', tv1_raw[-2:])[0]
    assert frame_cobs(tv1_raw).hex() == TV1_COBS_HEX
    assert deframe_cobs(bytes.fromhex(TV1_COBS_HEX)) == tv1_raw

    tv2_raw = bytes.fromhex(TV2_RAW_HEX)
    assert len(tv2_raw) == 152
    assert crc16_ccitt_false(tv2_raw[:-2]) == struct.unpack('<H', tv2_raw[-2:])[0]
    assert frame_cobs(tv2_raw).hex() == TV2_COBS_HEX
    assert deframe_cobs(bytes.fromhex(TV2_COBS_HEX)) == tv2_raw


def test_golden_vectors_commands_tv3_through_tv8():
    """Verifies Commands TV3 through TV8 parse correctly and match CRC/COBS."""
    # TV3: SET_RATE (50 Hz)
    tv3_raw = bytes.fromhex(TV3_RAW_HEX)
    cmd3 = parse_command_packet(tv3_raw)
    assert cmd3["sequence"] == 101
    assert cmd3["command_id"] == CMD_SET_RATE
    assert struct.unpack('<H', cmd3["payload"])[0] == 50
    assert frame_cobs(tv3_raw).hex() == TV3_COBS_HEX

    # TV4: SET_TRANSPORT (BOTH)
    tv4_raw = bytes.fromhex(TV4_RAW_HEX)
    cmd4 = parse_command_packet(tv4_raw)
    assert cmd4["sequence"] == 102
    assert cmd4["command_id"] == CMD_SET_TRANSPORT
    assert cmd4["payload"][0] == 3

    # TV5: SET_TARGET_IP (192.168.1.100)
    tv5_raw = bytes.fromhex(TV5_RAW_HEX)
    cmd5 = parse_command_packet(tv5_raw)
    assert cmd5["sequence"] == 103
    assert cmd5["command_id"] == CMD_SET_TARGET_IP
    assert list(cmd5["payload"]) == [192, 168, 1, 100]

    # TV6: SET_TARGET_IP (0.0.0.0 Auto-Revert)
    tv6_raw = bytes.fromhex(TV6_RAW_HEX)
    cmd6 = parse_command_packet(tv6_raw)
    assert cmd6["sequence"] == 104
    assert cmd6["command_id"] == CMD_SET_TARGET_IP
    assert struct.unpack('<I', cmd6["payload"])[0] == 0

    # TV7: PING_STATUS
    tv7_raw = bytes.fromhex(TV7_RAW_HEX)
    cmd7 = parse_command_packet(tv7_raw)
    assert cmd7["sequence"] == 105
    assert cmd7["command_id"] == CMD_PING_STATUS
    assert len(cmd7["payload"]) == 0

    # TV8: REBOOT (0xDEADBEEF)
    tv8_raw = bytes.fromhex(TV8_RAW_HEX)
    cmd8 = parse_command_packet(tv8_raw)
    assert cmd8["sequence"] == 106
    assert cmd8["command_id"] == CMD_REBOOT
    assert struct.unpack('<I', cmd8["payload"])[0] == REBOOT_KEY


def test_golden_vectors_tv9_tv10():
    """Verifies ACK TV9 and NODE_STATUS TV10 bit-accuracy."""
    tv9_raw = bytes.fromhex(TV9_RAW_HEX)
    assert len(tv9_raw) == 14
    assert crc16_ccitt_false(tv9_raw[:-2]) == struct.unpack('<H', tv9_raw[-2:])[0]
    assert frame_cobs(tv9_raw).hex() == TV9_COBS_HEX

    tv10_raw = bytes.fromhex(TV10_RAW_HEX)
    assert len(tv10_raw) == 43
    assert crc16_ccitt_false(tv10_raw[:-2]) == struct.unpack('<H', tv10_raw[-2:])[0]
    assert frame_cobs(tv10_raw).hex() == TV10_COBS_HEX


def test_simulator_packet_builders():
    """Verifies build_csi_packet, build_node_status_packet, and build_command_ack_packet."""
    # CSI packet
    subs = [(20, 10) for _ in range(64)]
    csi_pkt = build_csi_packet(1, 1000000, -50, 6, 20, subs)
    assert len(csi_pkt) == 152
    assert csi_pkt[:2] == MAGIC_BYTES
    assert csi_pkt[2] == PKT_TYPE_CSI_DATA
    assert csi_pkt[3] == PROTOCOL_VERSION
    assert crc16_ccitt_false(csi_pkt[:-2]) == struct.unpack('<H', csi_pkt[-2:])[0]

    # Node status packet
    status_pkt = build_node_status_packet(42, 12345678000, heap_free=184320, uptime_ms=12345)
    assert len(status_pkt) == 43
    assert status_pkt[:2] == MAGIC_BYTES
    assert status_pkt[2] == PKT_TYPE_NODE_STATUS
    assert crc16_ccitt_false(status_pkt[:-2]) == struct.unpack('<H', status_pkt[-2:])[0]

    # Command ACK packet
    ack_pkt = build_command_ack_packet(101, CMD_SET_RATE, STATUS_SUCCESS)
    assert len(ack_pkt) == 14
    assert ack_pkt[:2] == MAGIC_BYTES
    assert ack_pkt[2] == PKT_TYPE_COMMAND_ACK
    assert crc16_ccitt_false(ack_pkt[:-2]) == struct.unpack('<H', ack_pkt[-2:])[0]


def test_mock_simulator_scenarios():
    """Verifies subcarrier mathematical profiles across scenarios."""
    sim = MockESP32Simulator(random_seed=42)

    # 1. EMPTY scenario: Mean should approximate base profile
    sim.scenario = SCENARIO_EMPTY
    empty_samples = [sim.generate_subcarriers(t_sec=0.0) for _ in range(50)]
    mean_empty = [sum(sample[k][0] for sample in empty_samples) / 50.0 for k in range(64)]
    for k in range(64):
        assert abs(mean_empty[k] - sim.base_profile[k]) < 1.0

    # 2. OCCUPIED scenario: 20% attenuation (0.80 * base profile)
    sim.scenario = SCENARIO_OCCUPIED
    occ_samples = [sim.generate_subcarriers(t_sec=0.0) for _ in range(50)]
    mean_occ = [sum(sample[k][0] for sample in occ_samples) / 50.0 for k in range(64)]
    for k in range(64):
        expected = 0.80 * sim.base_profile[k]
        assert abs(mean_occ[k] - expected) < 1.5

    # 3. MOTION scenario: High variance (> 100)
    sim.scenario = SCENARIO_MOTION
    motion_samples = [sim.generate_subcarriers(t_sec=0.0) for _ in range(50)]
    sub0_vals = [s[0][0] for s in motion_samples]
    sub0_mean = sum(sub0_vals) / len(sub0_vals)
    sub0_var = sum((x - sub0_mean) ** 2 for x in sub0_vals) / len(sub0_vals)
    assert sub0_var > 100.0, f"Motion variance must be high, got {sub0_var}"

    # 4. BREATHING scenario: 0.30 Hz modulation
    sim.scenario = SCENARIO_BREATHING
    t0_subs = sim.generate_subcarriers(t_sec=0.0)
    t_quarter_subs = sim.generate_subcarriers(t_sec=1.0 / (4.0 * 0.30))  # At quarter-cycle, peak sine = +2.5
    # Comparing carrier 0 values (base ~ 30)
    assert t_quarter_subs[0][0] >= t0_subs[0][0] - 1.0


def test_mock_simulator_command_processing():
    """Verifies command dispatch, parameter updates, and ACK responses."""
    sim = MockESP32Simulator()
    sim.setup_network()

    # Capture emitted ACKs
    emitted_acks = []
    sim.send_ack = lambda ack_pkt, addr=None: emitted_acks.append(ack_pkt)

    # 1. SET_RATE (50 Hz)
    rate_cmd = bytes.fromhex(TV3_RAW_HEX)
    sim.handle_command_bytes(rate_cmd)
    assert sim.rate_hz == 50
    assert len(emitted_acks) == 1
    ack = emitted_acks[-1]
    assert ack[8] == CMD_SET_RATE
    assert ack[9] == STATUS_SUCCESS

    # 2. SET_TRANSPORT (Mode 2 = UDP)
    transport_cmd = bytearray(MAGIC_BYTES)
    transport_cmd.extend([PKT_TYPE_COMMAND, PROTOCOL_VERSION])
    transport_cmd.extend(struct.pack('<I', 201))
    transport_cmd.append(CMD_SET_TRANSPORT)
    transport_cmd.extend(struct.pack('<H', 1))
    transport_cmd.append(2)  # UDP
    crc = crc16_ccitt_false(bytes(transport_cmd))
    transport_cmd.extend(struct.pack('<H', crc))

    sim.handle_command_bytes(bytes(transport_cmd))
    assert sim.transport_mode == 2
    assert emitted_acks[-1][9] == STATUS_SUCCESS

    # 3. SET_TARGET_IP (Manual: 192.168.1.100)
    target_cmd = bytes.fromhex(TV5_RAW_HEX)
    sim.handle_command_bytes(target_cmd)
    assert sim.target_mode == 1
    assert sim.target_ip == "192.168.1.100"
    assert emitted_acks[-1][9] == STATUS_SUCCESS

    # 4. SET_TARGET_IP (Auto-Revert: 0.0.0.0)
    revert_cmd = bytes.fromhex(TV6_RAW_HEX)
    sim.handle_command_bytes(revert_cmd)
    assert sim.target_mode == 0
    assert sim.target_ip == "127.0.0.1"
    assert emitted_acks[-1][9] == STATUS_SUCCESS

    # 5. PING_STATUS with invalid payload (Plen = 1) -> Must reject with STATUS_ERR_INVALID_PAYLOAD
    bad_ping = bytearray(MAGIC_BYTES)
    bad_ping.extend([PKT_TYPE_COMMAND, PROTOCOL_VERSION])
    bad_ping.extend(struct.pack('<I', 202))
    bad_ping.append(CMD_PING_STATUS)
    bad_ping.extend(struct.pack('<H', 1))
    bad_ping.append(0xFF)
    crc = crc16_ccitt_false(bytes(bad_ping))
    bad_ping.extend(struct.pack('<H', crc))

    sim.handle_command_bytes(bytes(bad_ping))
    assert emitted_acks[-1][9] == STATUS_ERR_INVALID_PAYLOAD

    # 6. REBOOT with invalid key -> Must reject with STATUS_ERR_EXEC_FAILED
    bad_reboot = bytearray(MAGIC_BYTES)
    bad_reboot.extend([PKT_TYPE_COMMAND, PROTOCOL_VERSION])
    bad_reboot.extend(struct.pack('<I', 203))
    bad_reboot.append(CMD_REBOOT)
    bad_reboot.extend(struct.pack('<H', 4))
    bad_reboot.extend(struct.pack('<I', 0x12345678))  # Wrong key
    crc = crc16_ccitt_false(bytes(bad_reboot))
    bad_reboot.extend(struct.pack('<H', crc))

    sim.handle_command_bytes(bytes(bad_reboot))
    assert emitted_acks[-1][9] == STATUS_ERR_EXEC_FAILED

    # 7. REBOOT with 0xDEADBEEF -> Must succeed
    good_reboot = bytes.fromhex(TV8_RAW_HEX)
    sim.handle_command_bytes(good_reboot)
    assert emitted_acks[-1][9] == STATUS_SUCCESS

    sim.stop()


def test_mock_simulator_timed_execution():
    """Verifies simulator runs for bounded duration and shuts down cleanly."""
    sim = MockESP32Simulator(
        command_port=5016,
        target_port=5015,
        rate_hz=100
    )
    start = time.monotonic()
    sim.run(duration_sec=0.2)
    elapsed = time.monotonic() - start
    assert 0.18 <= elapsed <= 1.0, f"Simulator timed execution out of bounds: {elapsed}s"
    assert not sim.running
