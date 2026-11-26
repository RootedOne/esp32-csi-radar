# ESP32-C6 CSI Room Presence & Radar System: Wire Protocol Specification

| Metadata | Value |
| :--- | :--- |
| **Document Version** | 1.1.0 |
| **Status** | Production Specification |
| **Target Hardware** | ESP32-C6 RISC-V SoC (ESP-IDF v5.x) |
| **Host Environment** | macOS 14+ (Sonoma / Sequoia) SwiftUI Canvas & Accelerate DSP |
| **Supported Transports** | USB-Serial-JTAG (CDC-ACM, configured @ 921,600 baud) & Wi-Fi UDP (IPv4 Datagrams) |
| **Default Delimiter** | 0x00 (COBS framed for Serial) / Datagram Boundary (UDP) |
| **CRC Standard** | CRC-16/CCITT-FALSE (Polynomial `0x1021`, Initial `0xFFFF`) |
| **Byte Ordering** | Pure Little-Endian for all multi-byte fields |

---

## 1. Overview & Architecture

### 1.1 System Components & Topology

The ESP32-C6 CSI Room Presence & Radar System is an edge-sensing and host-processing architecture that leverages 802.11 Wi-Fi Channel State Information (CSI) to detect micro-movements, human room presence, and respiratory motion. The system consists of three primary components:

```mermaid
flowchart LR
    subgraph Edge ["ESP32-C6 Edge Node (ESP-IDF v5.x)"]
        direction TB
        WIFI_PHY["Wi-Fi 6 PHY (802.11ax/b/g/n)"]
        CSI_CB["CSI Extraction Hook (esp_wifi_set_csi_rx_cb)"]
        PING_TASK["CSI Active Trigger Task (Ping Engine)"]
        NET_EVT["DHCP IP_EVENT Handler (Auto-Gateway Tracking)"]
        TX_ROUTER["Dual Transport Dispatcher"]
        CMD_PARSER["Command Ingestion & State Machine"]
    end

    subgraph AP ["Wi-Fi Access Point / RF Responder"]
        direction TB
        GATEWAY["iPhone Personal Hotspot / Wi-Fi Router (Default Gateway)"]
    end

    subgraph Host ["macOS 14+ SwiftUI Radar Host"]
        direction TB
        STREAM_IN["COBS / UDP Stream Ingestion Pipeline"]
        DSP_CORE["Tier 1 DSP Engine (Phase Sanitization, Resampling, PCA, IIR)"]
        UI_VIEW["SwiftUI Real-Time Presence & Radar Canvas"]
        CTRL_MGR["Control & Configuration Manager"]
    end

    PING_TASK -->|"1 Hz - 100 Hz ICMP Echo Probes"| GATEWAY
    GATEWAY -->|"802.11 ACK / Response RF Multipath"| WIFI_PHY
    WIFI_PHY --> CSI_CB
    CSI_CB --> TX_ROUTER
    NET_EVT -.->|"Dynamic Gateway IP"| PING_TASK

    TX_ROUTER -->|"USB Serial: COBS-Framed 921600 Baud"| STREAM_IN
    TX_ROUTER -->|"Wi-Fi UDP: Direct Datagrams (Port 5005)"| STREAM_IN

    CTRL_MGR -->|"Command Packets (USB/UDP)"| CMD_PARSER
    CMD_PARSER -.->|"SET_RATE / SET_TRANSPORT / SET_TARGET_IP"| PING_TASK
    CMD_PARSER -.->|"Switch Mode"| TX_ROUTER
    STREAM_IN --> DSP_CORE
    DSP_CORE --> UI_VIEW
```

1. **ESP32-C6 Edge Node (ESP-IDF v5.x)**:
   - Built on a 32-bit RISC-V core running FreeRTOS with the ESP-IDF v5.x wireless stack.
   - Operates in Wi-Fi Station (`WIFI_MODE_STA`) mode, connected to the 2.4 GHz 802.11b/g/n/ax wireless network.
   - Runs a dedicated low-jitter active probing engine (`Ping Engine`) to stimulate bidirectional 802.11 frame exchanges.
   - Captures raw OFDM Channel State Information (subcarrier I/Q components, RSSI, channel metrics) on received RF frames via `esp_wifi_set_csi_rx_cb`.
   - Packages CSI measurements into structured binary frames, verifies payload integrity via hardware/software CRC-16, and dispatches them across active transport channels.

2. **iPhone Hotspot / Wi-Fi Access Point (Gateway)**:
   - Provides 802.11 infrastructure networking and acts as the default IP gateway (e.g. `172.20.10.1` on iOS Personal Hotspot, or `192.168.4.1` / `192.168.1.1` on local APs).
   - Acts as the RF responder: responding to Layer-2/Layer-3 traffic (ARP replies, ICMP Echo replies, UDP ACKs), generating the wireless multipath transmissions from which the ESP32-C6 extracts channel frequency responses.

3. **macOS 14+ SwiftUI Application (Radar Host)**:
   - High-performance desktop application built in Swift 5.9+ utilizing SwiftUI Canvas rendering, Apple Accelerate (`vDSP`), and Apple's `Network.framework`.
   - Ingests incoming byte streams from USB-Serial-JTAG (CDC-ACM configured at 921,600 baud) and/or Wi-Fi UDP datagrams on port 5005.
   - Decodes COBS frames, validates CRC-16 checksums, and feeds real-time I/Q matrices into the digital signal processing (DSP) pipeline.
   - Computes L2-normalized subcarrier magnitudes, sanitized phase variance, PCA common-mode denoising, room presence/motion states, and breathing BPM indicators.
   - Transmits control commands to tune trigger rates, hot-switch transport modes, set manual ping targets, configure NVS settings, and request telemetry.

---

### 1.2 Dual-Mode Transport Architecture

The wire protocol provides unified packet serialization over two complementary transport layers:

| Characteristic | USB Serial Transport | Wi-Fi UDP Transport |
| :--- | :--- | :--- |
| **Physical Interface** | Native USB-Serial-JTAG (CDC-ACM) | 2.4 GHz 802.11b/g/n/ax Wireless LAN |
| **Baud Rate / Link Speed** | 921,600 baud host termios / `IOSSIOSPEED` (USB Full-Speed CDC) | Wi-Fi 802.11ax/n/g/b infrastructure link |
| **Framing Layer** | COBS (Consistent Overhead Byte Stuffing) with `0x00` Delimiter | Direct raw datagrams (UDP Layer 4 boundary) |
| **Packet Overhead** | $+1$ byte per 254 data bytes $+ 2$ delimiter bytes (`0x00`) | $0$ byte framing overhead; standard 8-byte UDP header |
| **Primary Use Case** | Bench testing, zero-packet-loss logging, tethered setup | Untethered in-room deployment, flexible sensor placement |
| **Flow Control** | Ring buffer backpressure; frame drops on overflow | UDP best-effort; buffer drops on network socket overflow |

#### Hot-Switching Operational Modes (`SET_TRANSPORT`)
The transport engine operates under three mutually accessible modes:
- `0x01` (`TRANSPORT_USB`): Dispatches outgoing CSI data and Node Status telemetry exclusively over USB Serial. Wi-Fi UDP transmit sockets remain idle to conserve RF bandwidth and power.
- `0x02` (`TRANSPORT_UDP`): Dispatches outgoing CSI, telemetry, and log packets exclusively over Wi-Fi UDP datagrams to port 5005 (ACKs for commands received over USB are still sent back over USB).
- `0x03` (`TRANSPORT_BOTH`): Concurrent dual-streaming mode. Every outgoing CSI frame and telemetry packet is replicated and delivered simultaneously to both the USB Serial COBS pipeline and the Wi-Fi UDP socket. This mode is critical during RF environment validation, wireless latency benchmarking, and automated regression testing.

Hot-switching between modes is instantaneous and non-destructive. Upon receipt of a valid `SET_TRANSPORT` control packet, the ESP32 atomic transport selector updates immediately. Active Wi-Fi connections and USB CDC endpoints are never torn down or re-initialized.

---

### 1.3 CSI Trigger Mechanism & Active Ping Engine

Passive Wi-Fi sniffing only receives packets during sporadic background network traffic or intermittent 802.11 beacon intervals (~10 Hz), which is insufficient for real-time motion variance and respiratory frequency analysis. To achieve a stable, deterministic CSI sampling cadence, the ESP32-C6 firmware employs an active probing architecture:

```mermaid
sequenceDiagram
    autonumber
    participant PT as ESP32 Ping Task (FreeRTOS)
    participant IP as lwIP Netif Stack
    participant PHY as ESP32-C6 RF Baseband
    participant GW as AP Gateway (iPhone Hotspot)
    participant CB as CSI Callback (esp_wifi_set_csi_rx_cb)
    participant TX as Transport Dispatcher

    loop Sampling Interval T = 1 / target_hz (e.g. 50 ms @ 20 Hz)
        PT->>IP: Dispatch Probe Packet (ICMP Echo Req, ID 0xC510) to Active Target IP
        IP->>PHY: Transmit 802.11 Data Frame over RF
        PHY->>GW: 802.11 Transmit Frame (Airwaves)
        GW-->>PHY: 802.11 ACK / Response Frame (Multipath)
        PHY->>CB: Extract wifi_csi_info_t (RSSI, Channel, I/Q Buffer)
        CB->>TX: Queue CSI Data Packet (Type 0x01)
        TX-->>TX: Serialize, CRC-16, Frame & Send (USB / UDP)
    end
```

- **Trigger Engine**: An `esp_timer` periodic callback (`1,000,000 / target_hz` µs) wakes a FreeRTOS worker task (`ping_trigger_task`) via `xTaskNotifyGive`.
- **Configurable Cadence**: The default rate is **20 Hz** (sufficient for human presence and coarse gait tracking with low channel utilization). The host can dynamically scale this up to **100 Hz** (for high-fidelity chest micro-displacement and vital sign monitoring) via the `SET_RATE` command.
- **Probe Construction**: The probe is a minimal raw ICMP Echo Request (`SOCK_RAW`, `IPPROTO_ICMP`, ID `0xC510`) directed to the active target IP. The gateway Access Point immediately returns a physical 802.11 ACK and ICMP Echo Reply over the airwaves (`recv()` drains replies to keep socket buffers empty).
- **CSI Extraction**: The incoming 802.11 RF signal undergoes channel estimation on the ESP32-C6 baseband hardware. The ESP-IDF CSI hook (`esp_wifi_set_csi_rx_cb`) intercepts the frame, extracting the signed 8-bit In-phase ($I$) and Quadrature ($Q$) components for all active OFDM subcarriers.

---

### 1.4 Dynamic Gateway Detection & Target Management

The system features zero-configuration network onboarding through automated gateway tracking with optional manual override:

```mermaid
stateDiagram-v2
    [*] --> STA_DISCONNECTED: Node Boot
    STA_DISCONNECTED --> STA_CONNECTING: Connect to SSID (Hotspot / AP)
    STA_CONNECTING --> STA_GOT_IP: Wi-Fi Connected
    STA_GOT_IP --> AUTO_GATEWAY: Read ip_info.gw (DHCP)
    
    state AUTO_GATEWAY {
        [*] --> PINGING_GW: Set active_target_ip = ip_info.gw
        PINGING_GW --> PINGING_GW: Periodic Probing & CSI Extraction
    }

    AUTO_GATEWAY --> MANUAL_OVERRIDE: Receive SET_TARGET_IP (IP != 0.0.0.0)
    
    state MANUAL_OVERRIDE {
        [*] --> PINGING_CUSTOM: Set active_target_ip = target_ip
        PINGING_CUSTOM --> PINGING_CUSTOM: Periodic Probing to Static IP
    }

    MANUAL_OVERRIDE --> AUTO_GATEWAY: Receive SET_TARGET_IP (IP == 0.0.0.0)
    AUTO_GATEWAY --> STA_CONNECTING: AP Roam / Disconnect (WIFI_EVENT_STA_DISCONNECTED)
    MANUAL_OVERRIDE --> STA_CONNECTING: AP Roam / Disconnect (WIFI_EVENT_STA_DISCONNECTED)
    STA_GOT_IP --> MANUAL_OVERRIDE: Re-acquired IP with Manual Flag Active
```

1. **Automatic Gateway Acquisition (`target_mode = 0`)**:
   - When the ESP32-C6 connects to a Wi-Fi Access Point (such as an iPhone Personal Hotspot), the ESP-IDF event loop issues `IP_EVENT_STA_GOT_IP`.
   - The firmware inspects `ip_event_got_ip_t::ip_info.gw` to extract the network gateway's IPv4 address.
   - The ping engine immediately sets its active target to this gateway IP without requiring any configuration from the macOS host.

2. **Seamless AP Handover & Reconnection**:
   - If the iPhone Hotspot is restarted, re-keyed, or the ESP32 roams to an alternate AP, a `WIFI_EVENT_STA_DISCONNECTED` event suspends the active ping engine.
   - Upon reconnecting and receiving a new `IP_EVENT_STA_GOT_IP`, the firmware updates its active gateway IP to match the new subnet's gateway, resetting the ping engine automatically.

3. **Manual Target Override (`target_mode = 1`)**:
   - The macOS host application can redirect CSI probes to any dedicated network endpoint (e.g. an auxiliary receiver node, workstation, or test reflector) by sending `SET_TARGET_IP` with the desired IPv4 address.
   - The ESP32 immediately updates `active_target_ip = target_ip`, sets `target_mode = 1`, and redirects all subsequent ping packets.

4. **Reverting to Auto-Gateway**:
   - Sending `SET_TARGET_IP` with `target_ip = 0.0.0.0` clears the manual override flag and immediately restores automatic DHCP gateway tracking (`target_mode = 0`).

---

## 2. Byte-Level Packet Specifications & Framing Layer

### 2.1 Fundamental Wire Rules

To ensure zero ambiguity between the ESP-IDF C firmware and the macOS Swift host application, all packets adhere to the following wire conventions:
1. **Endianness**: Pure **Little-Endian** byte ordering for all multi-byte primitive fields (`uint16_t`, `uint32_t`, `uint64_t`, `int16_t`). Least significant byte (LSB) resides at the lowest memory offset.
2. **Alignment & Padding**: All wire structures are strictly packed with 1-byte alignment (`#pragma pack(push, 1)` or `__attribute__((packed))`). No internal or trailing compiler padding bytes are permitted.
3. **Magic Identification**: All protocol frames begin with a 2-byte magic delimiter: `0xC5, 0x11` (Little-Endian uint16_t value `0x11C5`).
4. **Header Uniformity**: Every frame shares a common 4-byte prefix:
   - `Offset 0-1`: Magic (`0xC5, 0x11`)
   - `Offset 2`: Packet Type (`0x01` = CSI_DATA, `0x02` = COMMAND, `0x03` = NODE_STATUS, `0x04` = COMMAND_ACK, `0x05` = LOG_MSG; see Section 9 for `0x05` and NVS commands `0x06`–`0x0A`)
   - `Offset 3`: Protocol Version (`0x01`)

---

### 2.2 CRC-16 Specification (CRC-16/CCITT-FALSE)

Every packet concludes with a 2-byte CRC-16 checksum validating data integrity across the wire.

| Parameter | Specification Value |
| :--- | :--- |
| **Standard Name** | **CRC-16/CCITT-FALSE** (also known as CRC-16/AUTOSAR, CRC-16/IBM-3740) |
| **Polynomial** | `0x1021` ($x^{16} + x^{12} + x^5 + 1$) |
| **Initial Value (`Init`)** | `0xFFFF` |
| **Reflect In (`RefIn`)** | `false` (MSB-first processing per byte) |
| **Reflect Out (`RefOut`)** | `false` |
| **Final XOR Value (`XorOut`)** | `0x0000` |
| **Check Value on ASCII `"123456789"`** | **`0x29B1`** |
| **Calculation Scope** | Covers all bytes from Byte 0 (First Magic Byte `0xC5`) up to and including the byte immediately preceding the CRC field (Length $N_{\text{pkt}} - 2$ bytes). |
| **On-Wire Serialization** | Little-Endian: Byte $N-2$ contains `CRC & 0xFF`, Byte $N-1$ contains `(CRC >> 8) & 0xFF`. |

#### Reference C Implementation
```c
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

/**
 * @brief Computes CRC-16/CCITT-FALSE using the standard bitwise algorithm.
 * @param data Pointer to buffer covering Byte 0 up to payload end.
 * @param length Total number of bytes before the CRC16 field.
 * @return Computed 16-bit CRC value.
 */
uint16_t crc16_ccitt_false_bitwise(const uint8_t *data, size_t length) {
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < length; i++) {
        crc ^= ((uint16_t)data[i] << 8);
        for (int bit = 0; bit < 8; bit++) {
            if (crc & 0x8000) {
                crc = (crc << 1) ^ 0x1021;
            } else {
                crc = crc << 1;
            }
        }
    }
    return crc;
}

/**
 * @brief Fast 256-entry lookup table implementation for high-throughput streaming.
 */
static const uint16_t crc16_table[256] = {
    0x0000, 0x1021, 0x2042, 0x3063, 0x4084, 0x50A5, 0x60C6, 0x70E7,
    0x8108, 0x9129, 0xA14A, 0xB16B, 0xC18C, 0xD1AD, 0xE1CE, 0xF1EF,
    0x1231, 0x0210, 0x3273, 0x2252, 0x52B5, 0x4294, 0x72F7, 0x62D6,
    0x9339, 0x8318, 0xB37B, 0xA35A, 0xD3BD, 0xC39C, 0xF3FF, 0xE3DE,
    0x2462, 0x3443, 0x0420, 0x1401, 0x64E6, 0x74C7, 0x44A4, 0x5485,
    0xA56A, 0xB54B, 0x8528, 0x9509, 0xE5EE, 0xF5CF, 0xC5AC, 0xD58D,
    0x3653, 0x2672, 0x1611, 0x0630, 0x76D7, 0x66F6, 0x5695, 0x46B4,
    0xB75B, 0xA77A, 0x9719, 0x8738, 0xF7DF, 0xE7FE, 0xD79D, 0xC7BC,
    0x48C4, 0x58E5, 0x6886, 0x78A7, 0x0840, 0x1861, 0x2802, 0x3823,
    0xC9CC, 0xD9ED, 0xE98E, 0xF9AF, 0x8948, 0x9969, 0xA90A, 0xB92B,
    0x5AF5, 0x4AD4, 0x7AB7, 0x6A96, 0x1A71, 0x0A50, 0x3A33, 0x2A12,
    0xDBFD, 0xCBDC, 0xFBBF, 0xEB9E, 0x9B79, 0x8B58, 0xBB3B, 0xAB1A,
    0x6CA6, 0x7C87, 0x4CE4, 0x5CC5, 0x2C22, 0x3C03, 0x0C60, 0x1C41,
    0xEDAE, 0xFD8F, 0xCDEC, 0xDDCD, 0xAD2A, 0xBD0B, 0x8D68, 0x9D49,
    0x7E97, 0x6EB6, 0x5ED5, 0x4EF4, 0x3E13, 0x2E32, 0x1E51, 0x0E70,
    0xFF9F, 0xEFBE, 0xDFDD, 0xCFFC, 0xBF1B, 0xAF3A, 0x9F59, 0x8F78,
    0x9188, 0x81A9, 0xB1CA, 0xA1EB, 0xD10C, 0xC12D, 0xF14E, 0xE16F,
    0x1080, 0x00A1, 0x30C2, 0x20E3, 0x5004, 0x4025, 0x7046, 0x6067,
    0x83B9, 0x9398, 0xA3FB, 0xB3DA, 0xC33D, 0xD31C, 0xE37F, 0xF35E,
    0x02B1, 0x1290, 0x22F3, 0x32D2, 0x4235, 0x5214, 0x6277, 0x7256,
    0xB5EA, 0xA5CB, 0x95A8, 0x8589, 0xF56E, 0xE54F, 0xD52C, 0xC50D,
    0x34E2, 0x24C3, 0x14A0, 0x0481, 0x7466, 0x6447, 0x5424, 0x4405,
    0xA7DB, 0xB7FA, 0x8799, 0x97B8, 0xE75F, 0xF77E, 0xC71D, 0xD73C,
    0x26D3, 0x36F2, 0x0691, 0x16B0, 0x6657, 0x7676, 0x4615, 0x5634,
    0xD94C, 0xC96D, 0xF90E, 0xE92F, 0x99C8, 0x89E9, 0xB98A, 0xA9AB,
    0x5844, 0x4865, 0x7806, 0x6827, 0x18C0, 0x08E1, 0x3882, 0x28A3,
    0xCB7D, 0xDB5C, 0xEB3F, 0xFB1E, 0x8BF9, 0x9BD8, 0xABBB, 0xBB9A,
    0x4A75, 0x5A54, 0x6A37, 0x7A16, 0x0AF1, 0x1AD0, 0x2AB3, 0x3A92,
    0xFD2E, 0xED0F, 0xDD6C, 0xCD4D, 0xBDAA, 0xAD8B, 0x9DE8, 0x8DC9,
    0x7C26, 0x6C07, 0x5C64, 0x4C45, 0x3CA2, 0x2C83, 0x1CE0, 0x0CC1,
    0xEF1F, 0xFF3E, 0xCF5D, 0xDF7C, 0xAF9B, 0xBFBA, 0x8FD9, 0x9FF8,
    0x6E17, 0x7E36, 0x4E55, 0x5E74, 0x2E93, 0x3EB2, 0x0ED1, 0x1EF0
};

uint16_t crc16_ccitt_false_fast(const uint8_t *data, size_t length) {
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < length; i++) {
        crc = (crc << 8) ^ crc16_table[((crc >> 8) ^ data[i]) & 0xFF];
    }
    return crc;
}
```

---

### 2.3 Framing Layer Specification

The protocol distinguishes between stream-oriented (USB Serial) and datagram-oriented (Wi-Fi UDP) transport mechanisms:

```mermaid
flowchart TD
    RAW_PKT["Raw Binary Packet (Magic + Payload + CRC16)"]
    
    subgraph SerialPipe ["USB Serial Delivery Pipeline"]
        COBS_ENC["COBS Encoder (Zero Elimination)"]
        ADD_DELIM["Append 0x00 Delimiters (0x00 + Encoded + 0x00)"]
        UART_TX["USB-Serial-JTAG / UART Driver (921,600 Baud)"]
        COBS_ENC --> ADD_DELIM --> UART_TX
    end

    subgraph UDPPipe ["Wi-Fi UDP Delivery Pipeline"]
        UDP_SOCK["lwIP UDP Socket (sendto)"]
        IP_LAYER["Wi-Fi 802.11 PHY Datagram"]
        UDP_SOCK --> IP_LAYER
    end

    RAW_PKT -->|"TRANSPORT_USB or BOTH"| COBS_ENC
    RAW_PKT -->|"TRANSPORT_UDP or BOTH"| UDP_SOCK
```

#### 2.3.1 USB Serial Framing: Consistent Overhead Byte Stuffing (COBS)
UART and USB CDC-ACM provide continuous byte streams without inherent packet delineations. To prevent in-band delimiter collisions (since fields such as sequence numbers, timestamps, and I/Q data frequently contain `0x00`), packets are encoded with **Consistent Overhead Byte Stuffing (COBS)**:

1. **Delimiter**: The byte value `0x00` is strictly reserved as the **Frame Delimiter**.
2. **Zero Elimination**: COBS replaces every `0x00` byte in the unencoded packet with a non-zero offset pointing to the next `0x00` occurrence.
3. **Overhead Bounds**: For an unencoded packet of size $S$ bytes, COBS adds at most:
   $$\text{Overhead} = 1 + \left\lceil \frac{S}{254} \right\rceil \text{ bytes}$$
   For a 152-byte CSI frame, the overhead is exactly 2 bytes.
4. **Wire Sequence**: Packets are framed as `0x00 <COBS_DATA> 0x00`. The leading `0x00` flushes any corrupted partial bytes from buffer underruns, and the trailing `0x00` triggers packet disassembly.

#### 2.3.2 Wi-Fi UDP Framing: Direct Datagrams
Wi-Fi UDP operates on discrete, atomic Layer-4 datagrams:
1. **Zero Framing Overhead**: Datagram length is defined by the IP/UDP header. Therefore, packets transmitted over UDP are **NOT** encoded with COBS.
2. **Payload Content**: The UDP datagram payload contains the exact raw binary packet: `Magic (0xC5, 0x11)` through `CRC-16`.
3. **Port Assignment**: By default, UDP transmissions are directed to destination port **`5005`**. The ESP32 listens on port **`5005`** for incoming control commands.

---

## 3. CSI Data Frame Packet Format (Packet Type 0x01)

### 3.1 Overview & Delivery Profile
The CSI Data Frame transmits raw Channel State Information extracted from received 802.11 frames. It is emitted at the rate defined by `SET_RATE` (default 20 Hz, up to 100 Hz).

### 3.2 Byte-Level Field Offset Table

| Byte Offset (Dec) | Byte Offset (Hex) | Field Name | Data Type | Size (Bytes) | Endianness | Description | Example / Range |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **0 - 1** | `0x00 - 0x01` | `magic` | `uint8_t[2]` | 2 | Little-Endian | Protocol Magic: `0xC5, 0x11` (`0x11C5`) | `0xC5, 0x11` |
| **2** | `0x02` | `packet_type` | `uint8_t` | 1 | N/A | Packet Type Identifier: `0x01` (`CSI_DATA`) | `0x01` |
| **3** | `0x03` | `version` | `uint8_t` | 1 | N/A | Protocol Version: `0x01` | `0x01` |
| **4 - 7** | `0x04 - 0x07` | `sequence_number` | `uint32_t` | 4 | Little-Endian | Monotonically increasing frame counter | `1001` (`0x000003E9`) |
| **8 - 15** | `0x08 - 0x0F` | `timestamp_us` | `uint64_t` | 8 | Little-Endian | ESP32 monotonic microsecond timer (`esp_timer_get_time()`) | `50,000,000` µs |
| **16** | `0x10` | `rssi` | `int8_t` | 1 | Signed | Received Signal Strength Indicator in dBm | `-60` dBm (`0xC4`) |
| **17** | `0x11` | `channel` | `uint8_t` | 1 | N/A | Primary RF Channel index | `6` (`0x06`) |
| **18 - 19** | `0x12 - 0x13` | `csi_rate_hz` | `uint16_t` | 2 | Little-Endian | Active measured trigger/sampling rate in Hz | `20` Hz (`0x0014`) |
| **20 - 21** | `0x14 - 0x15` | `num_subcarriers` | `uint16_t` | 2 | Little-Endian | Number of subcarriers $N$ in I/Q array | `64` (`0x0040`) |
| **22 to 21+2N**| `0x16 to ...` | `iq_data` | `int8_t[2*N]` | $2 	imes N$ | Signed pairs | Interleaved $I_k, Q_k$ subcarrier components | Array of $[-128, 127]$ |
| **22+2N to 23+2N** | `...` | `crc16` | `uint16_t` | 2 | Little-Endian | CRC-16/CCITT-FALSE covering bytes `0` to `21+2N` | Calculated Checksum |

$$\text{Total Packet Length} = 24 + 2N \text{ bytes}$$
- For $N = 64$ (Standard HT20): Total length = **152 bytes** (Header: 22 bytes, Payload: 128 bytes, CRC: 2 bytes).
- For $N = 128$ (HT40 / Dual-Band): Total length = **280 bytes** (Header: 22 bytes, Payload: 256 bytes, CRC: 2 bytes).

---

### 3.3 Detailed Field Semantics

- **`magic[2]`**: Fixed sync word `0xC5, 0x11`. Host parsers scan byte streams for this sequence when acquiring framing lock.
- **`packet_type`**: Fixed at `0x01` (`CSI_DATA`). Demultiplexes payload handling in host application.
- **`version`**: Fixed at `0x01` for this protocol specification.
- **`sequence_number`**: Increments by 1 for each captured CSI frame. Used by macOS DSP pipeline to detect packet loss, calculate jitter, and track buffer overflow drops. Wraps from $2^{32}-1$ to 0.
- **`timestamp_us`**: Monotonically advancing hardware microsecond timestamp (`esp_timer_get_time()`). Independent of network NTP synchronization, providing microsecond-level timing for uniform resampling and respiratory analysis.
- **`rssi`**: Signed 8-bit integer representing AP signal strength in dBm (typically $-90$ dBm to $-20$ dBm).
- **`channel`**: Primary operating Wi-Fi channel (1-14 in 2.4 GHz band).
- **`csi_rate_hz`**: Real-time calculated rate of outgoing CSI frames over the preceding 1-second rolling window. Allows the host to verify trigger task performance.
- **`num_subcarriers`**: Count of subcarriers $N$ included in the `iq_data` payload.
- **`iq_data`**: Interleaved stream of signed 8-bit integers:
  $$[I_0, Q_0, I_1, Q_1, I_2, Q_2, \dots, I_{N-1}, Q_{N-1}]$$
  - Subcarrier index $k$ component: $I_k = \text{iq\_data}[2k]$, $Q_k = \text{iq\_data}[2k + 1]$.
- **`crc16`**: 16-bit CRC covering bytes 0 through $21 + 2N$. Transmitted Little-Endian (low byte first).

---

### 3.4 I/Q Channel Data Representation & ESP32-C6 Subcarrier Mapping

For standard 20 MHz 802.11n/ax channels ($N = 64$), subcarriers are indexed from $-32$ to $+31$:
- **Null Guard Subcarriers**: Indices $-32, -31, -30, -29$ and $+29, +30, +31$ contain zero or low-energy noise floor readings.
- **Pilot Subcarriers**: Indices $-21, -7, +7, +21$ are continuous pilot tones.
- **DC Subcarrier**: Index $0$ corresponds to the central carrier frequency.
- **Data Subcarriers**: Remaining 52 subcarriers carry modulated OFDM data.

#### Signal Processing Formulation
Each subcarrier channel frequency response $H_k$ is represented in the complex plane as:
$$H_k = I_k + j Q_k$$

From the raw signed 8-bit components, the macOS host DSP pipeline computes:
1. **Subcarrier Amplitude**:
   $$|H_k| = \sqrt{I_k^2 + Q_k^2}$$
2. **Subcarrier Phase**:
   $$\angle H_k = \operatorname{atan2}(Q_k, I_k)$$

---

## 4. Control Commands (Mac -> ESP32) & Responses

Control commands enable the macOS SwiftUI host application to configure the ESP32-C6 sensor node during active operation (see Section 9 for v1.1 commands `0x06`–`0x0A` and `LOG_MSG` `0x05`).

### 4.1 Command Packet Format (Packet Type 0x02)

| Byte Offset (Dec) | Byte Offset (Hex) | Field Name | Data Type | Size (Bytes) | Endianness | Description |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **0 - 1** | `0x00 - 0x01` | `magic` | `uint8_t[2]` | 2 | Little-Endian | Protocol Magic: `0xC5, 0x11` (`0x11C5`) |
| **2** | `0x02` | `packet_type` | `uint8_t` | 1 | N/A | Packet Type: `0x02` (`COMMAND`) |
| **3** | `0x03` | `version` | `uint8_t` | 1 | N/A | Protocol Version: `0x01` |
| **4 - 7** | `0x04 - 0x07` | `sequence_number` | `uint32_t` | 4 | Little-Endian | Transaction / Sequence ID generated by host |
| **8** | `0x08` | `command_id` | `uint8_t` | 1 | N/A | Command Identifier (Table 4.2) |
| **9 - 10** | `0x09 - 0x0A` | `payload_length` | `uint16_t` | 2 | Little-Endian | Length of Command Payload $L$ in bytes |
| **11 to 10+L** | `0x0B to ...` | `payload` | `uint8_t[L]` | $L$ | N/A | Command-specific payload |
| **11+L to 12+L** | `...` | `crc16` | `uint16_t` | 2 | Little-Endian | CRC-16 covering bytes `0` to `10+L` |

$$\text{Total Command Packet Length} = 13 + L \text{ bytes}$$

---

### 4.2 Command Registry & Payload Specifications

| Command ID | Command Name | Payload Length $L$ | Payload Field | Data Type | Range / Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`0x01`** | **`SET_RATE`** | 2 bytes | `target_hz` | `uint16_t` | Range: `1` to `100` Hz. Default: `20` Hz. Sets ping trigger frequency. |
| **`0x02`** | **`SET_TRANSPORT`** | 1 byte | `mode` | `uint8_t` | `0x01` = USB Serial, `0x02` = Wi-Fi UDP, `0x03` = BOTH concurrent. |
| **`0x03`** | **`SET_TARGET_IP`** | 4 bytes | `target_ip` | `uint32_t` | Little-Endian IPv4 address (e.g. `192.168.1.100` = `0x6401A8C0`). Setting `0.0.0.0` reverts to auto-gateway. |
| **`0x04`** | **`PING_STATUS`** | 0 bytes | None | N/A | Requests immediate emission of `NODE_STATUS` telemetry packet. |
| **`0x05`** | **`REBOOT`** | 4 bytes | `reboot_key` | `uint32_t` | Safety unlock key: Must equal `0xDEADBEEF` (`0xEF, 0xBE, 0xAD, 0xDE`). |

---

### 4.3 Command ACK / Response Packet Format (Packet Type 0x04)

Every command sent by the macOS host is processed by the ESP32-C6 command dispatcher, which responds immediately with a `COMMAND_ACK` packet.

| Byte Offset (Dec) | Byte Offset (Hex) | Field Name | Data Type | Size (Bytes) | Endianness | Description |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **0 - 1** | `0x00 - 0x01` | `magic` | `uint8_t[2]` | 2 | Little-Endian | Protocol Magic: `0xC5, 0x11` (`0x11C5`) |
| **2** | `0x02` | `packet_type` | `uint8_t` | 1 | N/A | Packet Type: `0x04` (`COMMAND_ACK`) |
| **3** | `0x03` | `version` | `uint8_t` | 1 | N/A | Protocol Version: `0x01` |
| **4 - 7** | `0x04 - 0x07` | `sequence_number` | `uint32_t` | 4 | Little-Endian | Transaction ID matching the received command |
| **8** | `0x08` | `command_id` | `uint8_t` | 1 | N/A | Echoed Command ID being acknowledged |
| **9** | `0x09` | `status_code` | `uint8_t` | 1 | N/A | Execution Status Code (Table 4.4) |
| **10 - 11** | `0x0A - 0x0B` | `response_len` | `uint16_t` | 2 | Little-Endian | Length of optional response data $M$ (default `0`) |
| **12 to 11+M** | `0x0C to ...` | `response_data` | `uint8_t[M]` | $M$ | N/A | Diagnostic data / return payload |
| **12+M to 13+M** | `...` | `crc16` | `uint16_t` | 2 | Little-Endian | CRC-16 covering bytes `0` to `11+M` |

$$\text{Total ACK Packet Length} = 14 + M \text{ bytes}$$

---

### 4.4 Status Code Registry

| Status Code | Name | Description |
| :--- | :--- | :--- |
| **`0x00`** | **`STATUS_SUCCESS`** | Command validated, executed successfully, and state updated. |
| **`0x01`** | **`STATUS_ERR_CRC`** | Command packet CRC mismatch. Packet discarded without execution. |
| **`0x02`** | **`STATUS_ERR_UNKNOWN_CMD`**| Command ID not recognized by firmware dispatcher. |
| **`0x03`** | **`STATUS_ERR_INVALID_PAYLOAD`**| Payload length or parameter values out of acceptable operational bounds. |
| **`0x04`** | **`STATUS_ERR_NODE_BUSY`** | Node currently processing higher-priority task; command rejected. |
| **`0x05`** | **`STATUS_ERR_EXEC_FAILED`**| Hardware or network peripheral execution error (e.g. reboot key invalid). |

---

## 5. Node Status Telemetry Packet Specification (Packet Type 0x03)

### 5.1 Telemetry Emission Architecture
The `NODE_STATUS` telemetry packet provides continuous diagnostic monitoring of the ESP32-C6 node's operational health, RF link performance, heap integrity, and transport queue dynamics. It is emitted in two scenarios:
1. **Periodic Heartbeat**: Emitted automatically by the ESP32 telemetry task at a fixed interval of **1.0 Hz** across all active transport channels.
2. **On-Demand**: Emitted immediately upon receipt of a `PING_STATUS` (`0x04`) control command.

### 5.2 Byte-Level Field Offset Table

| Byte Offset (Dec) | Byte Offset (Hex) | Field Name | Data Type | Size (Bytes) | Endianness | Description | Example / Range |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **0 - 1** | `0x00 - 0x01` | `magic` | `uint8_t[2]` | 2 | Little-Endian | Protocol Magic: `0xC5, 0x11` (`0x11C5`) | `0xC5, 0x11` |
| **2** | `0x02` | `packet_type` | `uint8_t` | 1 | N/A | Packet Type: `0x03` (`NODE_STATUS`) | `0x03` |
| **3** | `0x03` | `version` | `uint8_t` | 1 | N/A | Protocol Version: `0x01` | `0x01` |
| **4 - 7** | `0x04 - 0x07` | `sequence_number` | `uint32_t` | 4 | Little-Endian | Telemetry sequence counter | `42` (`0x0000002A`) |
| **8 - 15** | `0x08 - 0x0F` | `timestamp_us` | `uint64_t` | 8 | Little-Endian | ESP32 microsecond timestamp | `12,345,678,000` µs |
| **16 - 19** | `0x10 - 0x13` | `heap_free` | `uint32_t` | 4 | Little-Endian | Available free internal heap in bytes | `184,320` B (~180 KB) |
| **20 - 27** | `0x14 - 0x1B` | `uptime_ms` | `uint64_t` | 8 | Little-Endian | System uptime in milliseconds | `12,345` ms |
| **28** | `0x1C` | `wifi_rssi` | `int8_t` | 1 | Signed | Connected AP RSSI in dBm | `-55` dBm (`0xC9`) |
| **29 - 30** | `0x1D - 0x1E` | `actual_hz` | `uint16_t` | 2 | Little-Endian | Measured CSI transmission rate | `20` Hz (`0x0014`) |
| **31 - 34** | `0x1F - 0x22` | `dropped_frames` | `uint32_t` | 4 | Little-Endian | Cumulative dropped CSI frame counter | `0` (`0x00000000`) |
| **35** | `0x23` | `transport_mode` | `uint8_t` | 1 | N/A | Active transport: `1`=USB, `2`=UDP, `3`=BOTH | `3` (`0x03`) |
| **36 - 39** | `0x24 - 0x27` | `active_gateway_ip` | `uint32_t` | 4 | Little-Endian | Current ping target IPv4 address | `192.168.4.1` (`0x0104A8C0`)|
| **40** | `0x28` | `target_mode` | `uint8_t` | 1 | N/A | Target source: `0`=Auto GW, `1`=Manual | `0` (`0x00`) |
| **41 - 42** | `0x29 - 0x2A` | `crc16` | `uint16_t` | 2 | Little-Endian | CRC-16 covering bytes `0` to `40` | Calculated Checksum |

$$\text{Total Node Status Packet Length} = 43 \text{ bytes (Fixed)}$$

---

### 5.3 Detailed Field Semantics & Health Diagnostics

- **`heap_free`**: Queried via `esp_get_free_heap_size()`. Enables the macOS host to graph memory usage over multi-day soak tests and alert if memory leaks occur in the FreeRTOS heap.
- **`uptime_ms`**: Monotonically advancing millisecond timer. Allows detection of unintended brownouts or watchdog resets.
- **`wifi_rssi`**: Wi-Fi Received Signal Strength Indicator of the connected Access Point. When RSSI drops below $-80$ dBm, packet loss risk escalates, prompting UI warnings in the macOS app.
- **`actual_hz`**: The measured rate of CSI packets dispatched by the node over the last 1.0-second sliding epoch. If `actual_hz` diverges from `target_hz`, it indicates CPU starvation, Wi-Fi channel contention, or serial backpressure.
- **`dropped_frames`**: Cumulative count of CSI packets discarded by the transport queue due to buffer exhaustion. A rising count indicates that the host is not draining the USB/UDP pipe quickly enough.
- **`active_gateway_ip`**: Transmitted as a 32-bit Little-Endian integer. For IP address `192.168.4.1`, byte 36 is `192` (`0xC0`), byte 37 is `168` (`0xA8`), byte 38 is `4` (`0x04`), and byte 39 is `1` (`0x01`).
- **`target_mode`**: Flag indicating whether `active_gateway_ip` was determined dynamically via DHCP (`0 = AUTO_GATEWAY`) or explicitly set by host command (`1 = MANUAL_TARGET`).

---

## 6. Protocol State Machines, Handshakes & Error Recovery

### 6.1 State Machine Topologies

```mermaid
stateDiagram-v2
    [*] --> NODE_BOOT: Power On / Reset
    
    state NODE_BOOT {
        [*] --> HW_INIT: Init Clocks, UART, USB CDC
        HW_INIT --> WIFI_INIT: Start Wi-Fi STA Stack
    }

    NODE_BOOT --> STA_CONNECTING: Connect to SSID
    
    state STA_CONNECTING {
        [*] --> ASSOCIATING: 802.11 Association
        ASSOCIATING --> DHCP_DISCOVER: Request IP & Gateway
    }

    STA_CONNECTING --> ACTIVE_STREAMING: IP_EVENT_STA_GOT_IP
    
    state ACTIVE_STREAMING {
        [*] --> SYNC_TARGET: Set Target IP from GW
        SYNC_TARGET --> PING_LOOP: Start Ping Trigger Task
        PING_LOOP --> CSI_EXTRACT: RF Rx Callback Triggered
        CSI_EXTRACT --> DISPATCH: Route to Serial / UDP
        DISPATCH --> PING_LOOP: Wait next interval
    }

    ACTIVE_STREAMING --> STA_CONNECTING: WIFI_EVENT_STA_DISCONNECTED
    ACTIVE_STREAMING --> TRANSPORT_CONFIG: Receive SET_TRANSPORT
    TRANSPORT_CONFIG --> ACTIVE_STREAMING: Mode Switched (Atomic)

    ACTIVE_STREAMING --> NODE_REBOOT: Receive REBOOT (0xDEADBEEF)
    NODE_REBOOT --> [*]: esp_restart()
```

---

### 6.2 Host-Side Receiver State Machine

```mermaid
stateDiagram-v2
    [*] --> PORT_CLOSED: Application Launch
    PORT_CLOSED --> PORT_OPEN: Open Serial Port / Bind UDP Socket
    
    state PORT_OPEN {
        [*] --> HUNT_DELIM: Scan Stream for 0x00 Delimiter
        HUNT_DELIM --> BUFFER_COBS: Accumulate Encoded Bytes
        BUFFER_COBS --> DECODE_COBS: Encounter Trailing 0x00 Delimiter
        DECODE_COBS --> VERIFY_CRC: Decode Bytes & Extract Packet
        VERIFY_CRC --> DISPATCH_FRAME: CRC Valid
        VERIFY_CRC --> HUNT_DELIM: CRC Mismatch (Drop & Log)
        DISPATCH_FRAME --> HUNT_DELIM: Frame Ingested into DSP Pipeline
    }

    PORT_OPEN --> PORT_CLOSED: Device Unplugged / Network Down
```

---

### 6.3 Protocol Sequence Diagrams

#### 6.3.1 Cold Boot, DHCP Resolution & CSI Ingestion Start
```mermaid
sequenceDiagram
    autonumber
    participant ESP as ESP32-C6 Node
    participant AP as iPhone Hotspot (Gateway 172.20.10.1)
    participant MAC as macOS SwiftUI App

    Note over ESP: Boot & Init Drivers
    ESP->>AP: Wi-Fi Association & 4-Way Handshake
    AP-->>ESP: Association Complete
    ESP->>AP: DHCP Request
    AP-->>ESP: DHCP ACK (IP: 172.20.10.3, GW: 172.20.10.1)
    Note over ESP: IP_EVENT_STA_GOT_IP -> Set Target = 172.20.10.1

    ESP->>MAC: NODE_STATUS (Seq=1, Uptime=2500ms, Target=172.20.10.1, Mode=0)
    Note over MAC: Host detects online node & validates parameters

    loop Active CSI Probing (20 Hz)
        ESP->>AP: ICMP Echo Probe (ID 0xC510)
        AP-->>ESP: 802.11 ACK / Response
        Note over ESP: CSI Extracted via Hardware PHY
        ESP->>MAC: CSI_DATA (Seq=1001, Subcarriers=64, RSSI=-54dBm)
    end
```

#### 6.3.2 Transport Hot-Switching Transaction (USB -> BOTH -> UDP)
```mermaid
sequenceDiagram
    autonumber
    participant MAC as macOS SwiftUI Host
    participant ESP as ESP32-C6 Dispatcher

    Note over MAC,ESP: Current Mode: 0x01 (USB Serial Only)
    MAC->>ESP: COMMAND (Seq=201, ID=0x02 SET_TRANSPORT, Payload=0x03 BOTH)
    Note over ESP: Validate CRC16 & Payload
    Note over ESP: Atomic Update: transport_mode = TRANSPORT_BOTH
    ESP-->>MAC: COMMAND_ACK (Seq=201, ID=0x02, Status=0x00 SUCCESS)
    
    par Dual Stream Transmission
        ESP->>MAC: CSI_DATA over USB Serial (COBS Framed)
    and
        ESP->>MAC: CSI_DATA over Wi-Fi UDP (Raw Datagram)
    end

    Note over MAC: Evaluate Wi-Fi UDP stability, then switch to UDP only
    MAC->>ESP: COMMAND (Seq=202, ID=0x02 SET_TRANSPORT, Payload=0x02 UDP)
    Note over ESP: Atomic Update: transport_mode = TRANSPORT_UDP
    ESP-->>MAC: COMMAND_ACK (Seq=202, ID=0x02, Status=0x00 SUCCESS)
    ESP->>MAC: CSI_DATA over Wi-Fi UDP Only
```

#### 6.3.3 Control Command Handshake, CRC NACK & 3.0s Timeout
```mermaid
sequenceDiagram
    autonumber
    participant MAC as macOS SwiftUI Host
    participant ESP as ESP32-C6 Node

    MAC->>ESP: COMMAND (Seq=301, ID=0x01 SET_RATE, Payload=50 Hz)
    Note over ESP: Case A: CRC mismatch detected
    ESP-->>MAC: COMMAND_ACK (Seq=301, ID=0x01, Status=STATUS_ERR_CRC)

    Note over MAC: Case B: Host starts 3.0s CommandDispatcher ACK timer
    Note over MAC: Timer expires without ACK -> Throws CommandDispatcherError.timeout
    Note over MAC: Operator / UI displays transient error (auto-clears in 5s)
    MAC->>ESP: COMMAND (Seq=302, ID=0x01 SET_RATE, Payload=50 Hz)
    Note over ESP: CRC16 Valid -> Updates rate and saves to NVS
    ESP-->>MAC: COMMAND_ACK (Seq=302, ID=0x01, Status=0x00 SUCCESS)
    Note over MAC: ACK received on originating transport -> Clears pending banner
```

#### 6.3.4 Dynamic Gateway Update on Wi-Fi Disconnect / AP Reconnect
```mermaid
sequenceDiagram
    autonumber
    participant ESP as ESP32-C6 Node
    participant AP1 as AP 1 (Old: 192.168.1.1)
    participant AP2 as AP 2 (iPhone Hotspot: 172.20.10.1)
    participant MAC as macOS SwiftUI Host

    Note over ESP,AP1: Pinging AP 1 Gateway at 192.168.1.1
    AP1-xESP: Signal Lost (WIFI_EVENT_STA_DISCONNECTED)
    Note over ESP: Suspend Ping Engine
    ESP->>MAC: NODE_STATUS (wifi_rssi=-128, actual_hz=0)

    ESP->>AP2: Scan & Reconnect to AP 2
    AP2-->>ESP: DHCP ACK (GW: 172.20.10.1)
    Note over ESP: IP_EVENT_STA_GOT_IP -> Auto-update Target to 172.20.10.1
    Note over ESP: Resume Ping Engine targeting 172.20.10.1
    ESP->>MAC: NODE_STATUS (Target=172.20.10.1, TargetMode=0, actual_hz=20)
```

#### 6.3.5 Framing & CRC Error Recovery Flow
```mermaid
sequenceDiagram
    autonumber
    participant UART as USB Serial Physical Stream
    participant PARSER as Host Stream Parser
    participant DSP as Host DSP Engine

    UART->>PARSER: Byte stream: [0x34, 0x89, 0x00] (Junk from connect)
    Note over PARSER: Delimiter 0x00 hit -> Decode chunk -> Length/Magic invalid -> Discard
    
    UART->>PARSER: Byte stream: [0x00] <Valid COBS Data> [0x00]
    Note over PARSER: Extract COBS block between 0x00 delimiters
    PARSER->>PARSER: COBS Decode -> Yields Raw Packet
    PARSER->>PARSER: Check Magic: 0xC511 (Match)
    PARSER->>PARSER: Compute CRC16 over bytes [0..149]
    PARSER->>PARSER: Compare against received CRC16 (bytes [150..151])
    PARSER->>DSP: CRC Matches! Ingest CSI Matrix into Tier 1 DSP pipeline
```

---

### 6.4 Fault Tolerance & Error Handling Matrix

| Fault Condition | Detection Mechanism | Firmware Response | Host Recovery Action |
| :--- | :--- | :--- | :--- |
| **Stream Desynchronization** | Non-zero byte received while in `WAIT_DELIMITER` | Drops bytes until next `0x00` delimiter byte | Flushes circular buffer, resets COBS decoder state |
| **CRC Mismatch** | `crc16_ccitt_false(buf, len) != rx_crc` | Sends `STATUS_ERR_CRC` ACK (cmds) or discards frame | Drops frame, increments `crcErrors`, and surfaces error |
| **Transport Queue Overflow** | FreeRTOS queue full on serial or UDP dispatch | Discards oldest frame, increments `dropped_frames` | Detects `CSI_DATA` `sequence_number` gaps, updates loss % |
| **Command Timeout** | No `COMMAND_ACK` received within 3.0 s | N/A (Firmware processes when received) | Cleans up pending continuation and throws `timeout` error |
| **Wi-Fi Link Loss** | `WIFI_EVENT_STA_DISCONNECTED` event | Halts ping engine, attempts background auto-reconnect | Status telemetry reflects `actual_hz = 0`, shows disconnected banner |
| **Subcarrier Count Mismatch** | `num_subcarriers` unexpected for current mode | N/A (Firmware packages actual hardware buffer) | Dynamically resizes DSP matrix buffer to prevent segfault |

---

## 7. Golden Packet Test Vectors & Verification Suite

This section provides bit-accurate test vectors verified through independent reference implementations. All hex representations are lowercase byte sequences as they appear on the physical wire.

### 7.1 Test Vector 1: Compact CSI Data Frame ($N=4$ Subcarriers)
- **Description**: Verification vector for initial decoder unit tests.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x01` (CSI), Ver=`0x01`, Seq=`1001`, Time=`50,000,000` µs, RSSI=`-60` dBm, Channel=`6`, Rate=`20` Hz, Subcarriers=$N=4$.
- **I/Q Subcarriers**: `(10, -5)`, `(12, -4)`, `(11, -6)`, `(9, -3)`
- **Raw Packet Length**: 32 bytes (22 header + 8 I/Q + 2 CRC)
- **Calculated CRC-16**: `0xE0F2` (Transmitted Little-Endian: `f2 e0`)
- **Raw Hex Dump**:
  ```
  c5110101e903000080f0fa0200000000c406140004000afb0cfc0bfa09fdf2e0
  ```
- **COBS Encoded Frame (with 0x00 delimiters for USB Serial)**:
  ```
  0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000
  ```

---

### 7.2 Test Vector 2: Full CSI Data Frame ($N=64$ Subcarriers HT20)
- **Description**: Standard production CSI payload for 20 MHz Wi-Fi 6 / 802.11n.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x01`, Ver=`0x01`, Seq=`2000`, Time=`100,000,000` µs, RSSI=`-48` dBm, Channel=`1`, Rate=`20` Hz, Subcarriers=$N=64$.
- **Raw Packet Length**: 152 bytes (22 header + 128 I/Q + 2 CRC)
- **Calculated CRC-16**: `0x1501` (Transmitted Little-Endian: `01 15`)
- **Raw Hex Dump**:
  ```
  c5110101d007000000e1f50500000000d00114004000c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02000002fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec20115
  ```
- **COBS Encoded Frame (with 0x00 delimiters for USB Serial)**:
  ```
  0007c5110101d007010104e1f50501010104d00114024041c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02014102fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec2011500
  ```

---

### 7.3 Test Vector 3: Command `SET_RATE` (50 Hz)
- **Description**: Sets CSI trigger rate to 50 Hz.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x02` (CMD), Ver=`0x01`, Seq=`101`, CmdID=`0x01` (`SET_RATE`), PayloadLen=`2`, Payload=`0x0032` (50 Hz).
- **Raw Packet Length**: 15 bytes
- **Calculated CRC-16**: `0xD746` (Transmitted Little-Endian: `46 d7`)
- **Raw Hex Dump**:
  ```
  c511020165000000010200320046d7
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c511020165010103010202320346d700
  ```

---

### 7.4 Test Vector 4: Command `SET_TRANSPORT` (BOTH Concurrent)
- **Description**: Switches transport mode to BOTH (USB + UDP).
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x02`, Ver=`0x01`, Seq=`102`, CmdID=`0x02`, PayloadLen=`1`, Payload=`0x03` (`TRANSPORT_BOTH`).
- **Raw Packet Length**: 14 bytes
- **Calculated CRC-16**: `0xA22C` (Transmitted Little-Endian: `2c a2`)
- **Raw Hex Dump**:
  ```
  c511020166000000020100032ca2
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c511020166010103020104032ca200
  ```

---

### 7.5 Test Vector 5: Command `SET_TARGET_IP` (Manual IP: 192.168.1.100)
- **Description**: Explicitly redirects CSI ping probes to `192.168.1.100`.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x02`, Ver=`0x01`, Seq=`103`, CmdID=`0x03`, PayloadLen=`4`, Payload=`192, 168, 1, 100` (`0x6401A8C0`).
- **Raw Packet Length**: 17 bytes
- **Calculated CRC-16**: `0x9008` (Transmitted Little-Endian: `08 90`)
- **Raw Hex Dump**:
  ```
  c511020167000000030400c0a801640890
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c511020167010103030407c0a80164089000
  ```

---

### 7.6 Test Vector 6: Command `SET_TARGET_IP` (Revert to Auto-Gateway: 0.0.0.0)
- **Description**: Resets target override and reverts node to dynamic DHCP gateway tracking.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x02`, Ver=`0x01`, Seq=`104`, CmdID=`0x03`, PayloadLen=`4`, Payload=`0, 0, 0, 0` (`0x00000000`).
- **Raw Packet Length**: 17 bytes
- **Calculated CRC-16**: `0xA3B1` (Transmitted Little-Endian: `b1 a3`)
- **Raw Hex Dump**:
  ```
  c51102016800000003040000000000b1a3
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c51102016801010303040101010103b1a300
  ```

---

### 7.7 Test Vector 7: Command `PING_STATUS`
- **Description**: Solicits an immediate `NODE_STATUS` telemetry packet.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x02`, Ver=`0x01`, Seq=`105`, CmdID=`0x04`, PayloadLen=`0`.
- **Raw Packet Length**: 13 bytes
- **Calculated CRC-16**: `0xAE0F` (Transmitted Little-Endian: `0f ae`)
- **Raw Hex Dump**:
  ```
  c5110201690000000400000fae
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c5110201690101020401030fae00
  ```

---

### 7.8 Test Vector 8: Command `REBOOT` (Keyed 0xDEADBEEF)
- **Description**: Reboots the ESP32-C6 sensor node.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x02`, Ver=`0x01`, Seq=`106`, CmdID=`0x05`, PayloadLen=`4`, Payload=`0xDEADBEEF` (`ef be ad de`).
- **Raw Packet Length**: 17 bytes
- **Calculated CRC-16**: `0x564C` (Transmitted Little-Endian: `4c 56`)
- **Raw Hex Dump**:
  ```
  c51102016a000000050400efbeadde4c56
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c51102016a010103050407efbeadde4c5600
  ```

---

### 7.9 Test Vector 9: Command ACK Packet (`SET_RATE` Success)
- **Description**: Node acknowledges successful execution of `SET_RATE` (Seq=101).
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x04` (ACK), Ver=`0x01`, Seq=`101`, CmdID=`0x01`, Status=`0x00` (`STATUS_SUCCESS`), RespLen=`0`.
- **Raw Packet Length**: 14 bytes
- **Calculated CRC-16**: `0x8569` (Transmitted Little-Endian: `69 85`)
- **Raw Hex Dump**:
  ```
  c511040165000000010000006985
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c51104016501010201010103698500
  ```

---

### 7.10 Test Vector 10: Node Status Telemetry Packet
- **Description**: Standard 1 Hz node heartbeat telemetry.
- **Fields**: Magic=`0xC5, 0x11`, Type=`0x03` (STATUS), Ver=`0x01`, Seq=`42`, Time=`12,345,678,000` µs, Heap=`184,320` B, Uptime=`12,345` ms, RSSI=`-55` dBm, Rate=`20` Hz, Drops=`0`, Transport=`3` (BOTH), TargetIP=`192.168.4.1`, TargetMode=`0` (AUTO).
- **Raw Packet Length**: 43 bytes
- **Calculated CRC-16**: `0x7EA1` (Transmitted Little-Endian: `a1 7e`)
- **Raw Hex Dump**:
  ```
  c51103012a000000b018dcdf0200000000d002003930000000000000c914000000000003c0a8040100a17e
  ```
- **COBS Encoded Frame (with 0x00 delimiters)**:
  ```
  0006c51103012a010106b018dcdf0201010103d002033930010101010103c914010101010603c0a8040103a17e00
  ```

---

## 8. Baseline v1.0.0 Reference Snippets

> **Note**: Sections 8.1–8.3 capture the minimal v1.0.0 reference layout (`0x01`–`0x04` packets, `0x01`–`0x05` commands). For the full production v1.1 implementation (including `0x05 LOG_MSG` and NVS commands `0x06`–`0x0A` documented in Section 9), see [`firmware/main/wire_protocol.h`](../firmware/main/wire_protocol.h) and [`macOS/CSIRadar/Protocol/`](../macOS/CSIRadar/Protocol/).

### 8.1 C Header: `wire_protocol.h` (v1.0.0 Baseline)

```c
/**
 * @file wire_protocol.h
 * @brief Wire Protocol Specification & Data Structures for ESP32-C6 CSI Radar
 */

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PROTOCOL_MAGIC_BYTE0       0xC5
#define PROTOCOL_MAGIC_BYTE1       0x11
#define PROTOCOL_MAGIC_U16         0x11C5
#define PROTOCOL_VERSION           0x01
#define PROTOCOL_FRAME_DELIMITER   0x00
#define PROTOCOL_DEFAULT_UDP_PORT  5005

/* Packet Type Identifiers */
typedef enum {
    PKT_TYPE_CSI_DATA    = 0x01,
    PKT_TYPE_COMMAND     = 0x02,
    PKT_TYPE_NODE_STATUS = 0x03,
    PKT_TYPE_COMMAND_ACK = 0x04
} packet_type_t;

/* Transport Modes */
typedef enum {
    TRANSPORT_USB  = 0x01,
    TRANSPORT_UDP  = 0x02,
    TRANSPORT_BOTH = 0x03
} transport_mode_t;

/* Target Resolution Modes */
typedef enum {
    TARGET_MODE_AUTO_GATEWAY = 0x00,
    TARGET_MODE_MANUAL       = 0x01
} target_mode_t;

/* Command Identifiers */
typedef enum {
    CMD_SET_RATE      = 0x01,
    CMD_SET_TRANSPORT = 0x02,
    CMD_SET_TARGET_IP = 0x03,
    CMD_PING_STATUS   = 0x04,
    CMD_REBOOT        = 0x05
} command_id_t;

/* Command Execution Status Codes */
typedef enum {
    STATUS_SUCCESS             = 0x00,
    STATUS_ERR_CRC             = 0x01,
    STATUS_ERR_UNKNOWN_CMD     = 0x02,
    STATUS_ERR_INVALID_PAYLOAD = 0x03,
    STATUS_ERR_NODE_BUSY       = 0x04,
    STATUS_ERR_EXEC_FAILED     = 0x05
} status_code_t;

#define REBOOT_SECURITY_KEY        0xDEADBEEF

#pragma pack(push, 1)

/**
 * @brief Fixed Header for CSI Data Packet (Type 0x01)
 * Followed immediately by: int8_t iq_data[num_subcarriers * 2]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x01 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Monotonic counter */
    uint64_t timestamp_us;      /* Microseconds from esp_timer_get_time() */
    int8_t   rssi;              /* RF RSSI in dBm */
    uint8_t  channel;           /* Wi-Fi Channel */
    uint16_t csi_rate_hz;       /* Current measured rate */
    uint16_t num_subcarriers;   /* Number of subcarriers N */
} csi_packet_header_t;

/**
 * @brief Command Packet Header (Type 0x02)
 * Followed immediately by: uint8_t payload[payload_length]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x02 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Command Transaction ID */
    uint8_t  command_id;        /* Command Identifier */
    uint16_t payload_length;    /* Payload Length L in bytes */
} command_packet_header_t;

/**
 * @brief Command Acknowledgment Packet (Type 0x04)
 * Followed immediately by: uint8_t response_data[response_len]; uint16_t crc16;
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x04 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Transaction ID matching command */
    uint8_t  command_id;        /* Echoed command ID */
    uint8_t  status_code;       /* Execution Status */
    uint16_t response_len;      /* Response Data Length M */
} ack_packet_header_t;

/**
 * @brief Node Status Telemetry Packet (Type 0x03) - Fixed 43 bytes
 */
typedef struct {
    uint8_t  magic[2];          /* 0xC5, 0x11 */
    uint8_t  packet_type;       /* 0x03 */
    uint8_t  version;           /* 0x01 */
    uint32_t sequence_number;   /* Telemetry sequence counter */
    uint64_t timestamp_us;      /* Microseconds timestamp */
    uint32_t heap_free;         /* Available heap in bytes */
    uint64_t uptime_ms;         /* Uptime in milliseconds */
    int8_t   wifi_rssi;         /* Connected AP RSSI */
    uint16_t actual_hz;         /* Measured CSI rate */
    uint32_t dropped_frames;    /* Dropped frame count */
    uint8_t  transport_mode;    /* 1=USB, 2=UDP, 3=BOTH */
    uint32_t active_gateway_ip; /* Target IP (Little-Endian) */
    uint8_t  target_mode;       /* 0=Auto Gateway, 1=Manual */
    uint16_t crc16;             /* CRC-16/CCITT-FALSE */
} node_status_packet_t;

#pragma pack(pop)

/* Function Prototypes */
uint16_t crc16_ccitt_false(const uint8_t *data, size_t length);
size_t   cobs_encode(const uint8_t *src, size_t src_len, uint8_t *dst);
size_t   cobs_decode(const uint8_t *src, size_t src_len, uint8_t *dst);

#ifdef __cplusplus
}
#endif
```

---

### 8.2 C Implementation: `wire_protocol.c` (ESP-IDF v5.x)

```c
/**
 * @file wire_protocol.c
 * @brief Wire Protocol Implementation for ESP32-C6 CSI Radar
 */

#include "wire_protocol.h"
#include <string.h>

static const uint16_t crc16_table[256] = {
    0x0000, 0x1021, 0x2042, 0x3063, 0x4084, 0x50A5, 0x60C6, 0x70E7,
    0x8108, 0x9129, 0xA14A, 0xB16B, 0xC18C, 0xD1AD, 0xE1CE, 0xF1EF,
    0x1231, 0x0210, 0x3273, 0x2252, 0x52B5, 0x4294, 0x72F7, 0x62D6,
    0x9339, 0x8318, 0xB37B, 0xA35A, 0xD3BD, 0xC39C, 0xF3FF, 0xE3DE,
    0x2462, 0x3443, 0x0420, 0x1401, 0x64E6, 0x74C7, 0x44A4, 0x5485,
    0xA56A, 0xB54B, 0x8528, 0x9509, 0xE5EE, 0xF5CF, 0xC5AC, 0xD58D,
    0x3653, 0x2672, 0x1611, 0x0630, 0x76D7, 0x66F6, 0x5695, 0x46B4,
    0xB75B, 0xA77A, 0x9719, 0x8738, 0xF7DF, 0xE7FE, 0xD79D, 0xC7BC,
    0x48C4, 0x58E5, 0x6886, 0x78A7, 0x0840, 0x1861, 0x2802, 0x3823,
    0xC9CC, 0xD9ED, 0xE98E, 0xF9AF, 0x8948, 0x9969, 0xA90A, 0xB92B,
    0x5AF5, 0x4AD4, 0x7AB7, 0x6A96, 0x1A71, 0x0A50, 0x3A33, 0x2A12,
    0xDBFD, 0xCBDC, 0xFBBF, 0xEB9E, 0x9B79, 0x8B58, 0xBB3B, 0xAB1A,
    0x6CA6, 0x7C87, 0x4CE4, 0x5CC5, 0x2C22, 0x3C03, 0x0C60, 0x1C41,
    0xEDAE, 0xFD8F, 0xCDEC, 0xDDCD, 0xAD2A, 0xBD0B, 0x8D68, 0x9D49,
    0x7E97, 0x6EB6, 0x5ED5, 0x4EF4, 0x3E13, 0x2E32, 0x1E51, 0x0E70,
    0xFF9F, 0xEFBE, 0xDFDD, 0xCFFC, 0xBF1B, 0xAF3A, 0x9F59, 0x8F78,
    0x9188, 0x81A9, 0xB1CA, 0xA1EB, 0xD10C, 0xC12D, 0xF14E, 0xE16F,
    0x1080, 0x00A1, 0x30C2, 0x20E3, 0x5004, 0x4025, 0x7046, 0x6067,
    0x83B9, 0x9398, 0xA3FB, 0xB3DA, 0xC33D, 0xD31C, 0xE37F, 0xF35E,
    0x02B1, 0x1290, 0x22F3, 0x32D2, 0x4235, 0x5214, 0x6277, 0x7256,
    0xB5EA, 0xA5CB, 0x95A8, 0x8589, 0xF56E, 0xE54F, 0xD52C, 0xC50D,
    0x34E2, 0x24C3, 0x14A0, 0x0481, 0x7466, 0x6447, 0x5424, 0x4405,
    0xA7DB, 0xB7FA, 0x8799, 0x97B8, 0xE75F, 0xF77E, 0xC71D, 0xD73C,
    0x26D3, 0x36F2, 0x0691, 0x16B0, 0x6657, 0x7676, 0x4615, 0x5634,
    0xD94C, 0xC96D, 0xF90E, 0xE92F, 0x99C8, 0x89E9, 0xB98A, 0xA9AB,
    0x5844, 0x4865, 0x7806, 0x6827, 0x18C0, 0x08E1, 0x3882, 0x28A3,
    0xCB7D, 0xDB5C, 0xEB3F, 0xFB1E, 0x8BF9, 0x9BD8, 0xABBB, 0xBB9A,
    0x4A75, 0x5A54, 0x6A37, 0x7A16, 0x0AF1, 0x1AD0, 0x2AB3, 0x3A92,
    0xFD2E, 0xED0F, 0xDD6C, 0xCD4D, 0xBDAA, 0xAD8B, 0x9DE8, 0x8DC9,
    0x7C26, 0x6C07, 0x5C64, 0x4C45, 0x3CA2, 0x2C83, 0x1CE0, 0x0CC1,
    0xEF1F, 0xFF3E, 0xCF5D, 0xDF7C, 0xAF9B, 0xBFBA, 0x8FD9, 0x9FF8,
    0x6E17, 0x7E36, 0x4E55, 0x5E74, 0x2E93, 0x3EB2, 0x0ED1, 0x1EF0
};

uint16_t crc16_ccitt_false(const uint8_t *data, size_t length) {
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < length; i++) {
        crc = (crc << 8) ^ crc16_table[((crc >> 8) ^ data[i]) & 0xFF];
    }
    return crc;
}

size_t cobs_encode(const uint8_t *src, size_t src_len, uint8_t *dst) {
    size_t read_index = 0;
    size_t write_index = 1;
    size_t code_index = 0;
    uint8_t code = 1;

    while (read_index < src_len) {
        if (src[read_index] == 0) {
            dst[code_index] = code;
            code = 1;
            code_index = write_index++;
            read_index++;
        } else {
            dst[write_index++] = src[read_index++];
            code++;
            if (code == 0xFF) {
                dst[code_index] = code;
                code = 1;
                code_index = write_index++;
            }
        }
    }
    dst[code_index] = code;
    return write_index;
}

size_t cobs_decode(const uint8_t *src, size_t src_len, uint8_t *dst) {
    if (src_len == 0) return 0;
    size_t read_index = 0;
    size_t write_index = 0;

    while (read_index < src_len) {
        uint8_t code = src[read_index++];
        if (code == 0) return 0; /* Invalid zero in stream */

        for (uint8_t i = 1; i < code; i++) {
            if (read_index >= src_len) return 0;
            dst[write_index++] = src[read_index++];
        }

        if (code < 0xFF && read_index < src_len) {
            dst[write_index++] = 0;
        }
    }
    return write_index;
}
```

---

### 8.3 Swift Implementation: `WireProtocol.swift` (macOS 14+ SwiftUI)

```swift
//
//  WireProtocol.swift
//  ESP32-C6 CSI Radar Host Pipeline
//  macOS 14+ Sonoma / Sequoia
//

import Foundation

public enum WireProtocol {
    public static let magicByte0: UInt8 = 0xC5
    public static let magicByte1: UInt8 = 0x11
    public static let version: UInt8 = 0x01
    public static let delimiter: UInt8 = 0x00
    public static let defaultUDPPort: UInt16 = 5005

    public enum PacketType: UInt8 {
        case csiData    = 0x01
        case command    = 0x02
        case nodeStatus = 0x03
        case commandAck = 0x04
    }

    public enum TransportMode: UInt8 {
        case usb  = 0x01
        case udp  = 0x02
        case both = 0x03
    }

    public enum CommandID: UInt8 {
        case setRate      = 0x01
        case setTransport = 0x02
        case setTargetIP  = 0x03
        case pingStatus   = 0x04
        case reboot       = 0x05
    }

    public enum StatusCode: UInt8 {
        case success             = 0x00
        case errCRC             = 0x01
        case errUnknownCmd     = 0x02
        case errInvalidPayload = 0x03
        case errNodeBusy       = 0x04
        case errExecFailed     = 0x05
    }
}

// MARK: - CRC-16/CCITT-FALSE
public extension WireProtocol {
    static func crc16CCITTFalse(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= (UInt16(byte) << 8)
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = ((crc << 1) ^ 0x1021) & 0xFFFF
                } else {
                    crc = (crc << 1) & 0xFFFF
                }
            }
        }
        return crc
    }
}

// MARK: - COBS Decoder
public extension WireProtocol {
    static func cobsDecode(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var decoded = Data()
        var readIndex = 0
        let count = data.count

        while readIndex < count {
            let code = data[readIndex]
            if code == 0 { return nil }
            readIndex += 1

            let copyCount = Int(code) - 1
            if readIndex + copyCount > count { return nil }
            if copyCount > 0 {
                decoded.append(data.subdata(in: readIndex..<(readIndex + copyCount)))
                readIndex += copyCount
            }

            if code < 0xFF && readIndex < count {
                decoded.append(0)
            }
        }
        return decoded
    }
}

// MARK: - Decoded Models
public struct CSIDataFrame {
    public let sequenceNumber: UInt32
    public let timestampUs: UInt64
    public let rssi: Int8
    public let channel: UInt8
    public let csiRateHz: UInt16
    public let numSubcarriers: UInt16
    public let iqData: [Int8]

    public var amplitudes: [Float] {
        var amps = [Float]()
        let n = Int(numSubcarriers)
        amps.reserveCapacity(n)
        for i in 0..<n {
            let I = Float(iqData[2 * i])
            let Q = Float(iqData[2 * i + 1])
            amps.append(sqrt(I * I + Q * Q))
        }
        return amps
    }

    public var phases: [Float] {
        var phs = [Float]()
        let n = Int(numSubcarriers)
        phs.reserveCapacity(n)
        for i in 0..<n {
            let I = Float(iqData[2 * i])
            let Q = Float(iqData[2 * i + 1])
            phs.append(atan2(Q, I))
        }
        return phs
    }
}

public struct NodeStatusTelemetry {
    public let sequenceNumber: UInt32
    public let timestampUs: UInt64
    public let heapFree: UInt32
    public let uptimeMs: UInt64
    public let wifiRSSI: Int8
    public let actualHz: UInt16
    public let droppedFrames: UInt32
    public let transportMode: WireProtocol.TransportMode
    public let activeGatewayIP: String
    public let isManualTarget: Bool
}

// MARK: - Stream & Datagram Parser
public final class WireProtocolParser {
    public var onCSIData: ((CSIDataFrame) -> Void)?
    public var onNodeStatus: ((NodeStatusTelemetry) -> Void)?
    public var onACK: ((UInt32, UInt8, WireProtocol.StatusCode) -> Void)?
    public var onError: ((String) -> Void)?

    private var rxBuffer = Data()

    public init() {}

    public func ingestSerialBytes(_ chunk: Data) {
        rxBuffer.append(chunk)

        while let delimIndex = rxBuffer.firstIndex(of: WireProtocol.delimiter) {
            let frameSlice = rxBuffer.subdata(in: 0..<delimIndex)
            rxBuffer.removeSubrange(0...delimIndex)

            guard !frameSlice.isEmpty else { continue }
            guard let rawPacket = WireProtocol.cobsDecode(frameSlice) else {
                onError?("COBS decode failed")
                continue
            }
            processRawPacket(rawPacket)
        }
    }

    public func ingestUDPPacket(_ datagram: Data) {
        processRawPacket(datagram)
    }

    private func processRawPacket(_ packet: Data) {
        guard packet.count >= 6 else {
            onError?("Packet too short: \(packet.count) bytes")
            return
        }

        guard packet[0] == WireProtocol.magicByte0 && packet[1] == WireProtocol.magicByte1 else {
            onError?("Invalid magic: \(packet[0]), \(packet[1])")
            return
        }

        let payloadLen = packet.count - 2
        let computedCRC = WireProtocol.crc16CCITTFalse(packet.subdata(in: 0..<payloadLen))
        let receivedCRC = packet.subdata(in: payloadLen..<packet.count).withUnsafeBytes {
            $0.load(as: UInt16.self)
        }

        guard computedCRC == receivedCRC else {
            onError?("CRC mismatch: computed=0x\(String(format: "%04X", computedCRC)), received=0x\(String(format: "%04X", receivedCRC))")
            return
        }

        guard let packetType = WireProtocol.PacketType(rawValue: packet[2]) else {
            onError?("Unknown packet type: \(packet[2])")
            return
        }

        switch packetType {
        case .csiData:
            parseCSIData(packet)
        case .nodeStatus:
            parseNodeStatus(packet)
        case .commandAck:
            parseCommandAck(packet)
        case .command:
            break
        }
    }

    private func parseCSIData(_ data: Data) {
        guard data.count >= 24 else { return }
        data.withUnsafeBytes { ptr in
            let seq = ptr.load(fromByteOffset: 4, as: UInt32.self)
            let ts = ptr.load(fromByteOffset: 8, as: UInt64.self)
            let rssi = ptr.load(fromByteOffset: 16, as: Int8.self)
            let ch = ptr.load(fromByteOffset: 17, as: UInt8.self)
            let rate = ptr.load(fromByteOffset: 18, as: UInt16.self)
            let n = ptr.load(fromByteOffset: 20, as: UInt16.self)

            let expectedLen = 24 + Int(n) * 2
            guard data.count == expectedLen else { return }

            var iq = [Int8]()
            iq.reserveCapacity(Int(n) * 2)
            let rawIQ = ptr.baseAddress!.advanced(by: 22).assumingMemoryBound(to: Int8.self)
            for i in 0..<(Int(n) * 2) {
                iq.append(rawIQ[i])
            }

            let frame = CSIDataFrame(sequenceNumber: seq, timestampUs: ts, rssi: rssi, channel: ch, csiRateHz: rate, numSubcarriers: n, iqData: iq)
            onCSIData?(frame)
        }
    }

    private func parseNodeStatus(_ data: Data) {
        guard data.count == 43 else { return }
        data.withUnsafeBytes { ptr in
            let seq = ptr.load(fromByteOffset: 4, as: UInt32.self)
            let ts = ptr.load(fromByteOffset: 8, as: UInt64.self)
            let heap = ptr.load(fromByteOffset: 16, as: UInt32.self)
            let uptime = ptr.load(fromByteOffset: 20, as: UInt64.self)
            let rssi = ptr.load(fromByteOffset: 28, as: Int8.self)
            let actualHz = ptr.load(fromByteOffset: 29, as: UInt16.self)
            let drops = ptr.load(fromByteOffset: 31, as: UInt32.self)
            let modeRaw = ptr.load(fromByteOffset: 35, as: UInt8.self)
            let ipRaw = ptr.load(fromByteOffset: 36, as: UInt32.self)
            let targetMode = ptr.load(fromByteOffset: 40, as: UInt8.self)

            let ipStr = "\(ipRaw & 0xFF).\((ipRaw >> 8) & 0xFF).\((ipRaw >> 16) & 0xFF).\((ipRaw >> 24) & 0xFF)"
            let mode = WireProtocol.TransportMode(rawValue: modeRaw) ?? .usb

            let status = NodeStatusTelemetry(sequenceNumber: seq, timestampUs: ts, heapFree: heap, uptimeMs: uptime, wifiRSSI: rssi, actualHz: actualHz, droppedFrames: drops, transportMode: mode, activeGatewayIP: ipStr, isManualTarget: targetMode == 1)
            onNodeStatus?(status)
        }
    }

    private func parseCommandAck(_ data: Data) {
        guard data.count >= 14 else { return }
        let seq = data.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self) }
        let cmdId = data[8]
        let statusRaw = data[9]
        let status = WireProtocol.StatusCode(rawValue: statusRaw) ?? .errExecFailed
        onACK?(seq, cmdId, status)
    }
}
```

---

## 9. Protocol v1.1 Extensions (`LOG_MSG` & Persistent NVS Runtime Configuration)

Production builds (`firmware/main/wire_protocol.h`, `firmware/main/cmd_handler.c`, `firmware/main/nvs_config.h`, `macOS/CSIRadar/Protocol/`) extend the baseline v1.0.0 protocol with binary diagnostic log forwarding, runtime NVS configuration commands, and originating-transport ACK guarantees.

### 9.1 Additional Protocol Behaviors & Defaults
- **Originating-Transport ACK Guarantee**: `cmd_handler_process_packet_from()` always transmits `COMMAND_ACK` (`0x04`) back over the **same interface** (`TRANSPORT_USB` or `TRANSPORT_UDP`) from which the command arrived. For `CMD_SET_TRANSPORT`, the ACK is flushed on the originating transport (followed by a 10 ms delay) *before* switching the atomic active TX mode.
- **ACK Timeout**: `CommandDispatcher` uses a `3.0 s` ACK timeout (`timeoutSeconds`) so high-rate 100 Hz CSI streaming does not trigger spurious command timeouts.
- **UDP Ports**: `PROTOCOL_DEFAULT_UDP_PORT` (`5005`) is bound by `transport_udp_init()` and the command listener (`cmd_rx_task`). Outgoing UDP destination IP and port are updated automatically from incoming UDP commands (`transport_udp_set_host()`). Meanwhile, the NVS record (`csi_nvs_config_t`) initializes `DEFAULT_UDP_PORT = 5555` (`CMD_SET_UDP_PORT` persists `udp_port` in NVS without rebinding the live listener).
- **USB-Serial-JTAG Atomic COBS Transmission**: Firmware wraps TX in a `16,384`-byte ring buffer protected by `s_uart_tx_mutex` and never writes half of a COBS frame.

### 9.2 Binary Log Message Packet Format (`Packet Type 0x05`, `LOG_MSG`)
Firmware redirects `ESP_LOG*` output via `binary_log_vprintf()` into non-blocking framed packets (`Log` TX drops cleanly if the UART mutex is contended by `CSI_DATA` so CSI timing is unaffected). Host sequence-gap counters track only `0x01` (`CSI_DATA`) and ignore `0x03`, `0x04`, and `0x05`.

| Byte Offset (Dec) | Field Name | Data Type | Size (Bytes) | Endianness | Description |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **0 - 1** | `magic` | `uint8_t[2]` | 2 | Little-Endian | `0xC5, 0x11` |
| **2** | `packet_type` | `uint8_t` | 1 | N/A | `0x05` (`PKT_TYPE_LOG_MSG`) |
| **3** | `version` | `uint8_t` | 1 | N/A | `0x01` |
| **4 - 7** | `sequence_number` | `uint32_t` | 4 | Little-Endian | Log message sequence counter |
| **8** | `level` | `uint8_t` | 1 | N/A | `0`=ERR, `1`=WARN, `2`=INFO, `3`=DEBUG |
| **9 - 12** | `uptime_ms` | `uint32_t` | 4 | Little-Endian | Node uptime in ms at log capture |
| **13 - 14** | `msg_len` | `uint16_t` | 2 | Little-Endian | Message UTF-8 length $K$ (max 160 bytes) |
| **15 to 14+K** | `message` | `char[K]` | $K$ | N/A | Stripped log text payload |
| **15+K to 16+K** | `crc16` | `uint16_t` | 2 | Little-Endian | CRC-16/CCITT-FALSE over bytes `0` to `14+K` |

$$\text{Total Header Length} = 15\text{ bytes} \qquad (\text{verified by } \texttt{\_Static\_assert(sizeof(log\_packet\_header\_t) == 15)})$$

### 9.3 NVS Persistent Configuration Commands (`0x06` – `0x0A`)

All settings persist in ESP-IDF NVS namespace `"csi_cfg"` and load before Wi-Fi/CSI/transport startup.

| Command ID | Command Name | Payload Length $L$ | Payload Format & Behavior |
| :--- | :--- | :--- | :--- |
| **`0x06`** | **`SET_WIFI`** | $2 + L_{\text{ssid}} + L_{\text{pass}}$ | `[uint8 ssid_len (<=32)] [utf8 ssid] [uint8 pass_len (<=64)] [utf8 pass]`. Saves to NVS, ACKs on originating transport, and calls `wifi_manager_reconfigure()`. |
| **`0x07`** | **`SET_UDP_PORT`** | 2 bytes | `uint16_t port` (LE, `port > 0`). Persists `udp_port` in NVS. |
| **`0x08`** | **`SET_CSI_FILTERS`** | 1 byte | `uint8_t bitmask`: bit0=`csi_lltf_en`, bit1=`csi_htltf_en`, bit2=`csi_stbc_htltf2_en`, bit3=`csi_ltf_merge_en`. Persists to NVS and invokes `csi_engine_reconfigure_filters()`. |
| **`0x09`** | **`GET_CONFIG`** | 0 bytes | Returns `COMMAND_ACK` (`0x04`) whose `response_data` is the `111`-byte packed `csi_nvs_config_t` struct. |
| **`0x0A`** | **`FACTORY_RESET`** | 0 bytes | Erases NVS namespace `"csi_cfg"`, restores defaults, sends `STATUS_SUCCESS` ACK, waits 100 ms, and executes `esp_restart()`. |

### 9.4 Packed NVS Config Record (`csi_nvs_config_t`, 111 Bytes Fixed)

Returned verbatim as `response_data` in `CMD_GET_CONFIG` (`0x09`) ACK frames:

| Offset (Dec) | Field Name | Data Type | Size (Bytes) | Description / Default |
| :--- | :--- | :--- | :--- | :--- |
| **0 - 32** | `wifi_ssid` | `char[33]` | 33 | Null-terminated SSID (max 32 chars) |
| **33 - 97** | `wifi_pass` | `char[65]` | 65 | Null-terminated password (max 64 chars) |
| **98 - 99** | `sample_rate_hz` | `uint16_t` (LE) | 2 | Configured sample rate (`1–100 Hz`, default `20`) |
| **100 - 103** | `probe_ip` | `uint32_t` (LE) | 4 | Configured IPv4 probe IP (`0x00000000` = Auto DHCP GW) |
| **104** | `transport_mode` | `uint8_t` | 1 | `1`=USB, `2`=UDP, `3`=BOTH (default `1`) |
| **105 - 106** | `udp_port` | `uint16_t` (LE) | 2 | Configured UDP port (default `5555`) |
| **107** | `csi_lltf_en` | `uint8_t` | 1 | Legacy L-LTF CSI filter enable (`0` or `1`) |
| **108** | `csi_htltf_en` | `uint8_t` | 1 | HT-LTF CSI filter enable (`0` or `1`) |
| **109** | `csi_stbc_htltf2_en` | `uint8_t` | 1 | STBC HT-LTF2 / HE-STBC filter enable (`0` or `1`) |
| **110** | `csi_ltf_merge_en` | `uint8_t` | 1 | LTF merge / force-LLTF enable (`0` or `1`) |

