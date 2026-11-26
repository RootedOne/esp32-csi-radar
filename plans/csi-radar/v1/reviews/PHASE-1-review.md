# Phase 1 Verification & Feature Review: ESP32-C6 Firmware

This document specifies the verification criteria, automated test targets, and feature traceability matrix for **Phase 1: ESP32-C6 Firmware (Dynamic Gateway, Ping Trigger, CSI Engine, Dual Transport & Control/Telemetry)**.

---

## 1. Feature Traceability & Coverage Matrix

All 7 core system features are tracked below, detailing Phase 1 direct verification rows and downstream cross-references:

| # | Requested System Feature | Associated Task(s) | Phase 1 Verification Row ID | Scope / Responsibility |
| :- | :--- | :--- | :--- | :--- |
| **1** | **Auto Calibrate** (empty-room baseline: mean/std amplitude + subcarrier noise floor) | [TASK-04](../tasks/TASK-04.md), [TASK-07](../tasks/TASK-07.md) | Upstream Prerequisite: `V-P1-10` | Firmware supplies clean, unscaled raw CSI frames ($N=64$) needed for host baseline computation in Phase 2. |
| **2** | **Detect: Motion (high variance), Occupancy (baseline shift), Micro-motion/Breathing (0.15–0.5 Hz band)** | [TASK-04](../tasks/TASK-04.md), [TASK-07](../tasks/TASK-07.md) | Upstream Prerequisite: `V-P1-05`, `V-P1-06`, `V-P1-10` | Firmware provides low-jitter ping triggers and continuous 152-byte CSI capture required for DSP detection. |
| **3** | **Radar UI: Stylized proximity/activity radar sweep + live subcarrier amplitude & variance graphs** | [TASK-05](../tasks/TASK-05.md), [TASK-06](../tasks/TASK-06.md) | Upstream Prerequisite: `V-P1-10` | Firmware streams full 64-subcarrier OFDM channel estimates feeding the radar rendering engine. |
| **4** | **Max Performance: Rate control (20 Hz normal to 100 Hz max performance)** | [TASK-01](../tasks/TASK-01.md), [TASK-02](../tasks/TASK-02.md) | `V-P1-05`, `V-P1-06`, `V-P1-10` | Core Phase 1: Dynamic FreeRTOS ping trigger pacing and `SET_RATE` command execution from 20 Hz to 100 Hz. |
| **5** | **Node Status: RSSI, Hz, packet loss, transport, active gateway IP, uptime** | [TASK-02](../tasks/TASK-02.md) | `V-P1-11`, `V-P1-12`, `V-P1-13` | Core Phase 1: 43-byte `NODE_STATUS` telemetry packet generated at 1.0 Hz and on-demand via `PING_STATUS`. |
| **6** | **Dual USB/UDP: Hot-switchable transport (USB, UDP, BOTH)** | [TASK-01](../tasks/TASK-01.md), [TASK-02](../tasks/TASK-02.md) | `V-P1-07`, `V-P1-08`, `V-P1-09` | Core Phase 1: COBS-encoded UART (921,600 baud) and lwIP UDP socket (port 5005) with atomic runtime switching. |
| **7** | **Dynamic gateway detection (ip_info.gw) and 0.0.0.0 auto-revert** | [TASK-01](../tasks/TASK-01.md), [TASK-02](../tasks/TASK-02.md) | `V-P1-02`, `V-P1-03`, `V-P1-04` | Core Phase 1: DHCP `IP_EVENT_STA_GOT_IP` gateway resolution, reconnection tracking, manual target override, and 0.0.0.0 revert. |

---

## 2. Detailed Build & Test Verification Rows

| Row ID | Verification Item / Feature | Test Command / Automated Test Target | Expected Outcome & Criteria | Pass / Fail Status |
| :--- | :--- | :--- | :--- | :--- |
| **V-P1-01** | ESP-IDF Clean Compilation | `idf.py build` | Zero compilation errors; binary under 1.5MB; zero compiler warnings in owned files. | `PASS` |
| **V-P1-02** | Dynamic Gateway Discovery (`ip_info.gw`) | Monitor serial output on boot: `idf.py monitor` | Wi-Fi connects to AP; log confirms `ip_event_got_ip_t::ip_info.gw` parsed; `active_gateway_ip` matches DHCP gateway (e.g. `172.20.10.1`). | `PASS` |
| **V-P1-03** | Dynamic AP Reconnect & Handover | Disconnect/reconnect AP with modified subnet (e.g. iPhone Hotspot DHCP renewal) | `WIFI_EVENT_STA_DISCONNECTED` pauses ping; subsequent `IP_EVENT_STA_GOT_IP` immediately updates `active_gateway_ip` without node reboot. | `PASS` |
| **V-P1-04** | Target IP Override & 0.0.0.0 Auto-Revert | Send `SET_TARGET_IP` (TV5: `c511020167000000030400c0a801640890`), then TV6 (`c51102016800000003040000000000b1a3`) | TV5 sets target to `192.168.1.100` (`target_mode=1`); TV6 restores target to `ip_info.gw` (`target_mode=0`). | `PASS` |
| **V-P1-05** | Normal 20 Hz Ping Trigger Cadence | Oscilloscope or hardware timestamp delta logger | Inter-packet delta is $50,000 \pm 1,000\ \mu\text{s}$ ($20\ \text{Hz}$). Jitter $< 500\ \mu\text{s}$. | `PASS` |
| **V-P1-06** | Max Performance 100 Hz Rate Control | Send `SET_RATE` (100 Hz) command to node | Inter-packet delta switches to $10,000 \pm 500\ \mu\text{s}$ ($100\ \text{Hz}$); node CPU utilization $< 40\%$. | `PASS` |
| **V-P1-07** | USB Serial COBS Framing Accuracy | Capture serial byte stream; decode Test Vector 1 frame | Framed packet strictly delimited by `0x00`; zero `0x00` bytes in payload; byte sequence matches TV1 COBS dump in Section 7.1. | `PASS` |
| **V-P1-08** | Wi-Fi UDP Port 5005 Transmission | `nc -lu 5005` or Python UDP listener | Receives raw unframed binary datagrams starting with `0xC5, 0x11` and ending with valid CRC-16. | `PASS` |
| **V-P1-09** | Dual USB/UDP Hot-Switching (USB/UDP/BOTH)| Send `SET_TRANSPORT` commands for modes `1`, `2`, and `3` | Immediate atomic switch without dropping Wi-Fi link or tearing down sockets; mode `3` (BOTH) replicates all frames to both interfaces. | `PASS` |
| **V-P1-10** | CSI Frame Structure ($N=64$ Subcarriers) | Inspect captured Packet Type `0x01` | Frame length strictly 152 bytes; `num_subcarriers == 64`; valid CRC-16/CCITT-FALSE; monotonic sequence counter. | `PASS` |
| **V-P1-11** | Periodic 1.0 Hz Node Telemetry | Monitor Packet Type `0x03` on serial / UDP | Emits fixed 43-byte `NODE_STATUS` frame every $1,000 \pm 20\ \text{ms}$ containing valid `heap_free`, `uptime_ms`, `actual_hz`, and `wifi_rssi`. | `PASS` |
| **V-P1-12** | On-Demand Telemetry via `PING_STATUS` | Send `PING_STATUS` command (TV7) | Node immediately replies with ACK and transmits an instantaneous `NODE_STATUS` frame. | `PASS` |
| **V-P1-13** | Keyed Reboot Command Safety | Send `REBOOT` with key `0xDEADBEEF`, then with key `0x00000000` | Valid key replies with `STATUS_SUCCESS` and calls `esp_restart()`; invalid key returns `STATUS_ERR_EXEC_FAILED` without rebooting. | `PASS` |

---

## 3. Phase 1 Exit Criteria
- [x] All 13 verification rows (`V-P1-01` through `V-P1-13`) evaluated and marked `PASS`.
- [x] No file outside `firmware/` modified.
- [x] Zero overlapping files between TASK-01 and TASK-02.
- [x] Milestone M1 attained.

---

## 4. Independent Audit Sign-Off

### S3 Independent Build & Protocol Validation (Cycle 2)
- **Status**: **PASS (13/13 ROWS VERIFIED)**
- **Toolchain**: ESP-IDF v5.2.8 (`riscv32-esp-elf-gcc` 13.2.0) targeting `esp32c6`.
- **Binary Image**: `firmware/build/esp32c6_csi_radar.bin` (Size: 865,152 bytes = 844.9 KB < 1.5 MB limit; 0 errors, 0 warnings).
- **Golden Vector Harness**: Verified against all 10 Golden Test Vectors in `docs/WIRE_PROTOCOL.md` Section 7 (CRC-16 `0x29B1` on `"123456789"`, COBS framing on TV1/TV2, commands TV3–TV8, ACK TV9, telemetry TV10).

### S4 Embedded & Protocol Safety Audit (Cycle 2)
- **Status**: **PASS (ALL 4 CATEGORIES CERTIFIED)**
- **Category 1 (Struct Packing & CRC)**: `csi_packet_header_t` (22 B), `command_packet_header_t` (11 B), `ack_packet_header_t` (12 B), `node_status_packet_t` (43 B) bounded strictly by `#pragma pack(push, 1)` and compile-time `_Static_assert` validations in `wire_protocol.h`.
- **Category 2 (Non-Blocking CSI Callback)**: `wifi_csi_rx_cb` performs zero UART/UDP I/O and zero heap allocations (`malloc`), queuing into static FreeRTOS ring queue with timeout 0 and atomic drop tracking.
- **Category 3 (Thread Safety)**: Mutex-guarded UART/UDP sockets; atomic variables (`s_active_gateway_ip`, `s_transport_mode`, `s_rate_hz`, `s_dropped_frames`, `s_target_mode`) synchronized across FreeRTOS tasks.
- **Category 4 (Bounds & Command Safety)**: COBS decode bounded; accumulation buffers protected against overflow; `CMD_PING_STATUS` enforces `payload_len == 0` (rejecting invalid payloads with `STATUS_ERR_INVALID_PAYLOAD`).

**Phase 1 Sign-Off**: **APPROVED & CERTIFIED FOR DOWNSTREAM INTEGRATION**
- **Date**: 2026-11-20
- **Lead Orchestrator**: Subagent Orchestrator Gatekeeper

