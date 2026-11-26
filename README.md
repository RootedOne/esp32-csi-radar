# ESP32-C6 CSI Room Presence & Radar System

An end-to-end Wi-Fi 6 (802.11ax/n) Channel State Information (CSI) sensing platform pairing bare-metal **ESP-IDF v5.x firmware** on the **ESP32-C6** with a native **macOS 14+ SwiftUI & Accelerate** real-time radar dashboard, Tier 1 DSP perception engine, and deterministic simulation/soak test harnesses.

By measuring fine-grained multipath amplitude and sanitized phase perturbations across **56 active HT20 OFDM subcarriers** ($64$-carrier FFT frames at **20–100 Hz**), the system performs contact-free **motion detection**, **static human occupancy sensing**, and **respiratory rate estimation (BPM)** without cameras or wearables.

---

## System Architecture

```mermaid
flowchart LR
    subgraph Edge ["ESP32-C6 Edge Node (ESP-IDF v5.x)"]
        direction TB
        NVS["NVS Config Store (csi_cfg)"]
        WIFI_PHY["Wi-Fi 6 PHY (802.11ax/n/g/b, WIFI_PS_NONE)"]
        PING["Active ICMP Ping Trigger (1-100 Hz)"]
        DHCP["DHCP IP_EVENT Gateway Tracker"]
        CSI_CB["CSI RX Hook -> FreeRTOS Queue (64-deep)"]
        TX["Dual Transport Dispatcher (USB COBS / UDP)"]
        CMD["Command Handler (0x01-0x0A) + ACK"]
        LOG["Binary Log Hook (0x05 LOG_MSG)"]
        NVS -.-> WIFI_PHY
        NVS -.-> PING
        NVS -.-> CSI_CB
    end

    subgraph AP ["Wi-Fi Access Point / RF Responder"]
        GW["Router / Personal Hotspot (Default Gateway)"]
    end

    subgraph Host ["macOS 14+ SwiftUI Host (CSIRadarApp)"]
        direction TB
        IN["TransportManager (USB-Serial-JTAG + Network.framework UDP)"]
        PARSE["COBSDecoder + WireProtocolParser (CRC-16/CCITT-FALSE)"]
        DSP["Tier 1 DSP Pipeline (Accelerate / vDSP)"]
        UI["60 FPS Radar PPI, Spectrum, Variance, Breathing & Firmware Drawer"]
    end

    PING -->|"ICMP Echo Probes (1-100 Hz)"| GW
    GW -->|"802.11 ACKs & Multipath Frames"| WIFI_PHY
    DHCP -.->|"Auto Target IP (ip_info.gw)"| PING
    WIFI_PHY --> CSI_CB
    CSI_CB -->|"152B CSI_DATA (0x01)"| TX
    LOG -->|"LOG_MSG (0x05)"| TX

    TX -->|"USB CDC-ACM / COBS @ 921,600 baud"| IN
    TX -->|"Wi-Fi UDP Datagrams"| IN
    IN --> PARSE --> DSP --> UI

    UI -->|"Control & NVS Config Commands (0x01-0x0A)"| CMD
    CMD -->|"Originating-Transport ACK (0x04)"| TX
```

---

## Key Capabilities

### ESP32-C6 Firmware (`firmware/`)
- **Deterministic Active Probing (`ping_trigger.c`)**: Uses `esp_timer` + non-blocking raw ICMP Echo requests (`1–100 Hz`, default `20 Hz`, `CONFIG_FREERTOS_HZ=1000`) with `esp_wifi_set_ps(WIFI_PS_NONE)` to prevent DTIM modem-sleep rate caps.
- **Dynamic DHCP Gateway & Manual Override (`wifi_manager.c`)**: Automatically tracks `ip_info.gw` on `IP_EVENT_STA_GOT_IP` (handling router/mobile-hotspot DHCP changes seamlessly), with live override (`CMD_SET_TARGET_IP`) and `0.0.0.0` auto-revert.
- **Zero-Allocation CSI Capture (`csi_engine.c`)**: Captures `N = 64` complex `Int8` I/Q subcarriers in `wifi_csi_rx_cb`, queuing `152`-byte `CSI_DATA` frames (`0x01`) with hardware microsecond timestamps and configurable L-LTF / HT-LTF / STBC / LTF-merge filters (`CMD_SET_CSI_FILTERS`).
- **Dual Hot-Switchable Transport (`transport_uart.c`, `transport_udp.c`)**:
  - **USB-Serial-JTAG**: COBS framing (`0x00` delimiters), `16 KB` TX ring buffer, mutex-serialized atomic frame emission (never emits partial COBS frames).
  - **Wi-Fi UDP**: Non-blocking raw datagrams (`PROTOCOL_DEFAULT_UDP_PORT = 5005` for live socket/command binding; NVS stores configurable `DEFAULT_UDP_PORT = 5555`).
  - **Modes**: `TRANSPORT_USB` (`0x01`), `TRANSPORT_UDP` (`0x02`), and concurrent `TRANSPORT_BOTH` (`0x03`). `COMMAND_ACK` always replies over the originating transport before switching modes.
- **Persistent NVS Runtime Configuration (`nvs_config.c`)**: Stores Wi-Fi SSID/password (supports WPA2/WPA3 and open APs), rate, probe IP, transport mode, UDP port, and CSI filter flags under NVS namespace `"csi_cfg"`, queryable live via `CMD_GET_CONFIG` (`111`-byte payload) and resettable via `CMD_FACTORY_RESET`.
- **Non-Blocking Binary Log Streaming (`app_main.c`)**: Routes `ESP_LOG*` output into `0x05` (`LOG_MSG`) frames without starving CSI data transmission.

### macOS Host Application & DSP (`macOS/`)
- **Tier 1 Signal-Processing Pipeline** ([`docs/DSP_PIPELINE.md`](docs/DSP_PIPELINE.md)):
  - **HT20 Masking & AGC Normalization (`SubcarrierFilter`)**: Strips 8 guard/DC carriers (`-32..-29`, `0`, `29..31`), leaving 56 active carriers, and applies per-frame $L_2$ unit-vector amplitude normalization via `Accelerate` (`vDSP`) to remove hardware AGC jumps.
  - **CFO/SFO Linear Phase Sanitization (`SubcarrierFilter`)**: Sequentially unwraps $2\pi$ phase discontinuities across the 56 active subcarriers and removes linear phase slope and mean offset ($\hat{\phi}[k] = \phi[k] - a m_k - b$).
  - **Uniform Timestamp Resampling (`UniformResampler`)**: Maps jittery arrival timestamps (`UInt32` wrap-safe `tNow &- tPrev`) onto an exact uniform grid dynamically matching `frame.csiRateHz` (`20`/`50`/`100 Hz`) with a `500 ms` dropout guard and live rolling jitter estimation.
  - **Auto-Calibration & Top-K Subcarrier Selection (`AutoCalibrator`)**: Accumulates `200` empty-room frames for amplitude and phase baselines ($\mu_k, \sigma_k, \text{NF}_k$) and ranks the Top-20 most stable subcarriers by inverse noise floor $1 / (\sigma_k + \epsilon)$.
  - **Hybrid Presence & Slow-Drift Adaptive Baseline (`PresenceDetector`)**: Fuses amplitude and sanitized phase variance/shift (`70%` amplitude + `30%` phase) with Schmitt-trigger hysteresis, dwell holds, a strict `sigmaFloor = 0.005`, and a gated empty-room slow-drift EMA ($\sim 20\text{ s}$ time constant, frozen during `.occupiedStatic` and `.motionActive`).
  - **Sliding-Window PCA Denoising (`PCADenoiser`)**: Runs alongside live ingestion (when enabled) on the Top-20 normalized subcarriers, using deflated power iteration + Gram-Schmidt orthogonalization every ~0.5s with temporal sign continuity to flag uniform common-mode artifacts on `PC1` and isolate differential energy on `PC2`.
  - **Respiratory Estimation (`BreathingDetector`)**: Cascaded 4th-order Butterworth HPF/LPF IIR bandpass (`0.15–0.50 Hz` / `9–30 BPM`) over variance-ranked top-5 resampled subcarriers, strictly gated to `.occupiedStatic`, with Hampel spike rejection, discrete spectral SNR gating (`> 6.0 dB`), and autocorrelation/zero-crossing confidence scoring.
- **60 FPS SwiftUI Command Center**:
  - **Radar Sweep PPI (`RadarSweepView`)**: Circular polar sweep with `120°` exponential phosphor decay trail and motion blips.
  - **Live 64-OFDM Spectrum (`SubcarrierAmplitudeGraphView`)**: Color-coded active/pilot/null carriers with shaded $\mu_k \pm 2\sigma_k$ envelope.
  - **15s Variance History (`VarianceHistoryGraphView`)**: Real-time motion metric trace with room-state color tinting.
  - **Respiration Oscilloscope (`BreathingWaveformView`)**: Filtered breathing wave, inhalation/exhalation peak markers, BPM readout, and confidence bar.
  - **System Control Panel & Node Telemetry (`ControlPanelView`, `NodeStatusView`)**: Rate picker/slider (`1–100 Hz`), USB/UDP/BOTH hot-switch, sensitivity tuning (`0.25x–3.0x`), Tier 1 DSP toggles (**Phase Fusion**, **PCA Denoise**, **Adaptive Baseline**), resampler grid & jitter badges, calibration trigger, RSSI/loss/gateway/heap/uptime cards, and keyed reboot (`0xDEADBEEF`).
  - **Firmware Configuration & Live Log Console (`FirmwareDrawerView`)**: Live NVS editor, one-click `idf.py build & flash` (`FirmwareFlasher`), and filterable/exportable ESP32 + host log viewer (`LogStore`).

---

## Project Layout

```
.
├── docs/
│   ├── DSP_PIPELINE.md                 # Tier 1 DSP signal-processing reference
│   └── WIRE_PROTOCOL.md                # Binary wire protocol v1.0 & v1.1 extensions
├── firmware/                           # ESP-IDF v5.x project (target: esp32c6)
│   ├── CMakeLists.txt
│   ├── sdkconfig.defaults              # esp32c6 target, CSI enabled, 1000 Hz FreeRTOS tick
│   └── main/
│       ├── app_main.c                  # Boot sequence & 0x05 binary log hook
│       ├── cmd_handler.{c,h}           # Command parser (0x01-0x0A) & originating-transport ACK
│       ├── csi_engine.{c,h}            # Wi-Fi CSI callback, FreeRTOS queue & TX task
│       ├── nvs_config.{c,h}            # Persistent NVS store ("csi_cfg", 111B record)
│       ├── ping_trigger.{c,h}          # High-resolution ICMP trigger engine (1-100 Hz)
│       ├── telemetry.{c,h}             # 1 Hz & on-demand NODE_STATUS (0x03) emitter
│       ├── transport_uart.{c,h}        # USB-Serial-JTAG driver & COBS framing
│       ├── transport_udp.{c,h}         # Non-blocking lwIP UDP transport
│       ├── wifi_manager.{c,h}          # STA mode, WIFI_PS_NONE, dynamic DHCP gateway
│       └── wire_protocol.h             # Packed C wire structs & static size assertions
├── macOS/                              # Swift Package (macOS 14+, Swift 5.9+)
│   ├── Package.swift                   # Library (CSIRadar), App (CSIRadarApp), Tests
│   ├── CSIRadar/
│   │   ├── App/CSIRadarApp.swift       # App entry point & auto USB discovery
│   │   ├── DSP/                        # SubcarrierFilter, UniformResampler, AutoCalibrator,
│   │   │                               # PresenceDetector, PCADenoiser, BreathingDetector, CSIFrameBuffer
│   │   ├── Protocol/                   # WireProtocolParser, CommandDispatcher
│   │   ├── Services/                   # LogStore, FirmwareFlasher
│   │   ├── Transport/                  # SerialTransport, UDPTransport, COBSDecoder, TransportManager
│   │   ├── ViewModels/                 # DashboardViewModel, RadarSweepViewModel
│   │   └── Views/                      # DashboardView, RadarSweepView, ControlPanelView, FirmwareDrawerView, etc.
│   └── CSIRadarTests/                  # 76 Swift Testing tests across 8 suites
├── plans/csi-radar/v1/                 # 4-phase engineering plan, tasks & review checklists
├── tests/                              # Active Python pytest + Golden Vector suites & legacy Phase 1 mock-IDF C harness
└── tools/                              # Mock simulator, PCAP replay, soak/chaos & live verifiers
```

---

## Requirements

- **Hardware**: ESP32-C6 development board connected via native USB (`USB-Serial-JTAG` / `/dev/cu.usbmodem*`) and a 2.4 GHz Wi-Fi Access Point or Personal Hotspot.
- **macOS Host**: macOS 14+ (Sonoma or newer), Swift 5.9+ (Xcode / Command Line Tools).
- **Firmware Toolchain**: ESP-IDF v5.x (`v5.2+` recommended, with `esp32c6` target support).
- **Python Tooling (for simulator, benchmarks & protocol tests)**: Python 3.10+ and `pytest`.

---

## Quick Start

### 1. Configure, Build & Flash ESP32-C6 Firmware

Compile-time fallback credentials live in [`firmware/main/nvs_config.h`](firmware/main/nvs_config.h) (`DEFAULT_WIFI_SSID` / `DEFAULT_WIFI_PASS`). You can edit defaults before building or update them dynamically at runtime from the macOS **Firmware & Logs** drawer (`CMD_SET_WIFI` saved in NVS).

```bash
# Source your ESP-IDF environment
source ~/esp/esp-idf/export.sh

cd firmware
idf.py set-target esp32c6
idf.py build
idf.py -p /dev/cu.usbmodem11401 flash
```

> **Note**: The macOS app's **FIRMWARE & LOGS -> BUILD & FLASH (`idf.py`)** action also automates building and flashing (`$IDF_PATH/export.sh` or `~/esp/esp-idf/export.sh`) while releasing and reconnecting the active serial port.

### 2. Build & Launch the macOS Radar Application

```bash
cd macOS
swift build -c release
swift run -c release CSIRadarApp
```

On launch, `CSIRadarApp` automatically scans `/dev/cu.usbmodem*` (and `/dev/cu.usbserial*` as fallback), opens POSIX raw mode at `921,600` baud with `IOSSIOSPEED` and asserts `TIOCM_DTR | TIOCM_RTS`, fetches the active NVS configuration, and begins auto-calibrating the empty room (`200` frames).

### 3. Run Without Hardware (Mock ESP32-C6 Simulator)

Use the bit-accurate Python simulator in [`tools/mock_esp32_simulator.py`](tools/mock_esp32_simulator.py) to test scenarios (`EMPTY`, `OCCUPIED`, `MOTION`, `BREATHING`) over UDP and virtual serial (`openpty` symlink `/tmp/tty_esp32_mock`):

```bash
# Stream synthetic breathing CSI at 20 Hz over UDP (port 5005) + PTY
python3 tools/mock_esp32_simulator.py --scenario BREATHING --rate 20 --transport 3
```

Other diagnostic utilities in [`tools/`](tools/):
- [`tools/pcap_replay_harness.py`](tools/pcap_replay_harness.py) — replays `.bin` / `.pcap` CSI captures with microsecond pacing (`--verify-only` checks CRC-16 integrity without transmitting).
- [`tools/benchmark_throughput.py`](tools/benchmark_throughput.py) — benchmarks COBS + CRC-16 parsing throughput and UART link utilization.
- [`tools/soak_chaos_runner.py`](tools/soak_chaos_runner.py) — runs extended soak tests with random hot-switching chaos and heap/RSS leak auditing.
- [`tools/verify_serial_live.swift`](tools/verify_serial_live.swift) & [`tools/test_auto_gateway.swift`](tools/test_auto_gateway.swift) — direct hardware verification scripts using the `CSIRadar` Swift library.

---

## Testing & Verification

### macOS Swift Test Suite (76 tests across 8 suites)

```bash
cd macOS
swift test
```

Covers protocol golden vectors, COBS chunk recovery, POSIX serial & `NWListener` UDP transports, command ACK transactions, auto-calibration, phase sanitization, uniform resampling, PCA common-mode rejection, adaptive baseline gating, SwiftUI view-model throttling, firmware drawer/NVS config flows, and 10,000-frame soak stability.

Run the Tier 1 end-to-end 100 Hz pipeline benchmark in release mode:

```bash
cd macOS
swift test -c release --filter testTier1Pipeline100HzBenchmark
```

*Measured on Apple Silicon (`arm64e-apple-macos14.0`, release build): 1,000 frames processed in **0.004 s** (**0.0041 ms/frame**, **245,460 frames/sec**), within the `< 2.0 ms/frame` real-time budget.*

### Python Protocol, Simulator & Performance Tests

```bash
python3 -m pytest tests/ -v
python3 tests/test_golden_vectors.py
```

Validates CRC-16/CCITT-FALSE (`0x29B1` check on `"123456789"`), all 10 bit-accurate Golden Packet Test Vectors (`CSI_DATA`, `COMMAND`, `NODE_STATUS`, `COMMAND_ACK`), simulator physical scenarios, corruption recovery, 100 Hz UART bandwidth calculations (`156.0 kbps` = `~16.9%` of `921,600` baud), and parser latency SLAs.

---

## Documentation

- [`docs/WIRE_PROTOCOL.md`](docs/WIRE_PROTOCOL.md) — Complete byte-level packet layout, CRC-16 & COBS specs, v1.1 `LOG_MSG` / NVS configuration extensions (`0x05`, `0x06–0x0A`), state machines, and Golden Test Vectors.
- [`docs/DSP_PIPELINE.md`](docs/DSP_PIPELINE.md) — Mathematical reference for L2 AGC normalization, CFO/SFO phase sanitization, uniform resampling, PCA common-mode rejection, hybrid occupancy/motion gating, and respiratory IIR estimation.
- [`plans/csi-radar/v1/README.md`](plans/csi-radar/v1/README.md) — 4-phase v1 architecture blueprint, task specs (`TASK-01`–`TASK-08`), and phase review verification matrices.
