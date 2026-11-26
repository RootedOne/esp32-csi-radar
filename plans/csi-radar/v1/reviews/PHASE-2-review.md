# Phase 2 Verification & Feature Review: Swift Ingest & DSP Engine

This document specifies the verification criteria, automated test targets, and feature traceability matrix for **Phase 2: Swift Ingest & DSP Engine (Serial COBS & UDP Transport, Frame Parser, Auto-Calibration, Presence & Breathing Detection)**.

---

## 1. Feature Traceability & Coverage Matrix

All 7 core system features are tracked below, detailing Phase 2 direct verification rows and upstream/downstream cross-references:

| # | Requested System Feature | Associated Task(s) | Phase 2 Verification Row ID | Scope / Responsibility |
| :- | :--- | :--- | :--- | :--- |
| **1** | **Auto Calibrate** (empty-room baseline: mean/std amplitude + subcarrier noise floor) | [TASK-04](../tasks/TASK-04.md) | `V-P2-06`, `V-P2-07` | Core Phase 2: Accumulates $N=200$ frames; computes baseline amplitude mean ($\mu_k$), standard deviation ($\sigma_k$), and subcarrier noise floor ($\text{NF}_k$). |
| **2** | **Detect: Motion (high variance), Occupancy (baseline shift), Micro-motion/Breathing (0.15–0.5 Hz band)** | [TASK-04](../tasks/TASK-04.md) | `V-P2-08`, `V-P2-09`, `V-P2-10` | Core Phase 2: Moving variance detector, occupancy centroid shift tracker, and 0.15–0.50 Hz respiratory IIR bandpass filter. |
| **3** | **Radar UI: Stylized proximity/activity radar sweep + live subcarrier amplitude & variance graphs** | [TASK-05](../tasks/TASK-05.md) | Downstream Deliverable: `V-P2-06`, `V-P2-08` | Phase 2 DSP emits normalized spatial variances and amplitude buffers consumed by Phase 3 SwiftUI canvas views. |
| **4** | **Max Performance: Rate control (20 Hz normal to 100 Hz max performance)** | [TASK-03](../tasks/TASK-03.md), [TASK-04](../tasks/TASK-04.md) | `V-P2-04`, `V-P2-05`, `V-P2-11` | Core Phase 2: Sustained 100 Hz ingestion throughput without frame loss; command dispatcher `setRate(targetHz:)`. |
| **5** | **Node Status: RSSI, Hz, packet loss, transport, active gateway IP, uptime** | [TASK-03](../tasks/TASK-03.md) | `V-P2-03` | Core Phase 2: Wire protocol parser decodes 43-byte `NODE_STATUS` packets into native `NodeStatusTelemetry` model. |
| **6** | **Dual USB/UDP: Hot-switchable transport (USB, UDP, BOTH)** | [TASK-03](../tasks/TASK-03.md) | `V-P2-01`, `V-P2-02`, `V-P2-11` | Core Phase 2: High-speed COBS decoding for Serial, NWListener for UDP port 5005, and `TransportManager` controller. |
| **7** | **Dynamic gateway detection (ip_info.gw) and 0.0.0.0 auto-revert** | [TASK-03](../tasks/TASK-03.md) | `V-P2-11`, `V-P2-12` | Core Phase 2: `CommandDispatcher` formats `SET_TARGET_IP` commands (IPv4 and `0.0.0.0` revert); parses `target_mode`. |

---

## 2. Detailed Build & Test Verification Rows

| Row ID | Verification Item / Feature | Test Command / Automated Test Target | Expected Outcome & Criteria | Pass / Fail Status |
| :--- | :--- | :--- | :--- | :--- |
| **V-P2-01** | Streaming COBS Decoder | `swift test --filter TransportTests.testCOBSDecoding` | Recovers intact packets from fragmented byte streams; matches TV1 & TV2 golden vectors; discards malformed frames without crash. | `PASS` |
| **V-P2-02** | UDP Port 5005 Socket Ingestion | `swift test --filter TransportTests.testUDPDatagramIngest` | Binds NWListener on port 5005; unpacks raw binary datagrams directly without COBS; verifies CRC-16. | `PASS` |
| **V-P2-03** | Node Status Telemetry Model Binding | `swift test --filter TransportTests.testNodeStatusParsing` | Unpacks TV10 binary to `NodeStatusTelemetry`; verifies `heapFree=184320`, `uptimeMs=12345`, `wifiRssi=-55`, `activeGatewayIP="192.168.4.1"`. | `PASS` |
| **V-P2-04** | CRC-16/CCITT-FALSE Table Lookup | `swift test --filter TransportTests.testCRC16GoldenVectors` | Validates ASCII `"123456789"` -> `0x29B1`; validates all 10 Golden Packet Test Vectors in Section 7. | `PASS` |
| **V-P2-05** | Max Performance 100 Hz Ingestion Throughput | `swift test --filter TransportTests.test100HzIngestion` | Ingests 1,000 frames @ 100 Hz in < 10.0s; ring buffer drops = 0; CPU usage on Apple Silicon < 5%. | `PASS` |
| **V-P2-06** | Auto-Calibration Baseline Acquisition | `swift test --filter DSPPipelineTests.testAutoCalibration` | Accumulates 200 empty-room frames; calculates subcarrier mean $\mu_k$, std dev $\sigma_k$, and noise floor $\text{NF}_k$ within 0.1% accuracy. | `PASS` |
| **V-P2-07** | Subcarrier Null/Pilot Masking | `swift test --filter DSPPipelineTests.testSubcarrierMasking` | Eliminates guard carriers ($-32\dots-29, 29\dots31$) and DC carrier ($0$); retains and normalizes active data carriers. | `PASS` |
| **V-P2-08** | Motion Detection (High Variance Window) | `swift test --filter DSPPipelineTests.testMotionDetection` | Injects high-variance noise burst; triggers `PresenceState.motionActive` within 100 ms of stimulus; clears when motion ceases. | `PASS` |
| **V-P2-09** | Occupancy Detection (Centroid Shift) | `swift test --filter DSPPipelineTests.testOccupancyDetection` | Injects 20% static attenuation shift with low variance; transitions from `empty` to `occupiedStatic` within 2.0s. | `PASS` |
| **V-P2-10** | Breathing Detection (0.15–0.50 Hz Band) | `swift test --filter DSPPipelineTests.testBreathingDetection` | Injects 0.25 Hz sine wave (15.0 RPM); 2nd-order IIR bandpass isolates waveform; outputs $15.0 \pm 0.8\ \text{RPM}$ with $> 80\%$ confidence. | `PASS` |
| **V-P2-11** | Command Dispatcher Encoding & Hot-Switching | `swift test --filter TransportTests.testCommandDispatcherEncoding` | Encodes `setRate(50)` -> TV3 bytes; encodes `setTransport(.both)` -> TV4 bytes; encodes `rebootNode()` -> TV8 bytes (`0xDEADBEEF`). | `PASS` |
| **V-P2-12** | Dynamic Gateway Override & 0.0.0.0 Revert | `swift test --filter TransportTests.testTargetIPCommand` | Calling `setTargetIP("0.0.0.0")` formats TV6 bytes (`0x00000000`); receives ACK and resets mode to Auto. | `PASS` |

---

## 3. Phase 2 Exit Criteria
- [x] All 12 verification rows (`V-P2-01` through `V-P2-12`) evaluated and marked `PASS`.
- [x] Zero overlapping files between TASK-03 and TASK-04.
- [x] Unit test pass rate: 100% across `TransportTests`, `CommandDispatcherTests`, and `DSPPipelineTests` (35 / 35 tests passed).
- [x] Milestone M2 attained.

---

## 4. Independent Audit Sign-Off

### S3 Independent Build & Test Validation (Cycle 2)
- **Status**: **PASS (12/12 ROWS VERIFIED, 35/35 TESTS PASSED)**
- **Platform**: Apple Silicon (`arm64e-apple-macos14.0`), Swift Testing 2403, Swift PM 6.0.
- **Build Metrics**: Clean compilation of `CSIRadar` library target (0.26s).
- **Throughput Benchmark**: 1,000 frames processed in 1.2947s (**1.2947 ms / frame**, 35% margin under the 2.0 ms threshold).
- **Golden Vector Test Suite**: Validated CRC-16 `0x29B1` on `"123456789"` and all 10 Golden Packet Test Vectors from `docs/WIRE_PROTOCOL.md` Section 7.

### S4 Swift Concurrency & DSP Safety Audit (Cycle 2)
- **Status**: **PASS (ALL 3 DOMAINS CERTIFIED)**
- **Domain 1 (Concurrency & Thread Safety)**: `SerialTransport` uses `NSRecursiveLock` preventing re-entrant deadlocks on `close()`/`reset()`; all public getters (`isConnected`, `portPath`, `isListening`, `port`, `activeGatewayIP`) protected; `UDPTransport.send` continuation guarded with single-resume lock guard; `TransportManager.parsePacketSafely` serializes parsing across concurrent queues; zero `os_unfair_lock` hazards.
- **Domain 2 (Malformed Packet & COBS Slicing Safety)**: Reindexes all incoming buffers to contiguous zero-indexed `Data` preventing fatal traps on non-zero `startIndex` sub-slices; safe bounds checks on truncated frames and corrupted headers.
- **Domain 3 (DSP Numerical Stability)**: `CSIFrameBuffer.frames(lastSeconds:)` guards against `Double.infinity`, `Double.nan`, and negative values; `BreathingDetector` enforces minimum spectral power threshold (`guard maxPower > 1e-4`) precluding false 40 dB SNR / 100% confidence reporting on silence/dead sensors; IIR poles strictly inside unit circle ($|z| < 1$) at both 20 Hz and 100 Hz.

**Phase 2 Sign-Off**: **APPROVED & CERTIFIED FOR DOWNSTREAM INTEGRATION**
- **Date**: 2026-11-20
- **Lead Orchestrator**: Subagent Orchestrator Gatekeeper

