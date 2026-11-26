# TASK-07: End-to-End Hardware Loopback Harness & Mock Generator

## Task Information
- **Task ID**: `TASK-07`
- **Title**: End-to-End Hardware Loopback Harness & Mock Generator
- **Phase**: Phase 4 (Integration, Loopback Harness & Soak Testing)
- **Status**: Ready for Implementation

---

## Problem / Objective

Robust continuous integration, DSP verification, and UI testing require the ability to run automated end-to-end regression tests without relying on physical ESP32-C6 hardware or live RF environments.

This task implements a high-fidelity hardware simulation and loopback testing harness:
1. **Python Mock ESP32-C6 Simulator (`mock_esp32_simulator.py`)**:
   - Creates a virtual pseudo-terminal (pty) pair acting as `/dev/cu.usbmodem_mock` for USB Serial CDC-ACM.
   - Binds a UDP socket transmitting datagrams to port 5005.
   - Generates mathematically accurate 152-byte CSI packets ($N=64$) encoded with COBS and CRC-16/CCITT-FALSE.
   - Simulates physical RF phenomena:
     - Baseline static multipath reflections across 64 subcarriers.
     - Gaussian channel noise floor.
     - Simulated room occupancy (static amplitude centroid attenuation).
     - Simulated body motion (burst subcarrier variance spikes).
     - Simulated human respiration (0.15–0.50 Hz sinusoidal phase/amplitude modulation).
   - Ingests commands (`SET_RATE`, `SET_TRANSPORT`, `SET_TARGET_IP`, `PING_STATUS`, `REBOOT`) and responds with bit-accurate `COMMAND_ACK` packets.
   - Emits 1.0 Hz `NODE_STATUS` telemetry packets with dynamic uptime, heap, and AP RSSI.
2. **PCAP & Trace Replay Harness (`pcap_replay_harness.py`)**:
   - Replays recorded raw CSI session captures or pcap dumps with accurate microsecond inter-packet timing.
3. **Automated End-to-End Swift Loopback Tests (`EndToEndLoopbackTests.swift`)**:
   - Connects the Swift ingestion engine to the Python mock simulator over local loopback (`127.0.0.1:5005` and virtual serial).
   - Automatically executes the full detection suite (Auto-Calibration, Motion Detection, Occupancy Detection, Breathing BPM estimation) and verifies criteria.
4. **Mock Simulator Unit Tests (`test_mock_simulator.py`)**:
   - Standalone pytest suite verifying CRC-16 computation, COBS encoding, rate regulation, and command ACK correctness against [WIRE_PROTOCOL.md Section 7](../../../../docs/WIRE_PROTOCOL.md#L700).

---

## File Ownership

This task exclusively owns the following 4 files. No other task in Phase 4 or any other phase may modify these files:
- [tools/mock_esp32_simulator.py](../../../../tools/mock_esp32_simulator.py)
- [tools/pcap_replay_harness.py](../../../../tools/pcap_replay_harness.py)
- [macOS/CSIRadarTests/EndToEndLoopbackTests.swift](../../../../macOS/CSIRadarTests/EndToEndLoopbackTests.swift)
- [tests/test_mock_simulator.py](../../../../tests/test_mock_simulator.py)

---

## Technical Specifications & Architecture

### 1. Mock ESP32 Simulator (`mock_esp32_simulator.py`)
- **Transport Interfaces**:
  - Virtual Serial: Allocates master/slave pty pair via Python `os.openpty()`. Creates symbolic link to `/tmp/tty_esp32_mock`.
  - UDP Socket: Sends UDP datagrams to `127.0.0.1:5005`; listens on `127.0.0.1:5006` for incoming host commands.
- **RF Channel Simulation Engine**:
  - Base subcarrier profile: $H_{\text{base}, k} = 30 + 10 \cdot \sin(k / 8)$.
  - Injected Scenarios:
    - `SCENARIO_EMPTY`: $H_k(t) = H_{\text{base}, k} + \mathcal{N}(0, 1.0)$.
    - `SCENARIO_OCCUPIED`: $H_k(t) = 0.8 \cdot H_{\text{base}, k} + \mathcal{N}(0, 1.2)$.
    - `SCENARIO_MOTION`: $H_k(t) = H_{\text{base}, k} + \mathcal{N}(0, 15.0)$.
    - `SCENARIO_BREATHING`: $H_k(t) = H_{\text{base}, k} + 2.5 \cdot \sin(2\pi \cdot f_{\text{resp}} \cdot t) + \mathcal{N}(0, 0.5)$.
- **Command Handling**:
  - Listens for Packet Type `0x02`.
  - Updates rate on `SET_RATE`, updates target IP on `SET_TARGET_IP` (handles `0.0.0.0` revert), switches output on `SET_TRANSPORT`.
  - Generates `COMMAND_ACK` with matching sequence number and valid CRC-16.

### 2. PCAP Replay Harness (`pcap_replay_harness.py`)
- Reads raw binary frame logs recorded during live room testing.
- Regulates pacing using high-resolution monotonic timer (`time.perf_counter()`), supporting $1\times$, $2\times$, or step-by-step playback.

### 3. Swift End-to-End Loopback Tests (`EndToEndLoopbackTests.swift`)
- Spawns `mock_esp32_simulator.py` as a sub-process.
- Connects `TransportManager` to mock UDP/Serial.
- Executes automated test protocol:
  1. Trigger Auto-Calibration: Verifies calibration completes with baseline established.
  2. Command Mock to inject Motion: Verifies host enters `motionActive`.
  3. Command Mock to inject Static Occupant: Verifies host enters `occupiedStatic`.
  4. Command Mock to inject 18 RPM Breathing: Verifies host measures $18.0 \pm 1.0\text{ RPM}$.
  5. Dispatch `SET_RATE (100)`: Verifies mock rate switches to 100 Hz and host measures ~100 Hz.
  6. Dispatch `SET_TARGET_IP ("0.0.0.0")`: Verifies target mode resets to 0 (Auto).

---

## Acceptance Criteria

1. **Mock Simulator Bit-Accuracy**:
   - Packets generated by simulator pass CRC-16 checks in `WireProtocolParser`.
   - Command handling responds to Golden Vectors with corresponding Golden ACKs.
2. **Automated Loopback Calibration**:
   - `EndToEndLoopbackTests` establishes calibration baseline within 10 seconds of mock execution.
3. **Automated Motion Verification**:
   - Simulated motion burst triggers `PresenceState.motionActive` within 200 ms of mock injection.
4. **Automated Occupancy Verification**:
   - Simulated occupancy step triggers `PresenceState.occupiedStatic` within 2 seconds.
5. **Automated Breathing Accuracy**:
   - Injected 18 RPM sinusoidal signal produces estimated breathing rate between 17.0 and 19.0 BPM with > 80% confidence score.
6. **Command Dispatch & ACK Loopback**:
   - All 5 command types (`SET_RATE`, `SET_TRANSPORT`, `SET_TARGET_IP`, `PING_STATUS`, `REBOOT`) successfully round-trip through the mock simulator with matching sequence numbers and `STATUS_SUCCESS`.

---

## Test Plan & Verification Criteria

### Step 1: Run Python Mock Simulator Unit Tests
Execute pytest:
```bash
pytest tests/test_mock_simulator.py -v
```
*Verification Criteria*: 100% test pass on packet generation, CRC calculation, COBS framing, and command handling.

### Step 2: Run Swift End-to-End Loopback Test Suite
Run xcodebuild / swift test for integration suite:
```bash
swift test --filter EndToEndLoopbackTests
```
*Verification Criteria*: Sub-process launches mock simulator, runs 6 verification phases, and exits with 0 test failures.

### Step 3: PCAP Replay Pacing Test
Run pcap replay harness with dry-run verification:
```bash
python3 tools/pcap_replay_harness.py --input tests/data/sample_100hz_csi.bin --verify-only
```
*Verification Criteria*: Reports valid packet count, zero CRC mismatches, and verified mean rate.
