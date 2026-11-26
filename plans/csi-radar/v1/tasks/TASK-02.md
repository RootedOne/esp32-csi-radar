# TASK-02: ESP32-C6 CSI Capture Engine, Command Parser & Telemetry Node Status

## Task Information
- **Task ID**: `TASK-02`
- **Title**: ESP32-C6 CSI Capture Engine, Command Parser (`SET_RATE`, `SET_TRANSPORT`, `SET_TARGET_IP`, `PING_STATUS`, `REBOOT`), & Telemetry Node Status
- **Phase**: Phase 1 (ESP32-C6 Edge Firmware)
- **Status**: Ready for Implementation

---

## Problem / Objective

This task implements the core CSI sensing engine, command ingestion state machine, and periodic telemetry system on the ESP32-C6 SoC.

Specifically:
1. **CSI Capture Engine**: Registers the baseband CSI callback (`esp_wifi_set_csi_rx_cb`), configures 802.11 CSI extraction filters, extracts signed 8-bit In-phase ($I$) and Quadrature ($Q$) subcarrier components, stamps them with hardware microsecond timestamps (`esp_timer_get_time()`), builds 152-byte CSI frames ($N=64$), and computes the CRC-16/CCITT-FALSE checksum.
2. **Command Parser**: Decodes incoming command frames (Packet Type `0x02`), validates CRC-16 checksums, executes state updates for `SET_RATE` (`0x01`), `SET_TRANSPORT` (`0x02`), `SET_TARGET_IP` (`0x03`), `PING_STATUS` (`0x04`), and `REBOOT` (`0x05`), and dispatches immediate `COMMAND_ACK` (Packet Type `0x04`) replies.
3. **Telemetry & Node Status**: Periodically (1.0 Hz) or on-demand (`PING_STATUS`) emits a 43-byte `NODE_STATUS` telemetry packet (Packet Type `0x03`) tracking free heap memory, uptime, AP RSSI, measured CSI sampling rate, buffer drops, active transport mode, target gateway IP, and target source mode.
4. **Application Orchestration**: Provides top-level system entry point `app_main.c` and project `CMakeLists.txt` configurations ensuring clean initialization, task priority assignment, and FreeRTOS synchronization.

---

## File Ownership

This task exclusively owns the following 9 files. No other task in Phase 1 or any subsequent phase may modify these files:
- [firmware/main/csi_engine.h](../../../../firmware/main/csi_engine.h)
- [firmware/main/csi_engine.c](../../../../firmware/main/csi_engine.c)
- [firmware/main/cmd_handler.h](../../../../firmware/main/cmd_handler.h)
- [firmware/main/cmd_handler.c](../../../../firmware/main/cmd_handler.c)
- [firmware/main/telemetry.h](../../../../firmware/main/telemetry.h)
- [firmware/main/telemetry.c](../../../../firmware/main/telemetry.c)
- [firmware/main/app_main.c](../../../../firmware/main/app_main.c)
- [firmware/CMakeLists.txt](../../../../firmware/CMakeLists.txt)
- [firmware/main/CMakeLists.txt](../../../../firmware/main/CMakeLists.txt)

---

## Technical Specifications & Architecture

### 1. CSI Capture Engine (`csi_engine`)
- Configures CSI acquisition via ESP-IDF:
  ```c
  wifi_csi_config_t csi_config = {
      .lltf_en = true,
      .htltf_en = true,
      .stbc_htltf2_en = true,
      .ltf_merge_en = true,
      .channel_filter_en = true,
      .manu_scale = false,
      .shift = false,
  };
  ESP_ERROR_CHECK(esp_wifi_set_csi_config(&csi_config));
  ESP_ERROR_CHECK(esp_wifi_set_csi_rx_cb(wifi_csi_rx_cb, NULL));
  ESP_ERROR_CHECK(esp_wifi_set_csi(true));
  ```
- **Packet Serialization**: Builds the 152-byte CSI frame conforming strictly to [WIRE_PROTOCOL.md Section 3](../../../../docs/WIRE_PROTOCOL.md#L335):
  - Magic: `0xC5, 0x11` (`0x11C5` Little-Endian)
  - Type: `0x01` (`CSI_DATA`), Version: `0x01`
  - Sequence: 32-bit atomic counter incrementing on each packet.
  - Timestamp: 64-bit microsecond counter from `esp_timer_get_time()`.
  - RSSI: Signed 8-bit from `wifi_csi_info_t::rx_ctrl.rssi`.
  - Channel: Operating primary channel from `wifi_csi_info_t::rx_ctrl.channel`.
  - Rate: Measured Hz computed over a 1-second rolling window.
  - Subcarriers: `num_subcarriers = 64`.
  - Payload: 128 bytes signed interleaved $[I_0, Q_0, \dots, I_{63}, Q_{63}]$.
  - CRC: 16-bit CRC-16/CCITT-FALSE calculated across bytes 0 to 149, serialized Little-Endian in bytes 150-151.
- Direct handoff to `transport_dispatch()` implemented in TASK-01.

### 2. Command Ingestion & Dispatcher (`cmd_handler`)
- Listens for incoming bytes arriving via UART ring buffer and UDP listener socket.
- Strips COBS (if Serial) and decodes Packet Type `0x02` (`COMMAND`) conforming to [WIRE_PROTOCOL.md Section 4](../../../../docs/WIRE_PROTOCOL.md#L400):
  - Validates Magic (`0xC5, 0x11`), Version (`0x01`), and CRC-16. If CRC fails, responds with `COMMAND_ACK` containing `STATUS_ERR_CRC` (`0x01`).
  - **`0x01` `SET_RATE`**: Validates $1 \le \text{target\_hz} \le 100$. Calls `ping_trigger_set_rate()`. Returns `STATUS_SUCCESS` (`0x00`).
  - **`0x02` `SET_TRANSPORT`**: Validates $\text{mode} \in \{1, 2, 3\}$. Calls `transport_set_mode()`. Returns `STATUS_SUCCESS` (`0x00`).
  - **`0x03` `SET_TARGET_IP`**: Reads 32-bit IPv4 address. If `0x00000000`, reverts to auto-gateway; otherwise, sets static target IP. Returns `STATUS_SUCCESS` (`0x00`).
  - **`0x04` `PING_STATUS`**: Solicits immediate `telemetry_emit_now()` call. Returns `STATUS_SUCCESS` (`0x00`).
  - **`0x05` `REBOOT`**: Validates safety key `reboot_key == 0xDEADBEEF`. If valid, transmits ACK with `STATUS_SUCCESS`, delays 100 ms for packet flush, and executes `esp_restart()`. If key mismatch, returns `STATUS_ERR_EXEC_FAILED` (`0x05`).

### 3. Telemetry Engine (`telemetry`)
- Dedicated FreeRTOS background task emitting `NODE_STATUS` (Packet Type `0x03`) at a 1.0 Hz cadence:
  - Byte length: Exactly 43 bytes packed.
  - Magic: `0xC5, 0x11`, Type: `0x03`, Version: `0x01`.
  - Sequence: 32-bit telemetry sequence counter.
  - Heap: Free heap from `esp_get_free_heap_size()`.
  - Uptime: Elapsed milliseconds from `esp_timer_get_time() / 1000`.
  - RSSI: Current AP RSSI from `esp_wifi_sta_get_ap_info()`.
  - Rate: Measured sampling rate in Hz.
  - Drops: Cumulative dropped CSI frame counter from transport queue.
  - Transport Mode: Current mode (`1`=USB, `2`=UDP, `3`=BOTH).
  - Target IP: Active target IPv4 address (Little-Endian).
  - Target Mode: `0` (AUTO from `ip_info.gw`) or `1` (MANUAL override).
  - CRC: CRC-16/CCITT-FALSE covering bytes 0 to 40.

### 4. Top-Level Integration (`app_main.c`)
- Coordinates startup sequence:
  1. `nvs_flash_init()`
  2. `transport_uart_init()` & `transport_udp_init()`
  3. `cmd_handler_init()`
  4. `wifi_manager_init()`
  5. `ping_trigger_init()`
  6. `csi_engine_init()`
  7. `telemetry_init()`

---

## Acceptance Criteria

1. **CSI Frame Structure & Bit-Accuracy**:
   - Outgoing CSI frames are strictly 152 bytes for $N=64$.
   - CRC-16 calculated matches [WIRE_PROTOCOL.md Section 7.2](../../../../docs/WIRE_PROTOCOL.md#L721) Golden Vector test packet.
2. **Command `SET_RATE` Execution**:
   - Ingesting Test Vector 3 (`c511020165000000010200320046d7`) sets rate to 50 Hz and replies with ACK Test Vector 9 (`c511040165000000010000006985`).
3. **Command `SET_TRANSPORT` Execution**:
   - Ingesting Test Vector 4 (`c511020166000000020100032ca2`) hot-switches transport to BOTH concurrent and replies with ACK containing matching sequence `102` and `STATUS_SUCCESS`.
4. **Command `SET_TARGET_IP` Execution**:
   - Ingesting Test Vector 5 (`c511020167000000030400c0a801640890`) updates active target to `192.168.1.100` and sets `target_mode = 1`.
   - Ingesting Test Vector 6 (`c51102016800000003040000000000b1a3`) reverts active target to `ip_info.gw` and sets `target_mode = 0`.
5. **Command `PING_STATUS` & Telemetry Verification**:
   - Ingesting Test Vector 7 (`c5110201690000000400000fae`) immediately emits a 43-byte `NODE_STATUS` frame.
   - Heartbeat telemetry emits automatically every $1000 \pm 20$ ms with accurate heap and uptime values.
6. **Command `REBOOT` Execution**:
   - Ingesting Test Vector 8 (`c51102016a000000050400efbeadde4c56`) returns ACK and triggers clean reboot via `esp_restart()`.
   - Ingesting `REBOOT` with incorrect key returns ACK with `STATUS_ERR_EXEC_FAILED` (`0x05`) and does not reboot.
7. **Zero Heap Leakage**:
   - During continuous 100 Hz CSI capture over 10 minutes, `heap_free` in `NODE_STATUS` remains stable ($\Delta \text{heap} = 0$).

---

## Test Plan & Verification Criteria

### Step 1: ESP-IDF Build Verification
```bash
idf.py reconfigure
idf.py build
```
*Verification Criteria*: Zero build errors. Binary sizes within ESP32-C6 flash limits (app binary < 1.5 MB, RAM usage < 250 KB).

### Step 2: Golden Packet CRC-16 Verification
Run unit tests checking CRC calculation against golden vectors:
```bash
# Verify polynomial 0x1021 init 0xFFFF on "123456789" returns 0x29B1
# Verify Test Vector 1 returns 0xE0F2
# Verify Test Vector 2 returns 0x1501
# Verify Test Vector 10 (Node Status) returns 0x7EA1
```

### Step 3: Command Ingestion Automated Suite
Send pre-computed hex byte streams via serial terminal and check responses:
```bash
# 1. Send SET_RATE (50 Hz): c511020165000000010200320046d7
# Expected ACK: c511040165000000010000006985

# 2. Send SET_TRANSPORT (BOTH): c511020166000000020100032ca2
# Expected ACK: status_code=0x00

# 3. Send SET_TARGET_IP (0.0.0.0): c51102016800000003040000000000b1a3
# Expected ACK: status_code=0x00, target_mode=0
```

### Step 4: 100 Hz CSI Ingestion & Telemetry Soak
Configure node to 100 Hz and monitor serial telemetry:
```bash
# Inspect actual_hz and dropped_frames in NODE_STATUS output
# Target: actual_hz = 99-100, dropped_frames = 0
```
