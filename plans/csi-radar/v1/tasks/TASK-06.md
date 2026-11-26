# TASK-06: System Dashboard, Controls & Node Status Telemetry Panel

## Task Information
- **Task ID**: `TASK-06`
- **Title**: System Dashboard, Controls & Node Status Telemetry Panel
- **Phase**: Phase 3 (SwiftUI Radar & Dashboard UI)
- **Status**: Ready for Implementation

---

## Problem / Objective

The operator requires a single, cohesive control and telemetry command center that combines real-time sensing visualizations with low-latency device control and diagnostic health telemetry.

This task implements the comprehensive system dashboard in macOS SwiftUI:
1. **Master Application Shell (`CSIRadarApp.swift`)**: Configures the macOS window scene, title bar accessories, transport auto-connect lifecycles, and top-level dependency container.
2. **Unified System Dashboard (`DashboardView.swift`)**: A responsive multi-column macOS layout seamlessly embedding the radar sweep canvas, subcarrier spectrum, variance history, breathing oscilloscope, control panel, and telemetry monitor.
3. **Interactive Control Panel (`ControlPanelView.swift`)**:
   - **Sampling Rate Control**: Instant toggles for **Normal (20 Hz)** and **Max Performance (100 Hz)**, plus an interactive slider (1–100 Hz) dispatching `SET_RATE` commands.
   - **Transport Hot-Switching**: Segmented picker for **USB Serial**, **Wi-Fi UDP**, and **BOTH** concurrent dispatching `SET_TRANSPORT` commands.
   - **Target IP & Auto-Gateway Management**: Text input for static IPv4 targeting, "Apply Static Target" button, and a one-click **"Revert to Auto-Gateway"** button dispatching `SET_TARGET_IP` with `0.0.0.0`.
   - **Calibration Trigger**: "Calibrate Empty Room" button initiating 200-frame baseline acquisition in `AutoCalibrator`.
   - **Node Reboot**: Protected action button dispatching `REBOOT` with `0xDEADBEEF` confirmation alert.
4. **Node Status Telemetry Panel (`NodeStatusView.swift`)**:
   - Live metric cards displaying:
     - **AP Wi-Fi RSSI**: Real-time signal strength (dBm) with dynamic RF health indicator.
     - **CSI Sampling Rate**: Live measured Hz compared against target rate.
     - **Packet Loss & Drops**: Ingested frames, sequence gaps, and node dropped-frames count.
     - **Active Transport**: Badge showing current active mode (`USB`, `UDP`, or `BOTH`).
     - **Active Gateway IP**: Displays current probe destination IP (e.g. `172.20.10.1` on iPhone Hotspot).
     - **Gateway Mode**: Distinct visual badge indicating `AUTO (DHCP ip_info.gw)` vs `MANUAL OVERRIDE`.
     - **Node Uptime & Free Heap**: Running timer (DD:HH:MM:SS) and internal memory gauge.
5. **Dashboard View Model (`DashboardViewModel.swift`)**: Centralizes application state, commands dispatching, telemetry synchronization, and alert handling.

---

## File Ownership

This task exclusively owns the following 5 files. No other task in Phase 3 or any other phase may modify these files:
- [macOS/CSIRadar/Views/DashboardView.swift](../../../../macOS/CSIRadar/Views/DashboardView.swift)
- [macOS/CSIRadar/Views/ControlPanelView.swift](../../../../macOS/CSIRadar/Views/ControlPanelView.swift)
- [macOS/CSIRadar/Views/NodeStatusView.swift](../../../../macOS/CSIRadar/Views/NodeStatusView.swift)
- [macOS/CSIRadar/ViewModels/DashboardViewModel.swift](../../../../macOS/CSIRadar/ViewModels/DashboardViewModel.swift)
- [macOS/CSIRadar/App/CSIRadarApp.swift](../../../../macOS/CSIRadar/App/CSIRadarApp.swift)

---

## Technical Specifications & Architecture

### 1. Application Architecture & Entry Point (`CSIRadarApp.swift`)
- SwiftUI `App` protocol implementation.
- Initializes singleton `DashboardViewModel` injecting `TransportManager`, `WireProtocolParser`, and `CommandDispatcher`.
- Handles lifecycle events: connects serial port / binds UDP listener on `.active`, gracefully pauses on background.

### 2. Multi-Pane Dashboard Layout (`DashboardView.swift`)
- **Top Bar**: Connection status pill (Connected / Reconnecting / Offline), Active Transport pill, Quick Mute/Pause toggle.
- **Left Column**: Stylized Radar Sweep Canvas + Live Respiration Oscilloscope.
- **Center / Right Column**:
  - Live Subcarrier Spectrum & Baseline Envelope.
  - Subcarrier Variance Waterfall.
- **Bottom Shelf / Sidebar**:
  - Left: Interactive Device Control Panel.
  - Right: Node Status & RF Telemetry Grid.

### 3. Control Panel Implementation (`ControlPanelView.swift`)
- **Rate Controller**:
  ```swift
  // Rate Selector
  Picker("Rate", selection: $viewModel.selectedRate) {
      Text("Normal (20 Hz)").tag(20)
      Text("High (50 Hz)").tag(50)
      Text("Max Perf (100 Hz)").tag(100)
  }
  .pickerStyle(.segmented)
  .onChange(of: viewModel.selectedRate) { rate in
      Task { await viewModel.dispatchRate(rate) }
  }
  ```
- **Transport Selector**:
  - Hot-switch segmented picker toggling `.usb`, `.udp`, `.both`.
- **Target IP Override**:
  - Text field bound to IPv4 format validation.
  - "Apply" sends `SET_TARGET_IP` with entered IP.
  - "Reset to Auto" sends `SET_TARGET_IP` with `"0.0.0.0"`.
- **Calibrate Button**:
  - Progress indicator displaying calibration progress (0% to 100%).

### 4. Node Status Telemetry Grid (`NodeStatusView.swift`)
- Grid of 6 distinct metric cards:
  1. `RSSI Card`: e.g. `-54 dBm` (Color coded: Green > -65, Amber -65 to -80, Red < -80).
  2. `Sampling Rate Card`: e.g. `99.8 Hz / 100 Hz` (Color coded: Green within 5%, Red if stalled).
  3. `Link Quality Card`: Dropped frames counter + computed loss percentage (`0.00%`).
  4. `Active Target IP Card`: e.g. `172.20.10.1` with badge `[AUTO]` or `[MANUAL]`.
  5. `Node Uptime Card`: Formatted as `00:14:32`.
  6. `Node Memory Card`: Available heap e.g. `184.3 KB`.

---

## Acceptance Criteria

1. **Dashboard Assembly & Responsive Sizing**:
   - `DashboardView` renders all subviews without clipped content or layout errors across macOS window sizes from 1200x800 to 4K displays.
2. **Rate Switching Dispatch**:
   - Clicking "Max Performance (100 Hz)" calls `commandDispatcher.setRate(targetHz: 100)` and reflects the requested rate in the UI pending ACK.
3. **Transport Hot-Switching**:
   - Toggling transport to "BOTH" dispatches `commandDispatcher.setTransport(mode: .both)` and updates UI status indicator upon ACK receipt.
4. **Dynamic Gateway Revert**:
   - Clicking "Revert to Auto-Gateway" dispatches `setTargetIP("0.0.0.0")`.
   - On subsequent `NodeStatusTelemetry` receipt with `target_mode == 0`, UI displays `[AUTO]` badge and shows the DHCP gateway address.
5. **Node Status Live Metric Binding**:
   - Ingesting a `NODE_STATUS` telemetry packet updates RSSI, actual Hz, dropped frames, target IP, and uptime on the UI cards within 50 ms.
6. **Calibration Progress UI**:
   - Clicking "Calibrate Empty Room" triggers baseline gathering in `AutoCalibrator`, shows active progress bar, and disables detection state transitions until complete.
7. **Reboot Confirmation**:
   - Clicking "Reboot Node" presents a safety confirmation alert. Upon user confirmation, dispatches `rebootNode()` containing `0xDEADBEEF`.

---

## Test Plan & Verification Criteria

### Step 1: SwiftUI Dashboard View Model Tests
Run unit tests for view model state management:
```bash
swift test --filter DashboardViewModelTests
```
*Verification Criteria*: Verified rate changes, transport hot-switches, target IP updates, and telemetry bindings.

### Step 2: UI Interaction & Command Dispatch Test
Simulate user actions in test harness:
1. Tap "Max Performance 100 Hz" -> Verify `SET_RATE (100)` dispatched.
2. Tap "Revert to Auto-Gateway" -> Verify `SET_TARGET_IP (0.0.0.0)` dispatched.
3. Feed simulated `NODE_STATUS` with `uptimeMs = 7200000` -> Verify display reads `02:00:00`.

### Step 3: Visual Verification of Metric Cards
Launch macOS app:
- Verify all 6 telemetry cards render with appropriate contrast and theme styling.
- Verify warning colors appear when RSSI drops below $-80$ dBm or dropped frames increase.
