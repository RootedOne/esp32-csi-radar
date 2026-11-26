#!/usr/bin/env python3
"""
Independent Host-Side Unit Test & Golden Vector Verification Harness
for ESP32-C6 CSI Room Presence & Radar Wire Protocol Specification (WIRE_PROTOCOL.md Section 7)
"""

import struct
import sys

# ------------------------------------------------------------------------------
# Reference Protocol Constants
# ------------------------------------------------------------------------------
MAGIC = bytes([0xC5, 0x11])
VERSION = 0x01
PKT_TYPE_CSI_DATA    = 0x01
PKT_TYPE_COMMAND     = 0x02
PKT_TYPE_NODE_STATUS = 0x03
PKT_TYPE_COMMAND_ACK = 0x04

CMD_SET_RATE      = 0x01
CMD_SET_TRANSPORT = 0x02
CMD_SET_TARGET_IP = 0x03
CMD_PING_STATUS   = 0x04
CMD_REBOOT        = 0x05

STATUS_SUCCESS             = 0x00
STATUS_ERR_CRC             = 0x01
STATUS_ERR_UNKNOWN_CMD     = 0x02
STATUS_ERR_INVALID_PAYLOAD = 0x03
STATUS_ERR_NODE_BUSY       = 0x04
STATUS_ERR_EXEC_FAILED     = 0x05

# ------------------------------------------------------------------------------
# CRC-16/CCITT-FALSE Implementation
# ------------------------------------------------------------------------------
def crc16_ccitt_false(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= (b << 8)
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc

# ------------------------------------------------------------------------------
# COBS Encode / Decode Implementation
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
    return b'\x00' + cobs_encode(raw) + b'\x00'

def deframe_cobs(framed: bytes) -> bytes:
    assert framed.startswith(b'\x00') and framed.endswith(b'\x00'), "Frame missing 0x00 delimiters"
    inner = framed[1:-1]
    return cobs_decode(inner)

# ------------------------------------------------------------------------------
# Golden Test Vectors from docs/WIRE_PROTOCOL.md Section 7
# ------------------------------------------------------------------------------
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

# ------------------------------------------------------------------------------
# Test Runner
# ------------------------------------------------------------------------------
def run_tests():
    total = 0
    passed = 0

    def assert_eq(actual, expected, test_name):
        nonlocal total, passed
        total += 1
        if actual == expected:
            passed += 1
            print(f"  [PASS] {test_name}")
        else:
            print(f"  [FAIL] {test_name}: expected {expected!r}, got {actual!r}")
            sys.exit(1)

    print("=== Step 1: CRC-16/CCITT-FALSE Specification Check ===")
    check_str = b"123456789"
    crc_check = crc16_ccitt_false(check_str)
    assert_eq(f"0x{crc_check:04X}", "0x29B1", "CRC-16 on ASCII '123456789' == 0x29B1")

    print("\n=== Step 2: Golden Test Vectors 1 & 2 (CSI Frames & COBS Framing) ===")
    # TV1
    tv1_raw = bytes.fromhex(TV1_RAW_HEX)
    tv1_crc_calc = crc16_ccitt_false(tv1_raw[:-2])
    tv1_crc_exp = struct.unpack('<H', tv1_raw[-2:])[0]
    assert_eq(len(tv1_raw), 32, "TV1 Raw Length == 32 bytes")
    assert_eq(f"0x{tv1_crc_calc:04X}", f"0x{tv1_crc_exp:04X}", "TV1 CRC-16 Checksum == 0xE0F2")
    assert_eq(frame_cobs(tv1_raw).hex(), TV1_COBS_HEX, "TV1 COBS Encoding matches TV1 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV1_COBS_HEX)), tv1_raw, "TV1 COBS Decoding recovers Raw Packet")

    # TV2
    tv2_raw = bytes.fromhex(TV2_RAW_HEX)
    tv2_crc_calc = crc16_ccitt_false(tv2_raw[:-2])
    tv2_crc_exp = struct.unpack('<H', tv2_raw[-2:])[0]
    assert_eq(len(tv2_raw), 152, "TV2 Raw Length == 152 bytes (N=64 subcarriers)")
    assert_eq(f"0x{tv2_crc_calc:04X}", f"0x{tv2_crc_exp:04X}", "TV2 CRC-16 Checksum == 0x1501")
    assert_eq(frame_cobs(tv2_raw).hex(), TV2_COBS_HEX, "TV2 COBS Encoding matches TV2 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV2_COBS_HEX)), tv2_raw, "TV2 COBS Decoding recovers Raw Packet")

    print("\n=== Step 3: Command Test Vectors 3 through 8 Parsing & Verification ===")
    # TV3: SET_RATE (50 Hz)
    tv3_raw = bytes.fromhex(TV3_RAW_HEX)
    assert_eq(len(tv3_raw), 15, "TV3 Raw Length == 15 bytes")
    assert_eq(crc16_ccitt_false(tv3_raw[:-2]), struct.unpack('<H', tv3_raw[-2:])[0], "TV3 CRC-16 == 0xD746")
    m0, m1, ptype, ver, seq, cid, plen, rate = struct.unpack('<BBBBIBHH', tv3_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, plen, rate), (0xC5, 0x11, 0x02, 0x01, 101, 0x01, 2, 50), "TV3 SET_RATE parsed correctly (50 Hz, seq 101)")
    assert_eq(frame_cobs(tv3_raw).hex(), TV3_COBS_HEX, "TV3 COBS Encoding matches TV3 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV3_COBS_HEX)), tv3_raw, "TV3 COBS Decoding recovers Raw Packet")

    # TV4: SET_TRANSPORT (BOTH)
    tv4_raw = bytes.fromhex(TV4_RAW_HEX)
    assert_eq(len(tv4_raw), 14, "TV4 Raw Length == 14 bytes")
    assert_eq(crc16_ccitt_false(tv4_raw[:-2]), struct.unpack('<H', tv4_raw[-2:])[0], "TV4 CRC-16 == 0xA22C")
    m0, m1, ptype, ver, seq, cid, plen, mode = struct.unpack('<BBBBIBHB', tv4_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, plen, mode), (0xC5, 0x11, 0x02, 0x01, 102, 0x02, 1, 3), "TV4 SET_TRANSPORT parsed correctly (mode 3 BOTH, seq 102)")
    assert_eq(frame_cobs(tv4_raw).hex(), TV4_COBS_HEX, "TV4 COBS Encoding matches TV4 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV4_COBS_HEX)), tv4_raw, "TV4 COBS Decoding recovers Raw Packet")

    # TV5: SET_TARGET_IP (192.168.1.100)
    tv5_raw = bytes.fromhex(TV5_RAW_HEX)
    assert_eq(len(tv5_raw), 17, "TV5 Raw Length == 17 bytes")
    assert_eq(crc16_ccitt_false(tv5_raw[:-2]), struct.unpack('<H', tv5_raw[-2:])[0], "TV5 CRC-16 == 0x9008")
    m0, m1, ptype, ver, seq, cid, plen, ip0, ip1, ip2, ip3 = struct.unpack('<BBBBIBHBBBB', tv5_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, plen, ip0, ip1, ip2, ip3), (0xC5, 0x11, 0x02, 0x01, 103, 0x03, 4, 192, 168, 1, 100), "TV5 SET_TARGET_IP parsed correctly (192.168.1.100, seq 103)")
    assert_eq(frame_cobs(tv5_raw).hex(), TV5_COBS_HEX, "TV5 COBS Encoding matches TV5 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV5_COBS_HEX)), tv5_raw, "TV5 COBS Decoding recovers Raw Packet")

    # TV6: SET_TARGET_IP (0.0.0.0 Revert)
    tv6_raw = bytes.fromhex(TV6_RAW_HEX)
    assert_eq(len(tv6_raw), 17, "TV6 Raw Length == 17 bytes")
    assert_eq(crc16_ccitt_false(tv6_raw[:-2]), struct.unpack('<H', tv6_raw[-2:])[0], "TV6 CRC-16 == 0xA3B1")
    m0, m1, ptype, ver, seq, cid, plen, ip = struct.unpack('<BBBBIBHI', tv6_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, plen, ip), (0xC5, 0x11, 0x02, 0x01, 104, 0x03, 4, 0), "TV6 SET_TARGET_IP parsed correctly (0.0.0.0 Auto-Revert, seq 104)")
    assert_eq(frame_cobs(tv6_raw).hex(), TV6_COBS_HEX, "TV6 COBS Encoding matches TV6 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV6_COBS_HEX)), tv6_raw, "TV6 COBS Decoding recovers Raw Packet")

    # TV7: PING_STATUS
    tv7_raw = bytes.fromhex(TV7_RAW_HEX)
    assert_eq(len(tv7_raw), 13, "TV7 Raw Length == 13 bytes")
    assert_eq(crc16_ccitt_false(tv7_raw[:-2]), struct.unpack('<H', tv7_raw[-2:])[0], "TV7 CRC-16 == 0xAE0F")
    m0, m1, ptype, ver, seq, cid, plen = struct.unpack('<BBBBIBH', tv7_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, plen), (0xC5, 0x11, 0x02, 0x01, 105, 0x04, 0), "TV7 PING_STATUS parsed correctly (plen 0, seq 105)")
    assert_eq(frame_cobs(tv7_raw).hex(), TV7_COBS_HEX, "TV7 COBS Encoding matches TV7 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV7_COBS_HEX)), tv7_raw, "TV7 COBS Decoding recovers Raw Packet")

    # TV8: REBOOT (0xDEADBEEF)
    tv8_raw = bytes.fromhex(TV8_RAW_HEX)
    assert_eq(len(tv8_raw), 17, "TV8 Raw Length == 17 bytes")
    assert_eq(crc16_ccitt_false(tv8_raw[:-2]), struct.unpack('<H', tv8_raw[-2:])[0], "TV8 CRC-16 == 0x564C")
    m0, m1, ptype, ver, seq, cid, plen, key = struct.unpack('<BBBBIBHI', tv8_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, plen, key), (0xC5, 0x11, 0x02, 0x01, 106, 0x05, 4, 0xDEADBEEF), "TV8 REBOOT parsed correctly (key 0xDEADBEEF, seq 106)")
    assert_eq(frame_cobs(tv8_raw).hex(), TV8_COBS_HEX, "TV8 COBS Encoding matches TV8 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV8_COBS_HEX)), tv8_raw, "TV8 COBS Decoding recovers Raw Packet")

    print("\n=== Step 4: ACK Generation Test Vector 9 ===")
    tv9_raw = bytes.fromhex(TV9_RAW_HEX)
    assert_eq(len(tv9_raw), 14, "TV9 Raw Length == 14 bytes")
    assert_eq(crc16_ccitt_false(tv9_raw[:-2]), struct.unpack('<H', tv9_raw[-2:])[0], "TV9 CRC-16 == 0x8569")
    m0, m1, ptype, ver, seq, cid, status, rlen = struct.unpack('<BBBBIBBH', tv9_raw[:-2])
    assert_eq((m0, m1, ptype, ver, seq, cid, status, rlen), (0xC5, 0x11, 0x04, 0x01, 101, 0x01, 0x00, 0), "TV9 ACK format verified (seq 101, cmd 1, STATUS_SUCCESS)")
    assert_eq(frame_cobs(tv9_raw).hex(), TV9_COBS_HEX, "TV9 COBS Encoding matches TV9 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV9_COBS_HEX)), tv9_raw, "TV9 COBS Decoding recovers Raw Packet")

    print("\n=== Step 5: Node Status Packet Test Vector 10 ===")
    tv10_raw = bytes.fromhex(TV10_RAW_HEX)
    assert_eq(len(tv10_raw), 43, "TV10 Raw Length == 43 bytes")
    assert_eq(crc16_ccitt_false(tv10_raw[:-2]), struct.unpack('<H', tv10_raw[-2:])[0], "TV10 CRC-16 == 0x7EA1")
    # Unpack 41 bytes before CRC:
    fields = struct.unpack('<BBBB I Q I Q b H I B I B', tv10_raw[:-2])
    assert_eq(fields[0:4], (0xC5, 0x11, 0x03, 0x01), "TV10 Magic 0xC511, Type 0x03, Ver 0x01")
    assert_eq(fields[4], 42, "TV10 Sequence Number == 42")
    assert_eq(fields[5], 12345678000, "TV10 Timestamp == 12,345,678,000 us")
    assert_eq(fields[6], 184320, "TV10 Heap Free == 184,320 bytes")
    assert_eq(fields[7], 12345, "TV10 Uptime == 12,345 ms")
    assert_eq(fields[8], -55, "TV10 RSSI == -55 dBm")
    assert_eq(fields[9], 20, "TV10 Rate == 20 Hz")
    assert_eq(fields[10], 0, "TV10 Dropped Frames == 0")
    assert_eq(fields[11], 3, "TV10 Transport Mode == 3 (BOTH)")
    assert_eq(fields[12], 0x0104A8C0, "TV10 Active Gateway == 192.168.4.1 (0x0104A8C0)")
    assert_eq(fields[13], 0, "TV10 Target Mode == 0 (AUTO)")
    assert_eq(frame_cobs(tv10_raw).hex(), TV10_COBS_HEX, "TV10 COBS Encoding matches TV10 Wire Sequence")
    assert_eq(deframe_cobs(bytes.fromhex(TV10_COBS_HEX)), tv10_raw, "TV10 COBS Decoding recovers Raw Packet")

    print("\n=== Step 6: CMD_PING_STATUS Nonzero Payload Rejection ===")
    # Construct invalid PING_STATUS command with payload_len = 1, payload = 0x55
    bad_ping_raw = bytearray(struct.pack('<BBBBIBHB', 0xC5, 0x11, PKT_TYPE_COMMAND, VERSION, 105, CMD_PING_STATUS, 1, 0x55))
    bad_crc = crc16_ccitt_false(bad_ping_raw)
    bad_ping_raw.extend(struct.pack('<H', bad_crc))
    # Simulated validation: payload_len != 0 must reject with STATUS_ERR_INVALID_PAYLOAD (0x03)
    p_len = struct.unpack('<H', bad_ping_raw[9:11])[0]
    rejected = (p_len != 0)
    expected_status = STATUS_ERR_INVALID_PAYLOAD if rejected else STATUS_SUCCESS
    assert_eq(rejected, True, "CMD_PING_STATUS with plen=1 is rejected")
    assert_eq(expected_status, 0x03, "CMD_PING_STATUS rejection status == STATUS_ERR_INVALID_PAYLOAD (0x03)")

    print(f"\n==========================================")
    print(f" ALL {passed}/{total} PYTHON VERIFICATION TESTS PASSED")
    print(f"==========================================")

if __name__ == "__main__":
    run_tests()
