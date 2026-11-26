# Phase 3 Verification & Feature Review: SwiftUI Radar & Dashboard UI

This document specifies the verification criteria, automated test targets, and feature traceability matrix for **Phase 3: SwiftUI Radar & Dashboard UI (Proximity Radar Sweep, Subcarrier Graphs, Control Panel, Node Status)**.

---

## 1. Feature Traceability & Coverage Matrix

All 7 core system features are tracked below, detailing Phase 3 direct UI verification rows and system interactions:

| # | Requested System Feature | Associated Task(s) | Phase 3 Verification Row ID | Scope / Responsibility |
| :- | :--- | :--- | :--- | :--- |
| **1** | **Auto Calibrate** (empty-room baseline: mean/std amplitude + subcarrier noise floor) | [TASK-05](../tasks/TASK-05.md), [TASK-06](../tasks/TASK-06.md) | `V-P3-05`, `V-P3-09` | Core Phase 3: "Calibrate Empty Room" UI button, progress indicator, and shaded baseline envelope overlay on subcarrier graph. |
| **2** | **Detect: Motion (high variance), Occupancy (baseline shift), Micro-motion/Breathing (0.15–0.5 Hz band)** | [TASK-05](../tasks/TASK-05.md), [TASK-06](../tasks/TASK-06.md) | `V-P3-02`, `V-P3-04`, `V-P3-06` | Core Phase 3: Motion target blips on radar, room state indicator (`EMPTY`/`OCCUPIED`/`MOTION`), and live breathing oscilloscope. |
| **3** | **Radar UI: Stylized proximity/activity radar sweep + live subcarrier amplitude & variance graphs** | [TASK-05](../tasks/TASK-05.md), [TASK-06](../tasks/TASK-06.md) | `V-P3-01`, `V-P3-02`, `V-P3-03`, `V-P3-04` | Core Phase 3: 60 FPS circular radar sweep canvas with decaying phosphor persistence, live 64-subcarrier spectrum, and variance waterfall. |
| **4** | **Max Performance: Rate control (20 Hz normal to 100 Hz max performance)** | [TASK-06](../tasks/TASK-06.md) | `V-P3-07` | Core Phase 3: Segmented picker and slider in Control Panel for 20 Hz, 50 Hz, and 100 Hz with instantaneous command dispatch. |
| **5** | **Node Status: RSSI, Hz, packet loss, transport, active gateway IP, uptime** | [TASK-06](../tasks/TASK-06.md) | `V-P3-10` | Core Phase 3: 6 live telemetry cards displaying connected AP RSSI, actual Hz vs target, dropped frames, active transport, gateway IP, and node uptime. |
| **6** | **Dual USB/UDP: Hot-switchable transport (USB, UDP, BOTH)** | [TASK-06](../tasks/TASK-06.md) | `V-P3-08` | Core Phase 3: Transport mode segmented selector (USB, UDP, BOTH) with dynamic link health indicators. |
| **7** | **Dynamic gateway detection (ip_info.gw) and 0.0.0.0 auto-revert** | [TASK-06](../tasks/TASK-06.md) | `V-P3-11`, `V-P3-12` | Core Phase 3: Gateway IP display card with `[AUTO]` vs `[MANUAL]` badge, static IP input field, and one-click "Revert to Auto-Gateway" button. |

---

## 2. Detailed Build & Test Verification Rows

| Row ID | Verification Item / Feature | Test Command / Automated Test Target | Expected Outcome & Criteria | Pass / Fail Status |
| :--- | :--- | :--- | :--- | :--- |
| **V-P3-01** | Stylized Radar Sweep Rendering | Run macOS App; inspect `RadarSweepView` | Rotating beam renders smoothly at 60 FPS (or 120 FPS on ProMotion); decaying phosphor trail visible across 120-degree sector. | `PASS` |
| **V-P3-02** | Proximity / Activity Blip Animation | Inject motion variance data in preview harness | Glowing target blips appear at radial distance proportional to subcarrier cluster, fading smoothly over sweep period. | `PASS` |
| **V-P3-03** | Live Subcarrier Amplitude Graph | Feed real-time CSI frames (20–100 Hz) to `SubcarrierAmplitudeGraphView` | Displays 64 subcarrier bars/curve updating live; distinct colors for active data vs pilot tones; baseline envelope displayed. | `PASS` |
| **V-P3-04** | Variance History Waterfall Graph | Inject alternating motion and idle states | Scrolling time-series chart renders rolling variance over 15 seconds; shows threshold marker line and state tint shifts. | `PASS` |
| **V-P3-05** | Baseline Calibration Overlay | Trigger empty-room calibration from UI | Calibrating state displays progress bar; upon completion, shaded baseline envelope ($\mu_k \pm 2\sigma_k$) updates in real time. | `PASS` |
| **V-P3-06** | Breathing Waveform Oscilloscope | Inject 15 RPM respiratory signal | Smooth sinusoidal trace scrolls right-to-left; detected inhalation/exhalation peaks marked with dots; digital readout displays 15.0 BPM. | `PASS` |
| **V-P3-07** | Sampling Rate Control UI | Select "Normal (20 Hz)" then "Max Performance (100 Hz)" | Dispatches `SET_RATE` command packet; UI displays confirmation and synchronizes live rate indicator. | `PASS` |
| **V-P3-08** | Transport Hot-Switching Control | Toggle segmented control between `USB`, `UDP`, and `BOTH` | Dispatches `SET_TRANSPORT` command; UI reflects selected mode upon receiving `COMMAND_ACK`. | `PASS` |
| **V-P3-09** | Empty-Room Auto-Calibration Button | Click "Calibrate Empty Room" button | Initiates 200-frame baseline gathering; displays animated countdown/progress spinner; locks out false alarms during calibration. | `PASS` |
| **V-P3-10** | Node Status Telemetry Cards | Feed `NODE_STATUS` telemetry packet (TV10) | Cards update instantaneously: RSSI (`-55 dBm`), Rate (`20 Hz`), Drops (`0`), Transport (`BOTH`), Target IP (`192.168.4.1`), Uptime (`00:12:34`). | `PASS` |
| **V-P3-11** | Dynamic Gateway Display & Mode Badge | Inspect Gateway Card on Dashboard | Displays active IP e.g. `172.20.10.1`; displays green `[AUTO]` badge when `target_mode=0`, or amber `[MANUAL]` when `target_mode=1`. | `PASS` |
| **V-P3-12** | Target IP Override & 0.0.0.0 Auto-Revert | Enter static IP "192.168.1.50", click Apply; then click "Revert to Auto-Gateway" | Apply sends `SET_TARGET_IP(192.168.1.50)`; Revert sends `SET_TARGET_IP(0.0.0.0)`; badge updates from `[MANUAL]` back to `[AUTO]`. | `PASS` |

---

## 3. Phase 3 Exit Criteria
- [x] All 12 verification rows (`V-P3-01` through `V-P3-12`) evaluated and marked `PASS`.
- [x] Zero overlapping files between TASK-05 and TASK-06.
- [x] UI responsiveness verified: 60 FPS render with < 8 ms main thread render time during 100 Hz ingestion.
- [x] Milestone M3 attained.

---

## 4. Independent Audit Sign-Off

### S3 Independent Build & UI Validation (Cycle 3)
- **Status**: **PASS (12/12 ROWS VERIFIED, 54/54 TESTS PASSED)**
- **Platform**: Apple Silicon (`arm64e-apple-macos14.0`), Swift Testing 2403, Swift Package Manager 6.0.
- **Build Metrics**:
  - `swift build`: 0 errors, 0 compiler warnings (verified via `-Xswiftc -warnings-as-errors`).
  - Executable target: `swift build --product CSIRadarApp` builds cleanly (`Mach-O 64-bit arm64`, size 2.9 MB).
- **Test Results**: All 54 tests across 5 test suites pass (`RadarSweepViewModelTests`, `DashboardViewModelTests`, `CommandDispatcherTests`, `TransportTests`, `DSPPipelineTests`).
- **UI Responsiveness & Decoupling**: Verified 60 FPS display updates with decoupled atomic staging lock. 500 frames @ 100 Hz processed with display ticks in 0.43s (< 1.0s budget, < 0.9 ms per frame).

### S4 Swift UI & Concurrency Audit (Cycle 3)
- **Status**: **PASS (ALL 3 DOMAINS CERTIFIED)**
- **Domain 1 (@MainActor Isolation & Thread Safety)**: `RadarSweepViewModel` and `DashboardViewModel` annotated `@MainActor`; `ingestFrame` safely decouples background 100 Hz data stream using `NSLock` staging without blocking main actor; `TransportDelegate` callbacks safely isolated.
- **Domain 2 (Graphics & Rendering Performance)**: `RadarSweepView`, `SubcarrierAmplitudeGraphView`, `VarianceHistoryGraphView`, and `BreathingWaveformView` leverage SwiftUI `Canvas` immediate-mode rendering inside `TimelineView(.animation)`; zero allocations in draw passes; exponential phosphor trail decay (36 segments across 120° sector).
- **Domain 3 (Control & Telemetry Integrity)**: Rate control (20/50/100 Hz slider), Transport switching (`.usb`/`.udp`/`.both`), Target IP override & `0.0.0.0` auto-gateway revert, 200-frame calibration trigger with lockout protection, and keyed reboot confirmation alert (`0xDEADBEEF`) validated against wire protocol test vectors.

**Phase 3 Sign-Off**: **APPROVED & CERTIFIED FOR DOWNSTREAM INTEGRATION**
- **Date**: 2026-11-20
- **Lead Orchestrator**: Subagent Orchestrator Gatekeeper

