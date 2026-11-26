# TASK-03: Swift Hardware Ingest Layer (Serial COBS, UDP Socket, Hot-Switch Transport & Commands)

## Task Information
- **Task ID**: `TASK-03`
- **Title**: Swift Hardware Ingest Layer (SerialPort/COBS Decoder, UDP Socket Listener, Hot-Switch Transport Controller, Command Dispatcher)
- **Phase**: Phase 2 (Swift Ingest & DSP Engine)
- **Status**: Ready for Implementation

---

## Problem / Objective

The macOS application requires a robust, high-throughput ingestion layer capable of receiving binary frames from both USB Serial (at 921,600 baud) and Wi-Fi UDP datagrams (on port 5005) simultaneously or interchangeably.

Specifically, this task must implement:
1. **Serial Ingestion & Streaming COBS Decoder**: Continuously reads incoming byte streams from USB CDC-ACM / UART, scans for `0x00` frame delimiters, decodes Consistent Overhead Byte Stuffing (COBS), and extracts intact raw protocol frames without buffer overflow or frame tearing at 100 Hz.
2. **Wi-Fi UDP Datagram Ingestion**: Binds a high-performance `Network.framework` `NWListener` to IPv4 UDP port 5005, ingesting atomic datagram payloads without framing overhead.
3. **Wire Protocol Parser & CRC Validation**: Validates the 2-byte sync magic (`0xC5, 0x11`), protocol version (`0x01`), demultiplexes packet types (`0x01` CSI_DATA, `0x03` NODE_STATUS, `0x04` COMMAND_ACK), verifies CRC-16/CCITT-FALSE, and unpacks Little-Endian binary payloads into native Swift data models.
4. **Hot-Switch Transport Manager**: Seamlessly manages active transport modes (USB, UDP, BOTH), routes outgoing control commands, aggregates link performance metrics (packet rates, sequence gaps, CRC errors), and handles hot-plug events.
5. **Command Dispatcher**: Formulates command packets (`SET_RATE`, `SET_TRANSPORT`, `SET_TARGET_IP`, `PING_STATUS`, `REBOOT`), manages transaction sequence counters, transmits commands across active transport channels, and awaits asynchronous `COMMAND_ACK` responses with timeout and retry mechanisms.

---

## File Ownership

This task exclusively owns the following 7 files. No other task in Phase 2 or any other phase may modify these files:
- [macOS/CSIRadar/Transport/SerialTransport.swift](../../../../macOS/CSIRadar/Transport/SerialTransport.swift)
- [macOS/CSIRadar/Transport/UDPTransport.swift](../../../../macOS/CSIRadar/Transport/UDPTransport.swift)
- [macOS/CSIRadar/Transport/TransportManager.swift](../../../../macOS/CSIRadar/Transport/TransportManager.swift)
- [macOS/CSIRadar/Transport/COBSDecoder.swift](../../../../macOS/CSIRadar/Transport/COBSDecoder.swift)
- [macOS/CSIRadar/Protocol/WireProtocolParser.swift](../../../../macOS/CSIRadar/Protocol/WireProtocolParser.swift)
- [macOS/CSIRadar/Protocol/CommandDispatcher.swift](../../../../macOS/CSIRadar/Protocol/CommandDispatcher.swift)
- [macOS/CSIRadarTests/TransportTests.swift](../../../../macOS/CSIRadarTests/TransportTests.swift)

---

## Technical Specifications & Architecture

### 1. Streaming COBS Decoder (`COBSDecoder.swift`)
- Maintains an accumulation buffer for partial frame chunks.
- Identifies `0x00` delimiter bytes:
  - Flushes leading `0x00` padding.
  - Slices completed payload between consecutive delimiters.
  - In-place COBS decoding algorithm conforming to [WIRE_PROTOCOL.md Section 2.3.1](../../../../docs/WIRE_PROTOCOL.md#L317).
  - Emits decoded byte buffer to parser pipeline.
  - Drops corrupt frames where offset points beyond packet boundary without crashing.

### 2. Physical Transport Layers
- **Serial Transport (`SerialTransport.swift`)**:
  - Uses POSIX `termios` or `ORSSerialPort` abstraction for `/dev/cu.usbmodem*` and `/dev/cu.usbserial*`.
  - Configured at **921,600 baud, 8 data bits, 1 stop bit, no parity (8N1)**.
  - Runs background GCD read queue to ingest raw byte chunks immediately.
- **UDP Transport (`UDPTransport.swift`)**:
  - Uses Apple `Network.framework` (`NWListener` with `.udp` parameters) bound to port `5005`.
  - Ingests incoming datagrams directly, bypassing COBS decoder.
- **Transport Manager (`TransportManager.swift`)**:
  - Unified protocol interface `TransportDelegate` emitting parsed packets to the DSP engine.
  - Supports dynamic mode selection: `.usb`, `.udp`, `.both`.
  - Monitors sequence gaps to calculate real-time packet loss percentage and jitter.

### 3. Wire Protocol Parser (`WireProtocolParser.swift`)
- Implements CRC-16/CCITT-FALSE (poly `0x1021`, initial `0xFFFF`, reflect in/out `false`):
  - Fast 256-element table-driven lookup conforming to [WIRE_PROTOCOL.md Section 2.2](../../../../docs/WIRE_PROTOCOL.md#L246).
- Demultiplexes packets:
  - **`0x01` (`CSI_DATA`)**: Unpacks sequence, timestamp (µs), RSSI, channel, rate, subcarrier count $N$, and signed $[I_k, Q_k]$ pairs into `CSIRawFrame`.
  - **`0x03` (`NODE_STATUS`)**: Unpacks heap free, uptime (ms), AP RSSI, actual Hz, dropped frames, active gateway IP (converted to `String` e.g. "172.20.10.1"), and target mode into `NodeStatusTelemetry`.
  - **`0x04` (`COMMAND_ACK`)**: Unpacks sequence ID, command ID, status code (`STATUS_SUCCESS`, `STATUS_ERR_CRC`, etc.), and response payload.

### 4. Command Dispatcher (`CommandDispatcher.swift`)
- Methods for all supported commands:
  - `setRate(targetHz: UInt16) async throws -> CommandAck`
  - `setTransport(mode: TransportMode) async throws -> CommandAck`
  - `setTargetIP(ipString: String) async throws -> CommandAck` (supports `"0.0.0.0"` to revert to auto)
  - `requestNodeStatus() async throws -> CommandAck`
  - `rebootNode() async throws -> CommandAck` (embeds `0xDEADBEEF` key)
- Automatically encodes command packet, appends CRC-16, encodes with COBS (if sending over Serial), transmits, and awaits ACK with a 500 ms timeout.

---

## Acceptance Criteria

1. **COBS Decoding Golden Test**:
   - Decoding `0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000` recovers exact raw bytes `c5110101e903000080f0fa0200000000c406140004000afb0cfc0bfa09fdf2e0`.
2. **CRC-16 Table Golden Test**:
   - CRC-16 computation on ASCII `"123456789"` produces `0x29B1`.
   - CRC-16 validation passes for all 10 Golden Vectors in [WIRE_PROTOCOL.md Section 7](../../../../docs/WIRE_PROTOCOL.md#L700).
3. **CSI Frame Parsing ($N=64$)**:
   - Ingesting Test Vector 2 binary produces `CSIRawFrame` with:
     - `sequenceNumber == 2000`
     - `timestampUs == 100_000_000`
     - `rssi == -48`
     - `channel == 1`
     - `csiRateHz == 20`
     - `subcarriers.count == 64`
4. **Node Status Parsing**:
   - Ingesting Test Vector 10 binary produces `NodeStatusTelemetry` with:
     - `heapFree == 184320`
     - `uptimeMs == 12345`
     - `wifiRssi == -55`
     - `actualHz == 20`
     - `activeGatewayIP == "192.168.4.1"`
     - `targetMode == .autoGateway`
5. **Command Packet Encoding**:
   - Dispatching `setRate(targetHz: 50)` generates raw bytes matching Test Vector 3:
     `c511020165000000010200320046d7`.
   - Dispatching `setTargetIP("0.0.0.0")` generates raw bytes matching Test Vector 6:
     `c51102016800000003040000000000b1a3`.
6. **Hot-Switch Transport Handling**:
   - Switching from `.usb` to `.udp` stops serial parser polling and activates UDP listener without dropping application state or throwing unhandled exceptions.
7. **100 Hz Throughput**:
   - Parsing engine processes 100 consecutive 152-byte frames per second with < 5% CPU utilization on Apple Silicon and zero dropped frames.

---

## Test Plan & Verification Criteria

### Step 1: Run Swift Package Manager Test Suite
Execute the unit tests in `macOS/CSIRadarTests/TransportTests.swift`:
```bash
swift test --filter TransportTests
```
*Verification Criteria*: 100% test pass across all Golden Vectors (TV1 through TV10).

### Step 2: Stream Delimiter Boundary Stress Test
Simulate stream fragmentation by feeding fragmented byte slices (e.g. 1 byte, 7 bytes, 15 bytes) into `COBSDecoder`:
```swift
// Fragmented delivery test
decoder.processBytes(chunk1)
decoder.processBytes(chunk2)
// Verify full frame assembled and emitted upon trailing 0x00
```
*Verification Criteria*: Identical decoded packet emitted; zero frame corruption.

### Step 3: UDP Listener Ingestion Test
Send a synthetic UDP datagram to `127.0.0.1:5005` using netcat or Python:
```bash
python3 -c "
import socket
data = bytes.fromhex('c51103012a000000b018dcdf0200000000d002003930000000000000c914000000000003c0a8040100a17e')
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.sendto(data, ('127.0.0.1', 5005))
"
```
*Verification Criteria*: `TransportManager` receives datagram, unpacks `NodeStatusTelemetry` with `uptimeMs = 12345`, and emits to delegate within 2 ms.

### Step 4: Command Round-Trip Simulation
Verify `CommandDispatcher` serializes commands and parses simulated ACK responses:
```bash
swift test --filter CommandDispatcherTests
```
*Verification Criteria*: ACK with `STATUS_SUCCESS` resolves async call; timeout triggers if ACK not received within 500 ms.
