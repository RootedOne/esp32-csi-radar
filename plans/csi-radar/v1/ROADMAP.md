# ESP32-C6 CSI Room Presence & Radar System: Roadmap (v1)

This roadmap outlines the four-phase implementation, verification, and integration strategy for the ESP32-C6 CSI Room Presence & Radar System.

```mermaid
flowchart TD
    subgraph P1 ["Phase 1: ESP32-C6 Edge Firmware"]
        T01["TASK-01: Wi-Fi STA, Dynamic Gateway, Ping Trigger & Transports"]
        T02["TASK-02: CSI Engine, Command Parser & Node Status Telemetry"]
        M1{"Milestone 1: Firmware Wire-Ready (100 Hz USB/UDP)"}
        T01 --> M1
        T02 --> M1
    end

    subgraph P2 ["Phase 2: Swift Ingest & DSP Pipeline"]
        T03["TASK-03: Serial COBS & UDP Ingest, Hot-Switching & Commands"]
        T04["TASK-04: CSI Frame Buffer, Auto-Calibration, Presence & Breathing DSP"]
        M2{"Milestone 2: Swift DSP Pipeline Validated"}
        M1 --> T03
        M1 --> T04
        T03 --> M2
        T04 --> M2
    end

    subgraph P3 ["Phase 3: SwiftUI Radar & Dashboard"]
        T05["TASK-05: Stylized Proximity Radar Sweep & Live Subcarrier Visualizers"]
        T06["TASK-06: System Dashboard, Controls & Node Status Telemetry Panel"]
        M3{"Milestone 3: Complete Native macOS Radar App"}
        M2 --> T05
        M2 --> T06
        T05 --> M3
        T06 --> M3
    end

    subgraph P4 ["Phase 4: Integration, Loopback & Soak Testing"]
        T07["TASK-07: Hardware Loopback Harness & Mock ESP32 Simulator"]
        T08["TASK-08: 100 Hz Soak Testing, Chaos Transport Switching & Benchmarks"]
        M4{"Milestone 4: Production Release v1.0.0"}
        M3 --> T07
        M3 --> T08
        T07 --> M4
        T08 --> M4
    end
```

---

## Phase Breakdown

### Phase 1: ESP32-C6 Firmware Architecture
**Focus**: Low-latency edge firmware built on ESP-IDF v5.x for ESP32-C6 RISC-V SoC.
- **Tasks**:
  - [x] [TASK-01: Wi-Fi STA, Dynamic Gateway, Ping Trigger & Dual Transport Transmit](tasks/TASK-01.md) — `COMPLETED (PASS)`
  - [x] [TASK-02: CSI Capture Engine, Command Parser & Telemetry Node Status](tasks/TASK-02.md) — `COMPLETED (PASS)`
- **Dependencies**: None (Foundation layer).
- **Milestone 1 Exit Criteria**:
  1. ESP32-C6 connects to iPhone Hotspot / 802.11 AP and resolves `ip_info.gw` dynamically from `IP_EVENT_STA_GOT_IP`.
  2. FreeRTOS ping task fires at configured rate (20 Hz default, up to 100 Hz) to the resolved gateway IP.
  3. CSI callback extracts signed 8-bit I/Q subcarrier data, builds 152-byte CSI packets with valid CRC-16/CCITT-FALSE.
  4. Outgoing packets are delivered over USB Serial (COBS-encoded) and/or Wi-Fi UDP datagrams without crashing or memory leakage.
  5. Command dispatcher handles `SET_RATE`, `SET_TRANSPORT`, `SET_TARGET_IP`, `PING_STATUS`, and `REBOOT`, returning correct `COMMAND_ACK` frames.
  6. Phase exit verification documented in [PHASE-1-review.md](reviews/PHASE-1-review.md).

---

### Phase 2: Swift Ingest & DSP Engine
**Focus**: macOS Swift 5.9+ high-performance ingestion, framing disassembly, and digital signal processing.
- **Tasks**:
  - [x] [TASK-03: Swift Hardware Ingest Layer (Serial COBS, UDP Socket, Hot-Switch, Commands)](tasks/TASK-03.md) — `COMPLETED (PASS)`
  - [x] [TASK-04: Swift CSI DSP Pipeline & Presence Engine (Calibration, Motion, Occupancy, Breathing)](tasks/TASK-04.md) — `COMPLETED (PASS)`
- **Dependencies**: Milestone 1 (or Mock Generator from Phase 4 specification).
- **Milestone 2 Exit Criteria**:
  1. Serial COBS decoder processes byte stream at 921,600 baud, recovers frames with zero buffer underruns, and validates CRC-16 against Golden Vectors.
  2. UDP socket listener ingests port 5005 datagrams at up to 100 Hz with < 2 ms ingest latency.
  3. Auto-calibrator accumulates empty-room baseline ($N=200$ frames), computing subcarrier mean, variance, and noise floor.
  4. Real-time motion detector detects movement within 100 ms of stimulus using rolling subcarrier variance.
  5. Occupancy detector flags room presence via static baseline shift.
  6. Breathing detector filters 0.15–0.50 Hz band, accurately reporting simulated breathing rate (12–20 RPM) within $\pm 1$ BPM.
  7. Phase exit verification documented in [PHASE-2-review.md](reviews/PHASE-2-review.md).

---

### Phase 3: SwiftUI Radar & Dashboard UI
**Focus**: Hardware-accelerated macOS native user interface using SwiftUI and Metal Canvas.
- **Tasks**:
  - [x] [TASK-05: Stylized Proximity/Activity Radar Sweep & Real-time Visualizations](tasks/TASK-05.md) — `COMPLETED (PASS)`
  - [x] [TASK-06: System Dashboard, Controls & Node Status Telemetry Panel](tasks/TASK-06.md) — `COMPLETED (PASS)`
- **Dependencies**: Milestone 2.
- **Milestone 3 Exit Criteria**:
  1. Radar sweep view animates at a smooth 60 FPS with decaying phosphor trail, displaying active motion blips across range/angle projections.
  2. Subcarrier visualizer renders all 64 subcarrier amplitudes and variance deviations with real-time 20–100 Hz refresh.
  3. Respiration waveform displays clean filtered respiratory oscillations with live RPM readout and breathing confidence metric.
  4. Control panel allows instantaneous one-click rate switching (20 Hz / 100 Hz), transport mode selection (USB / UDP / BOTH), and manual IP override.
  5. Node status panel displays AP RSSI, active sampling Hz, dropped frames, active gateway IP, and node uptime with live health indicator.
  6. Phase exit verification documented in [PHASE-3-review.md](reviews/PHASE-3-review.md).

---

### Phase 4: Integration, Loopback Harness & Soak Testing
**Focus**: End-to-end automated verification, hardware simulation, saturation benchmarks, and soak stability.
- **Tasks**:
  - [x] [TASK-07: End-to-End Hardware Loopback Harness & Mock Generator](tasks/TASK-07.md) — `COMPLETED (PASS)`
  - [x] [TASK-08: Long-run Soak, Hot-Switching Chaos, Rate Saturation & Performance Benchmarking](tasks/TASK-08.md) — `COMPLETED (PASS)`
- **Dependencies**: Milestone 3.
- **Milestone 4 Exit Criteria**:
  1. Python mock simulator (`tools/mock_esp32_simulator.py`) generates bit-accurate CSI streams and responds to commands over pseudo-terminal (pty) and UDP.
  2. Automated loopback test suite runs headless and verifies 100% packet integrity, CRC-16 checks, and command-response cycles.
  3. Soak testing runs continuously for 2+ hours at 100 Hz (over 720,000 frames) with zero fatal memory leaks (`heap_free` slope $\ge 0$) and zero unhandled crashes.
  4. Transport chaos runner randomly toggles between USB, UDP, and BOTH at 5 Hz while verifying zero parser deadlock or memory exhaustion.
  5. Complete test traceability and review documented in [PHASE-4-review.md](reviews/PHASE-4-review.md).

---

## Milestones Summary

| Milestone | Target Deliverable | Exit Condition | Traceability Review | Status |
| :--- | :--- | :--- | :--- | :--- |
| **M1** | ESP32-C6 Production Firmware | Builds clean under ESP-IDF v5.x; transmits CSI & Telemetry; parses all 5 commands | [PHASE-1-review.md](reviews/PHASE-1-review.md) | **PASSED** |
| **M2** | Swift Ingest & DSP Engine | Decodes COBS & UDP; executes auto-calibration, motion, presence & breathing filters | [PHASE-2-review.md](reviews/PHASE-2-review.md) | **PASSED** |
| **M3** | SwiftUI Radar & Controls | 60 FPS radar sweep, live subcarrier graphs, control panel, node status telemetry | [PHASE-3-review.md](reviews/PHASE-3-review.md) | **PASSED** |
| **M4** | Production Release v1.0.0 | Automated mock harness passes; 100 Hz 2-hour soak test passes; zero packet corruption | [PHASE-4-review.md](reviews/PHASE-4-review.md) | **PASSED** |
