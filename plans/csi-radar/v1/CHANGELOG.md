# ESP32-C6 CSI Room Presence & Radar System: Changelog

All notable changes, architectural milestones, and task deliverables for the ESP32-C6 CSI Room Presence & Radar System project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [1.0.0] - 2026-11-21

### Completed: Phase 4 (Integration, Loopback Harness & Soak Testing)
- **TASK-07 (End-to-End Hardware Loopback Harness & Mock Generator)**:
  - Implemented `tools/mock_esp32_simulator.py`: bit-accurate software simulator generating standard 152-byte CSI frames (`0x01`), 43-byte Node Status telemetry (`0x03`), and 14-byte Command ACKs (`0x04`) matching `docs/WIRE_PROTOCOL.md` bit-for-bit. Supports scenarios for empty room, occupied static, active motion, and respiratory oscillations across dual pseudo-terminal (pty) and UDP sockets.
  - Implemented `tools/pcap_replay_harness.py`: high-fidelity packet capture playback engine reconstructing raw CSI streams with microsecond inter-frame timing and standalone verification mode (`--verify-only`).
  - Implemented `macOS/CSIRadarTests/EndToEndLoopbackTests.swift`: full headless integration test suite validating auto-calibration baseline acquisition, motion detection response (< 150 ms), static occupancy shift transitions, breathing rate estimation (18.0 RPM ± 1 RPM at > 80% confidence), telemetry parsing, and dynamic target IP switching / 0.0.0.0 auto-revert.
- **TASK-08 (Long-run Soak, Hot-Switching Chaos, Rate Saturation & Performance Benchmarking)**:
  - Implemented `tools/soak_chaos_runner.py`: soak and chaos resilience test suite stressing parser and state machines under high-frequency 5 Hz transport mode transitions (USB, UDP, BOTH), injecting randomized corrupted frames, asserting zero CRC leaks, zero memory growth (`heap_delta = 0`, RSS delta < 0.05 MB), and 100% frame stream recovery.
  - Implemented `tools/benchmark_throughput.py`: wire-rate saturation and microsecond latency benchmarking tool achieving > 17,000 frames/sec parser throughput and 100 Hz sustained link processing without packet loss.
  - Implemented `macOS/CSIRadarTests/SoakStressTests.swift`: 10,000-frame saturation test, multi-gigabyte ingestion memory stability test, corrupted packet recovery test, and re-entrant concurrent command/frame parsing zero-deadlock test.
  - Implemented Pytest test suite (`tests/test_mock_simulator.py` and `tests/test_performance_benchmarks.py`) validating CRC-16 standard checks, all 10 Golden Packet Vectors, simulator packet builders, timed playback, and parser SLA thresholds.
- **Verification & Sign-off**:
  - Independent Build & Integration Validator: 100% pass rate across all 13 Python test targets (`python3 -m pytest tests/` in 1.28s) and all 63 Swift test targets across 7 suites (`swift test` in 1.68s).
  - Soak & Chaos Runner verification: Certified `PASS` in `soak_report.json` with 0 CRC errors, 0 memory leaks (`heap_delta_bytes = 0`), and zero unhandled exceptions.
  - Hardware Serial Probe: Clean CDC-ACM port opening on `/dev/cu.usbmodem11401` at 921,600 baud.
  - All 12 rows in `PHASE-4-review.md` verified `PASS`.
  - Master Feature Traceability Matrix: All 7 requested system features verified `PASS`.
  - Milestone M4 achieved: System declared Production Release v1.0.0 ready.

---

## [1.0.0-p3] - 2026-11-20

### Completed: Phase 3 (SwiftUI Radar & Dashboard UI)
- **TASK-05 (Stylized Proximity/Activity Radar Sweep & Real-Time Visualizations)**:
  - Implemented `RadarSweepView`: high-performance Plan Position Indicator (PPI) circular radar display with dark sci-fi aesthetic, range rings (1m, 2m, 3m, 4m), $30^\circ$ azimuth guides, 120-degree exponential phosphor decay trail ($\alpha = 0.38 \cdot (1-t)^{2.2}$), and glowing radar blips fading over sweep cycle.
  - Implemented `SubcarrierAmplitudeGraphView`: real-time 64-carrier spectrum ($|H_k|$) with color-coded active data (cyan), pilot tones (amber), null/guard bands dimmed, and shaded baseline envelope overlay ($\mu_k \pm 2\sigma_k$).
  - Implemented `VarianceHistoryGraphView`: scrolling 15-second time-series area/line chart with threshold line and room state tint (empty $\to$ cyan, occupied $\to$ amber, motion $\to$ orange/red).
  - Implemented `BreathingWaveformView`: continuous scrolling CRT oscilloscope with detected peak markers, bold RPM digital readout, gradient confidence meter, and presence status badges.
  - Implemented `RadarSweepViewModel`: `@MainActor` state manager decoupling background 100 Hz frame ingestion from 60 FPS / ProMotion display clock via an atomic staging lock (`NSLock`), maintaining < 0.9 ms per frame display tick latency.
- **TASK-06 (System Dashboard, Controls & Node Status Telemetry Panel)**:
  - Implemented `DashboardView`: unified multi-column macOS command center embedding radar sweep, breathing wave, subcarrier spectrum, variance waterfall, control panel, and telemetry grid.
  - Implemented `ControlPanelView`: instant rate selectors (20 Hz, 50 Hz, 100 Hz Max Perf) + slider, transport mode hot-switcher (USB/UDP/Both), static IPv4 override + one-click `0.0.0.0` auto-gateway revert, 200-frame calibration trigger with progress bar, and safety-alerted reboot (`0xDEADBEEF`).
  - Implemented `NodeStatusView`: 6 live metric cards (RSSI with dynamic RF color health, actual vs target Hz, dropped frames & loss %, transport badge, active destination IP with `[AUTO]` vs `[MANUAL]` badge, uptime & free heap).
  - Implemented `DashboardViewModel`: master coordinator wiring `TransportManager`, `CommandDispatcher`, and `RadarSweepViewModel`.
  - Configured `CSIRadarApp.swift` and updated `Package.swift` with executable target and product, enabling `swift run CSIRadarApp`.
- **Verification & Sign-off**:
  - Independent Build & UI Validator (S3): 100% pass rate across all 54 tests in 5 suites (`RadarSweepViewModelTests`, `DashboardViewModelTests`, `CommandDispatcherTests`, `TransportTests`, `DSPPipelineTests`), all 12 rows in `PHASE-3-review.md` verified `PASS`.
  - Independent Safety Auditor (S4): Certified `PASS` on `@MainActor` UI isolation, decoupled 60 FPS display rendering under 100 Hz ingestion, and full control/telemetry wire protocol binding.
  - Clean compilation with zero compiler warnings (`-Xswiftc -warnings-as-errors`); executable app binary built cleanly (`CSIRadarApp`, Mach-O 64-bit arm64, 2.9 MB).

---

## [1.0.0-p2] - 2026-11-20

### Completed: Phase 2 (Swift Ingest & DSP Pipeline)
- **TASK-03 (Swift Hardware Ingest Layer: Serial COBS, UDP Socket, Hot-Switch & Commands)**:
  - Initialized `macOS/Package.swift` targeting macOS 14+ (Sonoma/Sequoia), Swift 5.9+.
  - Implemented streaming `COBSDecoder` scanning for `0x00` delimiters with multi-chunk accumulation and defensive non-zero `startIndex` sub-slice normalization.
  - Implemented 256-entry table-driven `WireProtocolParser` for CRC-16/CCITT-FALSE (`0x29B1` on `"123456789"`), demultiplexing CSI frames (`0x01`), Node Status telemetry (`0x03`), and Command ACKs (`0x04`).
  - Implemented POSIX `SerialTransport` at 921,600 baud with `NSRecursiveLock` re-entrant safety.
  - Implemented Apple `Network.framework` `UDPTransport` on port 5005 with atomic single-resume checked continuation protection.
  - Implemented `TransportManager` providing zero-drop hot-switching between `.usb`, `.udp`, and `.both` with sequence ring-buffer deduplication and thread-safe parsing serialization.
  - Implemented `CommandDispatcher` formulating `SET_RATE`, `SET_TRANSPORT`, `SET_TARGET_IP` (with `0.0.0.0` auto-revert), `PING_STATUS`, and `REBOOT` (`0xDEADBEEF`), handling asynchronous ACK correlation with 500 ms timeout.
- **TASK-04 (Swift CSI DSP Pipeline & Presence Engine)**:
  - Implemented thread-safe `CSIFrameBuffer` storing up to 1,000 frames (10s @ 100 Hz / 50s @ 20 Hz) with `NSLock` synchronization and `isFinite` duration guards.
  - Implemented `SubcarrierFilter` computing vectorized amplitude $|H_k|$ and phase $\angle H_k$, HT20 64-subcarrier masking (56 active carriers, 8 null guards/DC excluded), and 3-point median/Hampel outlier rejection.
  - Implemented `AutoCalibrator` accumulating $N=200$ empty-room frames to establish per-subcarrier mean $\mu_k$, sample standard deviation $\sigma_k$, and noise floor $\text{NF}_k$.
  - Implemented `PresenceDetector` tri-state machine (`.empty`, `.occupiedStatic`, `.motionActive`) with rolling-window normalized variance metric and static centroid attenuation baseline shift metric.
  - Implemented `BreathingDetector` with 4-pole cascaded Butterworth IIR bandpass filter ($0.15\text{ Hz}$ to $0.50\text{ Hz}$), dynamically adapting filter coefficients to 20 Hz and 100 Hz frame rates with asymptotic unit circle stability ($|z| < 1$), subcarrier variance selection, sub-sample zero-crossing estimation, and minimum spectral power gating precluding phantom detections on silence/dead sensors.
- **Verification & Sign-off**:
  - Independent Build & Test Validator (S3): 100% pass rate across all 35 tests in 3 test suites (`TransportTests`, `CommandDispatcherTests`, `DSPPipelineTests`), all 12 rows in `PHASE-2-review.md` verified `PASS`.
  - Independent Safety Auditor (S4): Certified `PASS` on concurrency & thread safety, sub-slice bounds safety, and DSP numerical stability.
  - DSP throughput benchmark: **1.29 ms / frame** (35% margin under the 2.0 ms 100 Hz threshold).
  - All 10 Golden Packet Test Vectors from `docs/WIRE_PROTOCOL.md` validated bit-for-bit.

---

## [1.0.0-p1] - 2026-11-20

### Completed: Phase 1 (ESP32-C6 Firmware Architecture)
- **TASK-01 (Wi-Fi STA, Dynamic Gateway, Ping Trigger & Dual Transport Transmit)**:
  - Implemented 802.11 Station mode with Wi-Fi power save disabled (`esp_wifi_set_ps(WIFI_PS_NONE)`).
  - Hooked `IP_EVENT_STA_GOT_IP` to extract `ip_info.gw` into atomic variable `active_gateway_ip`, supporting dynamic gateway tracking across AP reconnections and DHCP lease renewals (e.g. iPhone Hotspot).
  - Implemented manual target IP override via `SET_TARGET_IP`, with `0.0.0.0` clearing override and reverting to `ip_info.gw`.
  - Built active probe trigger engine pacing UDP ping probes from 20 Hz (default) up to 100 Hz (max performance) with < 500 µs jitter.
  - Implemented high-speed UART driver (921,600 baud, 8N1) with COBS byte stuffing framing bracketed by `0x00`.
  - Implemented non-blocking lwIP UDP socket transport on port 5005.
  - Delivered atomic transport hot-switcher (`TRANSPORT_USB`, `TRANSPORT_UDP`, `TRANSPORT_BOTH`).
- **TASK-02 (CSI Capture Engine, Command Parser, Telemetry & App Main)**:
  - Implemented CSI callback (`wifi_csi_rx_cb`) with zero heap allocation and zero UART/UDP blocking, pushing into static FreeRTOS ring queue with atomic dropped frame counter.
  - Built CSI transmitter task formatting 152-byte CSI frames ($N=64$ subcarriers) with hardware timestamp, sequence counter, RSSI, rate, and little-endian CRC-16/CCITT-FALSE.
  - Introduced canonical packed protocol header `wire_protocol.h` (`#pragma pack(push, 1)`) with compile-time `_Static_assert` validations for all packet layouts.
  - Built command parser for `SET_RATE` (0x01), `SET_TRANSPORT` (0x02), `SET_TARGET_IP` (0x03), `PING_STATUS` (0x04, enforcing `payload_len == 0`), and `REBOOT` (0x05, key `0xDEADBEEF`), returning `COMMAND_ACK` (0x04) frames.
  - Implemented periodic 1.0 Hz and on-demand 43-byte `NODE_STATUS` telemetry packet (0x03) tracking heap, uptime, RSSI, Hz, drops, transport mode, target IP, and target mode.
- **Verification & Sign-off**:
  - Independent Build & Protocol Validator (S3): 13/13 rows in `PHASE-1-review.md` certified `PASS`.
  - Independent Safety Auditor (S4): Certified `PASS` on struct packing, non-blocking execution, thread safety, and bounds checking.
  - Full clean compilation under ESP-IDF v5.2.8 for `esp32c6` (844.9 KB binary, 0 warnings, 0 errors).
  - All 10 Golden Test Vectors from `docs/WIRE_PROTOCOL.md` validated bit-for-bit.

---

## [1.0.0-plan] - 2026-11-19

### Initialized
- **Master Plan & Architecture**: Published complete 4-phase, 8-task engineering plan under `plans/csi-radar/v1/`.
- **Wire Protocol Alignment**: Synchronized all packet structures, field offsets, Little-Endian serialization, and CRC-16/CCITT-FALSE standards with [WIRE_PROTOCOL.md](../../../docs/WIRE_PROTOCOL.md).
- **Zero-Overlap Task Partitioning**: Defined strict, non-overlapping file boundaries across all 8 tasks across the 4 phases:
  - Phase 1: Firmware split between networking/transport drivers ([TASK-01](tasks/TASK-01.md)) and CSI core/commands/telemetry ([TASK-02](tasks/TASK-02.md)).
  - Phase 2: Host processing split between hardware transport/framing layer ([TASK-03](tasks/TASK-03.md)) and DSP pipeline/presence engine ([TASK-04](tasks/TASK-04.md)).
  - Phase 3: Presentation layer split between radar sweep/DSP visualization canvases ([TASK-05](tasks/TASK-05.md)) and dashboard controls/node telemetry cards ([TASK-06](tasks/TASK-06.md)).
  - Phase 4: Integration testing split between hardware loopback/mock simulator ([TASK-07](tasks/TASK-07.md)) and soak/chaos/saturation runner ([TASK-08](tasks/TASK-08.md)).
- **Review Matrices**: Established comprehensive verification matrices in [PHASE-1-review.md](reviews/PHASE-1-review.md), [PHASE-2-review.md](reviews/PHASE-2-review.md), [PHASE-3-review.md](reviews/PHASE-3-review.md), and [PHASE-4-review.md](reviews/PHASE-4-review.md), verifying 100% test coverage for:
  1. Auto Calibrate (empty-room baseline: mean/std amplitude + subcarrier noise floor)
  2. Detect: Motion (high variance), Occupancy (baseline shift), Micro-motion/Breathing (0.15–0.5 Hz band)
  3. Radar UI: Stylized proximity/activity radar sweep + live subcarrier amplitude & variance graphs
  4. Max Performance: Rate control (20 Hz normal to 100 Hz max performance)
  5. Node Status: RSSI, Hz, packet loss, transport, active gateway IP, uptime
  6. Dual USB/UDP: Hot-switchable transport (USB, UDP, BOTH)
  7. Dynamic gateway detection (ip_info.gw) and 0.0.0.0 auto-revert
