# ESP32-C6 CSI Room Presence & Radar System: Architecture & Master Plan (v1)

## 1. System Overview

The **ESP32-C6 CSI Room Presence & Radar System** is an end-to-end edge-sensing and host-processing system designed for contact-free human room presence detection, motion classification, and micro-motion/breathing monitoring using 802.11ax/Wi-Fi 6 Channel State Information (CSI). 

By leveraging the multi-path channel frequency response (CFR) of Wi-Fi OFDM subcarriers perturbed by physical movement in the indoor RF environment, the system operates as a software-defined bistatic RF radar.

```mermaid
flowchart LR
    subgraph Edge ["ESP32-C6 Edge Node (ESP-IDF v5.x)"]
        direction TB
        PHY["Wi-Fi 6 PHY (802.11ax/b/g/n)"]
        CSI["CSI Extraction Hook (esp_wifi_set_csi_rx_cb)"]
        PING["Active Ping Engine (20 - 100 Hz)"]
        DHCP["DHCP IP_EVENT_STA_GOT_IP Tracker"]
        TX["Dual Transport Router (COBS / UDP)"]
        CMD["Command Parser (SET_RATE, SET_TRANSPORT, etc.)"]
        TEL["1 Hz Node Telemetry Emitter"]
    end

    subgraph AP ["RF Responder / Access Point"]
        GATEWAY["iPhone Personal Hotspot / Wi-Fi AP (ip_info.gw)"]
    end

    subgraph Host ["macOS 14+ SwiftUI Radar Host"]
        direction TB
        INGEST["Transport Manager (Serial CDC-ACM / UDP 5005)"]
        DSP["DSP Pipeline: Auto-Calibration, MTI, FFT, Breathing IIR"]
        RADAR_UI["Stylized Radar Sweep & Subcarrier / Variance Canvas"]
        CTRL["Host Control Panel & Live Node Telemetry"]
    end

    PING -->|"ICMP Echo / UDP Probes (20-100 Hz)"| GATEWAY
    GATEWAY -->|"802.11 ACKs / Multipath Waveforms"| PHY
    PHY --> CSI
    DHCP -.->|"Dynamic Gateway IPv4"| PING
    CSI --> TX
    TEL --> TX

    TX -->|"USB Serial: COBS-Framed @ 921,600 Baud"| INGEST
    TX -->|"Wi-Fi UDP: Raw Datagrams (Port 5005)"| INGEST

    CTRL -->|"Commands (SET_RATE, SET_TRANSPORT, etc.)"| CMD
    CMD -.->|"Atomic Reconfigure"| PING
    CMD -.->|"Hot-Switch Mode"| TX

    INGEST --> DSP
    DSP --> RADAR_UI
    INGEST --> CTRL
```

---

## 2. Hardware & Software Topology

### 2.1 Edge Node Hardware
- **SoC**: 1x ESP32-C6 RISC-V 32-bit Single-Core Microcontroller @ 160 MHz.
- **Wireless Subsystem**: 2.4 GHz Wi-Fi 6 (802.11ax/b/g/n), 20 MHz / 40 MHz channel bandwidth ($N=64$ or $N=128$ subcarriers).
- **Physical Connectors**: Native USB-C (USB-Serial-JTAG CDC-ACM or CP2102/CH340 UART bridge @ 921,600 baud, 8N1).
- **Firmware Framework**: ESP-IDF v5.1+ / v5.2+, FreeRTOS preemptive multitasking, lwIP IPv4 stack.

### 2.2 RF Responder & Access Point (Dynamic Gateway)
- **Primary Configuration**: 1x iPhone Personal Hotspot (typically `172.20.10.1`, subnet `172.20.10.0/28`).
- **Alternative Configuration**: Standard 2.4 GHz 802.11b/g/n/ax Home or Office Wi-Fi Access Point (e.g., `192.168.1.1` or `192.168.4.1`).
- **Role**: Serves as the default 802.11 network infrastructure, hands out DHCP leases, and acts as the RF reflector replying to unicast probing frames with physical 802.11 ACK / reply frames.

### 2.3 Host Environment
- **Platform**: macOS 14.0+ (Sonoma / Sequoia) running on Apple Silicon (M1/M2/M3/M4) or Intel.
- **Application Architecture**: Native Swift 5.9+ application utilizing SwiftUI, Metal / Accelerate framework for vectorized DSP calculations, and Apple's `Network.framework` for zero-overhead UDP socket ingestion.

---

## 3. Dual-Mode Transport & Rate Control

The system implements a unified wire protocol (specified in [WIRE_PROTOCOL.md](../../../docs/WIRE_PROTOCOL.md)) featuring hot-switchable dual-mode transport:

| Metric | USB Serial Transport | Wi-Fi UDP Transport |
| :--- | :--- | :--- |
| **Physical Layer** | USB CDC-ACM / UART @ 921,600 Baud | Wi-Fi 802.11 Data Frames (IPv4 UDP Port 5005) |
| **Framing** | COBS (Consistent Overhead Byte Stuffing), `0x00` Delimited | Atomic Datagram Boundaries (Zero Framing Overhead) |
| **Integrity** | CRC-16/CCITT-FALSE (`0x1021`, Init `0xFFFF`) | CRC-16/CCITT-FALSE (`0x1021`, Init `0xFFFF`) |
| **Throughput Capacity** | ~92.1 KB/s physical bandwidth (~605 pkts/s of 152B) | >10 MB/s available Wi-Fi link bandwidth |
| **Use Case** | Bench testing, tethered zero-loss capture, initial dev | Untethered in-room deployment, wall mounting |

### 3.1 Hot-Switching Operational Modes (`SET_TRANSPORT`)
The host can hot-switch the active transport in real time via command packet (`0x02`):
- `0x01` (`TRANSPORT_USB`): Solely serial output. UDP socket remains dormant.
- `0x02` (`TRANSPORT_UDP`): Solely UDP output to host IP on port 5005. Serial output is quieted.
- `0x03` (`TRANSPORT_BOTH`): Simultaneous dual-streaming over USB and UDP. Enables comparative packet loss analysis, loopback regression testing, and network jitter profiling.

### 3.2 Dynamic Rate Control (`SET_RATE`)
- **Normal Rate (20 Hz)**: 50 ms trigger interval. Ideal for general occupancy, intrusion alert, and coarse body motion tracking. Conserves RF airtime and edge CPU cycles.
- **Max Performance Rate (100 Hz)**: 10 ms trigger interval. Generates ultra-high temporal resolution CSI streams required for chest micro-displacement tracking (breathing/vital signs) and high-speed Doppler spectrogram estimation.
- **Configurable Range**: Arbitrary integers between 1 Hz and 100 Hz accepted dynamically.

---

## 4. iPhone Hotspot & Dynamic Gateway Architecture

One of the key engineering challenges with mobile hotspots (such as iOS Personal Hotspot) is that the gateway IP and assigned station IP are non-static and change dynamically across leases, connections, and carrier profiles.

```mermaid
sequenceDiagram
    autonumber
    participant ESP as ESP32-C6 Node
    participant AP as iPhone Hotspot (AP Gateway)
    participant HOST as macOS SwiftUI Radar App

    Note over ESP: Wi-Fi STA Associating...
    ESP->>AP: 802.11 Association Request & 4-Way Handshake
    AP-->>ESP: Association Complete
    ESP->>AP: DHCP Discover / Request
    AP-->>ESP: DHCP ACK (Assigned IP + ip_info.gw e.g. 172.20.10.1)
    
    Note over ESP: IP_EVENT_STA_GOT_IP triggered!<br/>Extracts ip_event_got_ip_t::ip_info.gw<br/>target_ip = ip_info.gw (target_mode = 0)

    ESP->>HOST: NODE_STATUS (Seq=1, Gateway=172.20.10.1, Mode=0 AUTO)
    
    loop 20 Hz / 100 Hz Active Probing Loop
        ESP->>AP: ICMP Echo / UDP Probe to 172.20.10.1
        AP-->>ESP: 802.11 Physical ACK / Response
        Note over ESP: CSI Extracted via Hardware Baseband Hook
        ESP->>HOST: CSI_DATA (Type=0x01, N=64, Subcarriers I/Q)
    end

    Note over HOST: Host Operator sends manual override
    HOST->>ESP: COMMAND SET_TARGET_IP (target_ip=192.168.1.50)
    ESP-->>HOST: COMMAND_ACK (Status=SUCCESS)
    Note over ESP: target_ip = 192.168.1.50 (target_mode = 1 MANUAL)

    Note over HOST: Host Operator reverts override
    HOST->>ESP: COMMAND SET_TARGET_IP (target_ip=0.0.0.0)
    ESP-->>HOST: COMMAND_ACK (Status=SUCCESS)
    Note over ESP: target_ip = ip_info.gw (172.20.10.1, target_mode = 0 AUTO)
```

### 4.1 Key Autonomous Behaviors
1. **Zero-Configuration Onboarding**: The ESP32-C6 monitors `IP_EVENT_STA_GOT_IP` via ESP-IDF default event loop. It parses `event->ip_info.gw` and binds the active ping target to this gateway without requiring host intervention.
2. **Dynamic Reconnect Resilience**: When Wi-Fi roams or reconnects (e.g., iPhone Hotspot powers down, screen locks, or DHCP renews), the ping trigger task pauses on `WIFI_EVENT_STA_DISCONNECTED` and immediately updates its target address upon the subsequent `IP_EVENT_STA_GOT_IP`.
3. **Manual Override Support (`SET_TARGET_IP`)**:
   - Sending `SET_TARGET_IP` with a valid non-zero IPv4 address (e.g. `192.168.1.50`) sets `target_mode = 1` and redirects ping probes to that IP.
   - Sending `SET_TARGET_IP` with `0.0.0.0` immediately clears manual override and restores dynamic gateway tracking (`target_mode = 0`).

---

## 5. Detection Suite & Signal Processing

The macOS Host DSP engine implements a four-stage signal processing pipeline:

```mermaid
flowchart TD
    RAW["Raw CSI Packets (I/Q Interleaved, 64 Subcarriers)"]
    AMP_PHS["Amplitude (|H_k|) & Phase (atan2) Extraction"]
    CALIB{"Calibration State?"}
    
    subgraph Calibration ["Auto-Calibration (Empty-Room Baseline)"]
        ACCUM["Accumulate N=200 Frames (~10s @ 20Hz)"]
        STATS["Compute Subcarrier Baseline Mean (μ_k) & Std Dev (σ_k)"]
        NOISE["Estimate Dynamic Noise Floor (NF_k)"]
    end

    subgraph Detectors ["Real-Time Detection Engine"]
        VAR_ENG["Short-Term Subcarrier Variance Window (Var_k)"]
        SHIFT_ENG["Occupancy Baseline Shift (|μ_live - μ_baseline|)"]
        BREATH_FILTER["0.15 - 0.50 Hz Bandpass Filter (Chebyshev II / IIR)"]
    end

    subgraph States ["Detection Outputs"]
        S_EMPTY["Room Empty / Idle"]
        S_OCCUPIED["Room Occupied (Static Target)"]
        S_MOTION["Active Motion Detected"]
        S_BREATH["Breathing / Micro-motion (BPM Computed)"]
    end

    RAW --> AMP_PHS
    AMP_PHS --> CALIB
    CALIB -->|"Calibrating"| ACCUM --> STATS --> NOISE
    CALIB -->|"Calibrated"| VAR_ENG
    CALIB -->|"Calibrated"| SHIFT_ENG
    CALIB -->|"Calibrated"| BREATH_FILTER

    VAR_ENG -->|"Var > Threshold_Motion"| S_MOTION
    SHIFT_ENG -->|"Shift > Threshold_Occupancy & Var Low"| S_OCCUPIED
    BREATH_FILTER -->|"Peak in 9-30 BPM Range"| S_BREATH
    SHIFT_ENG -.->|"Shift < Threshold & Var < Noise"| S_EMPTY
```

### 5.1 Auto-Calibration (Empty-Room Baseline)
- Automatically captures an empty-room baseline across 200–500 CSI frames (configurable 5–15 seconds).
- Establishes subcarrier-specific mean amplitudes $\mu_k = \frac{1}{M}\sum |H_k(t)|$, standard deviations $\sigma_k$, and high-frequency noise floor thresholds $\text{NF}_k$.
- Enables adaptive normalization against multi-path static background reflections.

### 5.2 Motion Detection
- Tracks rapid channel variations using short-term sliding window variance:
  $$\text{Var}_k = \frac{1}{W} \sum_{t=0}^{W-1} (|H_k(t)| - \bar{H}_k)^2$$
- Triggers `MOTION_DETECTED` state when composite variance across high-sensitivity subcarriers exceeds adaptive threshold $\lambda_{\text{motion}} \cdot \bar{\sigma}$.

### 5.3 Occupancy Detection
- Detects the presence of stationary humans who attenuate and scatter Wi-Fi multipath signals.
- Computes long-term amplitude centroid shift $|\bar{H}_k - \mu_k|$; an occupancy condition is flagged when stationary variance remains low but channel attenuation deviates significantly from the empty-room baseline.

### 5.4 Breathing & Micro-Motion Detection
- Isolate human chest excursions (~0.5–1.5 cm displacement causing subcarrier phase shifts).
- Employs a 2nd-order IIR Butterworth/Chebyshev bandpass filter targeted to the human respiratory band: **0.15 Hz to 0.50 Hz** (9 to 30 breaths per minute).
- Performs peak detection and spectral FFT estimation on filtered subcarrier projections to output real-time Respiration Rate (RPM).

---

## 6. SwiftUI Radar & Control Dashboard

The macOS 14+ host interface provides a high-refresh, hardware-accelerated user experience:
1. **Stylized Proximity / Activity Radar Sweep**:
   - Polar / Sector radar canvas featuring an animated phosphor beam sweep with decaying persistence.
   - Dynamic activity blips representing detected motion intensity and distance/subcarrier spatial distribution.
2. **Live Subcarrier Amplitude & Variance Graphs**:
   - Real-time heatmaps and line plots rendering 64 OFDM subcarrier frequency responses.
   - Overlaid baseline envelopes and live variance fluctuations.
3. **Respiration & Micro-Motion Waveform**:
   - Scrolling oscilloscope-style waveform displaying the filtered 0.15–0.50 Hz breathing curve with live BPM counter.
4. **Control & Node Status Telemetry Panel**:
   - Primary metric cards: Connected AP RSSI, Live Sampling Rate (Hz), Packet Loss (dropped frames & sequence gaps), Active Transport (`USB`, `UDP`, or `BOTH`), Active Gateway IP (`ip_info.gw` vs Manual), and Node Uptime.
   - Interactive Control widgets: Trigger Rate Slider (1–100 Hz), Transport hot-switch toggle, Calibration trigger button, Manual Gateway IP entry with 0.0.0.0 auto-revert, and Node Reboot button.

---

## 7. Master Plan Directory Structure

The complete version 1 master plan is organized under `plans/csi-radar/v1/`:

```
plans/csi-radar/v1/
├── README.md               # Master System Overview & Architectural Blueprint (This Document)
├── ROADMAP.md              # 4-Phase Engineering Roadmap, Milestones & Exit Criteria
├── CHANGELOG.md            # Plan Versioning & Architectural Change Log
├── tasks/                  # Disjoint, Verifiable Implementation Task Specifications
│   ├── TASK-01.md          # ESP32 Wi-Fi Station, Dynamic Gateway, Ping Trigger & Dual Transmit
│   ├── TASK-02.md          # ESP32 CSI Capture Engine, Command Parser & Node Telemetry
│   ├── TASK-03.md          # Swift Ingest: Serial COBS, UDP Listener, Hot-Switch & Commands
│   ├── TASK-04.md          # Swift DSP: Auto-Calibration, Motion, Occupancy & Breathing IIR
│   ├── TASK-05.md          # SwiftUI: Radar Sweep Canvas, Subcarrier Graphs & Waveforms
│   ├── TASK-06.md          # SwiftUI: System Dashboard, Control Panel & Node Telemetry Panel
│   ├── TASK-07.md          # Integration: Loopback Test Harness & Mock ESP32 Simulator
│   └── TASK-08.md          # Integration: Soak Runner, Hot-Switch Chaos & Saturation Benchmarks
└── reviews/                # Phase Verification & Feature Mapping Review Matrices
    ├── PHASE-1-review.md   # Firmware Verification Checklist & Feature Traceability
    ├── PHASE-2-review.md   # Swift Ingest & DSP Verification Checklist
    ├── PHASE-3-review.md   # UI & Control Panel Verification Checklist
    └── PHASE-4-review.md   # Soak, Chaos & Integration Verification Checklist
```
