# TASK-05: Stylized Proximity/Activity Radar Sweep & Real-time Visualizations

## Task Information
- **Task ID**: `TASK-05`
- **Title**: Stylized Proximity/Activity Radar Sweep & Real-time Visualizations
- **Phase**: Phase 3 (SwiftUI Radar & Dashboard UI)
- **Status**: Ready for Implementation

---

## Problem / Objective

Raw RF channel numbers and metrics must be translated into an intuitive, hardware-accelerated user experience. 

This task implements the graphical visualization suite in macOS SwiftUI:
1. **Stylized Proximity / Activity Radar Sweep Canvas**: A circular PPI (Plan Position Indicator) radar display featuring an animated scanning beam, phosphorescent decay persistence, concentric range distance rings, angular azimuth markers, and dynamic radar activity blips whose intensity, radial distance, and angle represent spatial RF perturbations.
2. **Real-Time Subcarrier Amplitude Spectrum**: Visualizes the live frequency response across all 64 OFDM subcarriers, rendering real-time amplitude bars $|H_k|$, overlaid with calibrated baseline envelopes ($\mu_k \pm \sigma_k$) and noise floor thresholds.
3. **Variance History & Disturbance Graph**: A multi-channel scrolling waterfall or line plot rendering rolling subcarrier variance ($\text{Var}_k$) to clearly visualize motion onset, duration, and intensity over a 10–30 second window.
4. **Respiration & Micro-Motion Oscilloscope**: A continuous scrolling waveform rendering the bandpass-filtered (0.15–0.50 Hz) breathing wave, displaying detected inhalation/exhalation peaks, live Respiration Rate (RPM), and signal confidence indicators.
5. **Radar Sweep View Model**: Bridges the high-speed background DSP pipeline to the 60 FPS macOS UI thread, performing downsampling and interpolation using SwiftUI `TimelineView` or Metal graphics buffers to prevent main-thread stuttering.

---

## File Ownership

This task exclusively owns the following 5 files. No other task in Phase 3 or any other phase may modify these files:
- [macOS/CSIRadar/Views/RadarSweepView.swift](../../../../macOS/CSIRadar/Views/RadarSweepView.swift)
- [macOS/CSIRadar/Views/SubcarrierAmplitudeGraphView.swift](../../../../macOS/CSIRadar/Views/SubcarrierAmplitudeGraphView.swift)
- [macOS/CSIRadar/Views/VarianceHistoryGraphView.swift](../../../../macOS/CSIRadar/Views/VarianceHistoryGraphView.swift)
- [macOS/CSIRadar/Views/BreathingWaveformView.swift](../../../../macOS/CSIRadar/Views/BreathingWaveformView.swift)
- [macOS/CSIRadar/ViewModels/RadarSweepViewModel.swift](../../../../macOS/CSIRadar/ViewModels/RadarSweepViewModel.swift)

---

## Technical Specifications & Architecture

### 1. Stylized Radar Sweep Canvas (`RadarSweepView.swift`)
- **Visual Style**: Dark sci-fi radar aesthetic (deep navy/black `#0B0F19`, phosphor green `#00FF66` or cyan `#00E5FF`).
- **Radar Geometry**:
  - Concentric distance range rings (e.g. 1m, 2m, 3m, 4m calibrated reference scale).
  - Crosshairs and 30-degree radial azimuth guide lines.
- **Sweep Animation**:
  - Continuous 360-degree rotation at configurable sweep speed (e.g. 1 rev / 2.5s).
  - Angular gradient trail simulating CRT phosphor decay (exponential alpha decay over 120 degrees).
- **Target Blip Rendering**:
  - Blip coordinates derived from subcarrier cluster variance and estimated Doppler centroid.
  - Blip size and glow intensity mapped to normalized motion intensity $\text{Var}_{\text{norm}}$.
  - Blips persist with decay fade-out matching the beam sweep cycle.

### 2. Live Subcarrier Amplitude Graph (`SubcarrierAmplitudeGraphView.swift`)
- **Layout**: Horizontal axis indexed by subcarrier number ($-32 \dots +31$ or $0 \dots 63$). Vertical axis represents linear or dB amplitude ($0 \dots 100$).
- **Visual Elements**:
  - Vertical bars or continuous bezier curve displaying live $|H_k|$.
  - Semi-transparent shaded envelope displaying calibrated empty-room baseline $\mu_k \pm 2\sigma_k$.
  - Distinct color coding: Active data subcarriers in cyan, pilot subcarriers in amber, null/guard bands dimmed.

### 3. Variance History Graph (`VarianceHistoryGraphView.swift`)
- Scrolling time-series chart displaying composite motion variance over the last 15 seconds.
- Adjustable horizontal time window.
- Visual threshold line representing the `Threshold_motion` trigger boundary.
- Visual background tint shifts from dark cyan (empty) to soft amber (occupied) to vibrant red/orange (motion active).

### 4. Breathing Oscilloscope (`BreathingWaveformView.swift`)
- Scrolling waveform path rendering the filtered 0.15–0.50 Hz respiratory signal.
- Inhalation and exhalation peak markers denoted with glowing dots.
- Digital readout badge:
  - Big bold RPM counter: e.g. `"16.2 BPM"`.
  - Confidence bar: 0–100% green-to-cyan gradient meter.
  - Presence status badge: `"BREATHING DETECTED"`, `"STATIONARY OCCUPANT"`, or `"ROOM EMPTY"`.

### 5. View Model Synchronization (`RadarSweepViewModel.swift`)
- `@Observable` or `@ObservedObject` class publishing throttled state updates to SwiftUI views.
- Decouples high-rate incoming frames (up to 100 Hz) from the display refresh rate (60 Hz / 120 Hz ProMotion):
  - Ingests frames on background GCD queue.
  - Batches visual updates into 60 FPS display ticks.
  - Pre-computes normalized screen coordinates for all drawing paths to minimize canvas redraw overhead.

---

## Acceptance Criteria

1. **Radar Sweep Animation & Frame Rate**:
   - Radar sweep beam rotates continuously without frame hitching or hitching on macOS 14+; renders at steady 60 FPS on standard displays (and 120 FPS on ProMotion MacBooks).
2. **Phosphor Persistence Decay**:
   - Canvas correctly shades decaying phosphor trail behind the beam.
   - Blips fade smoothly from full opacity (1.0) to zero (0.0) over the configured sweep period.
3. **Subcarrier Graph Accuracy & Real-time Update**:
   - Graph updates live with incoming CSI frames at rates from 20 Hz to 100 Hz.
   - Baseline envelope matches values emitted by `AutoCalibrator`.
4. **Motion State Reflection**:
   - When `PresenceDetector` enters `.motionActive`, radar canvas and variance graph visibly reflect the disturbance within 1 display frame (< 16 ms).
5. **Breathing Waveform Display**:
   - Displays smooth sinusoidal wave when synthetic breathing is injected.
   - Displays accurate numeric RPM and high confidence badge when respiratory oscillations are stable.
6. **Zero Main-Thread Freezing**:
   - Main thread latency remains < 8 ms even when processing 100 Hz incoming CSI streams.

---

## Test Plan & Verification Criteria

### Step 1: SwiftUI Canvas Rendering & Performance Test
Run the UI preview or test harness with synthetic 100 Hz stream:
```bash
# Verify UI build and view model binding
swift test --filter RadarSweepViewModelTests
```
*Verification Criteria*: View model batches updates; main thread CPU utilization stays below 10%.

### Step 2: Visual Inspection of Radar Sweep
Launch host app or interactive canvas test view:
- Verify circular rings, azimuth crosshairs, and rotating radial line.
- Verify that simulated motion triggers glowing blips at the corresponding angle and radius.

### Step 3: Subcarrier Graph Update Test
Feed alternating subcarrier amplitudes ($H_{2k} = 80, H_{2k+1} = 20$):
- Verify bar chart shows alternating peaks conforming to subcarrier indices.
- Verify pilot tones (indices $-21, -7, +7, +21$) are marked with distinctive visual cues.

### Step 4: Breathing Waveform Peak Detection Display
Feed 15 BPM synthetic breathing wave:
- Verify scrolling oscilloscope advances smoothly from right to left.
- Verify peaks are identified and labeled with dot markers.
- Verify digital readout displays $15.0 \pm 1.0\text{ BPM}$.
