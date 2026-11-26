# TASK-01: ESP32-C6 Wi-Fi Station, Dynamic Gateway, Ping CSI Trigger & Dual Transport Transmit

## Task Information
- **Task ID**: `TASK-01`
- **Title**: ESP32-C6 Wi-Fi Station, Dynamic Gateway (`ip_info.gw`), Ping CSI Trigger & Dual Transport Transmit
- **Phase**: Phase 1 (ESP32-C6 Edge Firmware)
- **Status**: Ready for Implementation

---

## Problem / Objective

The ESP32-C6 must establish a reliable 802.11 connection with an Access Point (specifically an iPhone Personal Hotspot or standard Wi-Fi router), dynamically determine the active gateway IPv4 address from DHCP without manual configuration, and generate high-cadence bidirectional RF packet traffic (20 Hz default, up to 100 Hz max performance) to trigger physical 802.11 ACKs from which Channel State Information (CSI) can be extracted.

Furthermore, this task provides the physical packet egress layer for the edge node:
1. **USB Serial Transport**: Framing raw binary packets using Consistent Overhead Byte Stuffing (COBS) delimited by `0x00` bytes over USB-Serial-JTAG (CDC-ACM) or UART at 921,600 baud.
2. **Wi-Fi UDP Transport**: Transmitting raw unframed binary datagrams over IPv4 UDP to host port 5005.
3. **Dual Transport Transmit Dispatcher**: Atomic hot-switching between `0x01` (USB), `0x02` (UDP), and `0x03` (BOTH concurrent) without connection teardown or packet corruption.

---

## File Ownership

This task exclusively owns the following 8 files. No other task in Phase 1 or any subsequent phase may modify these files:
- [firmware/main/wifi_manager.h](../../../../firmware/main/wifi_manager.h)
- [firmware/main/wifi_manager.c](../../../../firmware/main/wifi_manager.c)
- [firmware/main/ping_trigger.h](../../../../firmware/main/ping_trigger.h)
- [firmware/main/ping_trigger.c](../../../../firmware/main/ping_trigger.c)
- [firmware/main/transport_udp.h](../../../../firmware/main/transport_udp.h)
- [firmware/main/transport_udp.c](../../../../firmware/main/transport_udp.c)
- [firmware/main/transport_uart.h](../../../../firmware/main/transport_uart.h)
- [firmware/main/transport_uart.c](../../../../firmware/main/transport_uart.c)

---

## Technical Specifications & Architecture

### 1. Wi-Fi Manager & Dynamic Gateway Resolution
- Configures ESP-IDF Wi-Fi subsystem in station mode (`WIFI_MODE_STA`) with WPA2/WPA3-Personal authentication.
- Hooks into `ESP_EVENT_ANY_BASE` on the default system event loop:
  - On `IP_EVENT_STA_GOT_IP`: Extracts `ip_event_got_ip_t::ip_info.gw.addr`. Stores the gateway in a thread-safe atomic variable `active_gateway_ip`. If manual override is inactive (`target_mode == 0`), signals the ping trigger engine to target this gateway.
  - On `WIFI_EVENT_STA_DISCONNECTED`: Suspends ping trigger engine, resets connection state, and attempts automatic reconnection with exponential backoff (1s to 16s).
  - On reconnect / DHCP renewal: Automatically re-evaluates `ip_info.gw` and updates ping trigger target if the AP subnet changed (e.g. iPhone Hotspot lease variation from `172.20.10.1` to a new IP).

### 2. Active Ping Trigger Engine
- Implemented as a dedicated FreeRTOS task pinned to CPU Core 0 or high-precision `esp_timer`.
- **Target Selection**:
  - Auto Mode (`target_mode = 0`): Target IP tracks `ip_info.gw`.
  - Manual Mode (`target_mode = 1`): Target IP set to host-configured static IPv4 address.
  - Reset to Auto: Setting target IP to `0.0.0.0` clears manual mode and restores `ip_info.gw`.
- **Rate Control**:
  - Configurable from 1 Hz to 100 Hz. Default is 20 Hz (50 ms period). Max performance is 100 Hz (10 ms period).
  - Uses `vTaskDelayUntil()` or microsecond hardware timer (`esp_timer_get_time()`) to maintain < 500 µs jitter.
- **Probe Construction**:
  - Transmits minimal ICMP Echo Requests (ping) or lightweight UDP dummy datagrams to the target IP, stimulating immediate 802.11 Layer-2 ACK generation from the gateway.

### 3. Dual Transport Drivers
- **UART / USB Serial (`transport_uart`)**:
  - Initializes UART / USB-Serial-JTAG driver at **921,600 baud**, 8 data bits, no parity, 1 stop bit (8N1).
  - Implements COBS encoder conforming to Section 2.3.1 of [WIRE_PROTOCOL.md](../../../../docs/WIRE_PROTOCOL.md).
  - Transmits framed bytes bracketed by `0x00`: `0x00 <COBS_ENCODED_DATA> 0x00`.
  - High-speed FreeRTOS stream buffer / ring buffer (minimum 8 KB) to prevent TX overrun at 100 Hz.
- **UDP Socket (`transport_udp`)**:
  - Initializes lwIP non-blocking UDP socket bound to local port 5005.
  - Transmits raw binary packets directly (no COBS encoding, raw `0xC5, 0x11` ... `CRC16`) to target host IPv4 at port 5005.
  - Sockets protected against network disconnects with error recovery.
- **Transport Mode Switcher**:
  - Thread-safe atomic transport mode flag: `0x01` (USB), `0x02` (UDP), `0x03` (BOTH).
  - Public dispatch function: `esp_err_t transport_dispatch(const uint8_t *data, size_t len)` routes packets to active channels.

---

## Acceptance Criteria

1. **Wi-Fi Association**: ESP32-C6 connects successfully to configured 2.4 GHz SSID/password within 5 seconds of boot.
2. **Dynamic Gateway Detection**: On receiving `IP_EVENT_STA_GOT_IP`, `ip_info.gw` is parsed and stored. Calling `wifi_manager_get_gateway_ip()` returns the exact gateway address (e.g. `172.20.10.1`).
3. **Gateway Re-Update**: Simulating an AP disconnect and reconnect with a different DHCP gateway updates the stored gateway address immediately without node restart.
4. **Target Mode Override & Revert**:
   - Calling `ping_trigger_set_target(0xC0A80164)` (192.168.1.100) sets manual mode (`target_mode = 1`) and changes probe target.
   - Calling `ping_trigger_set_target(0x00000000)` (0.0.0.0) clears manual mode (`target_mode = 0`) and reverts probe target to current `ip_info.gw`.
5. **Ping Trigger Cadence**:
   - At default 20 Hz, ping task fires every $50 \pm 1$ ms.
   - At 100 Hz, ping task fires every $10 \pm 0.5$ ms without CPU starvation or watchdog trip.
6. **COBS Framing Accuracy**:
   - Encoding test vector from [WIRE_PROTOCOL.md Section 7.1](../../../../docs/WIRE_PROTOCOL.md#L704) produces exact byte sequence:
     `0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000`
   - Zero `0x00` bytes exist inside the COBS payload.
7. **UDP Datagram Delivery**:
   - In UDP mode, packets received on host port 5005 match raw unencoded binary bytes starting with `0xC5, 0x11` and ending with Little-Endian CRC-16.
8. **Hot-Switching Non-Destructiveness**:
   - Calling `transport_set_mode(MODE_BOTH)` instantly replicates outgoing packets to both UART and UDP sockets without dropping connected Wi-Fi links or crashing FreeRTOS tasks.

---

## Test Plan & Verification Criteria

### Step 1: ESP-IDF Firmware Build & Header Validation
Run the ESP-IDF compilation check:
```bash
idf.py reconfigure
idf.py build
```
*Verification Criteria*: Zero compilation errors, zero warnings in owned headers and source files.

### Step 2: Dynamic Gateway Unit Test
Verify gateway detection and override logic via test harness or serial logs:
```bash
# Verify DHCP capture on boot
# Expected log:
# I (wifi_manager): Wi-Fi Connected. IP: 172.20.10.3, GW: 172.20.10.1
# I (ping_trigger): Active target set to Auto-Gateway: 172.20.10.1 (target_mode=0)
```

### Step 3: Trigger Rate & Jitter Verification
Run the firmware at 20 Hz and 100 Hz, logging timestamp deltas over 1000 consecutive frames:
```bash
# Configure 20 Hz
# Expected delta: 50,000 µs +/- 1,000 µs
# Configure 100 Hz
# Expected delta: 10,000 µs +/- 500 µs
```

### Step 4: COBS Framing & CRC Verification against Golden Vector
Feed Test Vector 1 (`c5110101e903000080f0fa0200000000c406140004000afb0cfc0bfa09fdf2e0`) through `transport_uart_encode_cobs()`:
*Verification Criteria*: Resulting buffer equals `0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000`.

### Step 5: Dual Transport Hot-Switch Validation
Execute sequential transport mode toggles:
1. Set `TRANSPORT_USB`: Verify packets received on serial port; verify UDP traffic is 0 pkts/s.
2. Set `TRANSPORT_BOTH`: Verify identical packets received simultaneously on serial and UDP port 5005.
3. Set `TRANSPORT_UDP`: Verify packets continue on UDP port 5005; verify serial output is silenced.
