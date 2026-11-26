# TASK-04: Swift CSI DSP Pipeline & Presence Engine (Auto-Calibration, Motion, Occupancy & Breathing IIR)

## Task Information
- **Task ID**: `TASK-04`
- **Title**: Swift CSI DSP Pipeline & Presence Engine (Auto-Calibration Baseline, Motion Variance, Occupancy Shift, Breathing/Micro-motion Bandpass Filter)
- **Phase**: Phase 2 (Swift Ingest & DSP Engine)
- **Status**: Ready for Implementation

---

## Problem / Objective

Raw Channel State Information (CSI) subcarrier matrices arriving from the edge node contain high-frequency noise, multi-path multipole interference, static environmental clutter, and DC offsets. 

To convert these raw I/Q pairs into meaningful room awareness and radar data, this task implements the core Digital Signal Processing (DSP) and machine perception engine in Swift:
1. **CSI Frame Ring Buffer**: A thread-safe, lock-free ring buffer storing up to 10 seconds of sliding CSI frames (1,000 frames @ 100 Hz, or 200 frames @ 20 Hz) with indexed subcarrier time-series access.
2. **Subcarrier Processing & Feature Extraction**: Computes subcarrier amplitude $|H_k| = \sqrt{I_k^2 + Q_k^2}$ and phase $\angle H_k = \operatorname{atan2}(Q_k, I_k)$, applies Moving Average / Hampel filtering for outlier rejection, and excludes null guard/DC subcarriers.
3. **Auto-Calibration (Empty-Room Baseline)**: Captures an uncorrupted background profile across $N=200$ to $500$ frames. Computes per-subcarrier mean amplitude ($\mu_k$), standard deviation ($\sigma_k$), and static noise floor ($\text{NF}_k$).
4. **Motion Detection**: Implements a short-term sliding window variance algorithm ($\text{Var}_k$) across sensitive subcarriers to identify fast human body movement within 100 ms of stimulus.
5. **Occupancy Detection**: Evaluates persistent baseline centroid attenuation shifts ($|\mu_{\text{live}, k} - \mu_{\text{baseline}, k}|$) to confirm stationary human presence even when gross body movement ceases.
6. **Breathing & Micro-Motion Detection**: Deploys a digital 2nd-order IIR Butterworth/Chebyshev bandpass filter targeted to the human respiratory band (**0.15 Hz to 0.50 Hz**, corresponding to 9 to 30 Breaths Per Minute), computing real-time respiration waveform, peak intervals, and Respiration Rate (RPM) with signal quality metrics.

---

## File Ownership

This task exclusively owns the following 6 files. No other task in Phase 2 or any other phase may modify these files:
- [macOS/CSIRadar/DSP/CSIFrameBuffer.swift](../../../../macOS/CSIRadar/DSP/CSIFrameBuffer.swift)
- [macOS/CSIRadar/DSP/SubcarrierFilter.swift](../../../../macOS/CSIRadar/DSP/SubcarrierFilter.swift)
- [macOS/CSIRadar/DSP/AutoCalibrator.swift](../../../../macOS/CSIRadar/DSP/AutoCalibrator.swift)
- [macOS/CSIRadar/DSP/PresenceDetector.swift](../../../../macOS/CSIRadar/DSP/PresenceDetector.swift)
- [macOS/CSIRadar/DSP/BreathingDetector.swift](../../../../macOS/CSIRadar/DSP/BreathingDetector.swift)
- [macOS/CSIRadarTests/DSPPipelineTests.swift](../../../../macOS/CSIRadarTests/DSPPipelineTests.swift)

---

## Technical Specifications & Architecture

### 1. Frame Ring Buffer (`CSIFrameBuffer.swift`)
- Circular buffer storing structured frames:
  - Timestamp (µs), RSSI, Channel, 64-element Subcarrier array with Amplitude & Phase.
- Supports slicing past $W$ milliseconds or $M$ frames for downstream DSP workers without memory allocation overhead.
- Safe for concurrent ingestion and analysis threads.

### 2. Subcarrier Filtering & Feature Extraction (`SubcarrierFilter.swift`)
- **Amplitude & Phase Calculation**:
  - Leverages Apple Accelerate / vDSP for vector operations where possible:
    $$|H_k| = \sqrt{I_k^2 + Q_k^2}, \quad \phi_k = \operatorname{atan2}(Q_k, I_k)$$
- **Subcarrier Masking**:
  - Null subcarriers (indices $-32 \dots -29$ and $+29 \dots +31$) and DC carrier ($0$) have near-zero SNR and are masked out.
  - Active data/pilot subcarriers (indices $-28 \dots -1$ and $+1 \dots +28$) are retained.
- **Outlier Cleaning**: Hampel filter (3-point median window) eliminates sporadic multipath burst spikes.

### 3. Auto-Calibration Engine (`AutoCalibrator.swift`)
- User-triggered or automatic boot calibration:
  - Collects $N=200$ consecutive frames during known empty-room conditions.
  - Computes baseline parameters per active subcarrier $k$:
    $$\mu_k = \frac{1}{N} \sum_{i=1}^N |H_k(i)|, \quad \sigma_k = \sqrt{\frac{1}{N-1} \sum_{i=1}^N (|H_k(i)| - \mu_k)^2}$$
    $$\text{NoiseFloor}_k = \mu_k + 2.5 \cdot \sigma_k$$
  - Stores baseline model in memory; provides `isCalibrated: Bool` status and baseline confidence index.

### 4. Presence Detection Engine (`PresenceDetector.swift`)
- **State Machine**:
  `EMPTY` $\longleftrightarrow$ `OCCUPIED_STATIC` $\longleftrightarrow$ `MOTION_ACTIVE`
- **Short-Term Motion Metric**:
  - Evaluates variance across a 1.0-second sliding window:
    $$\text{Var}_{\text{norm}} = \frac{1}{|K_{\text{active}}|} \sum_{k \in K_{\text{active}}} \frac{\operatorname{Var}_W(|H_k|)}{\sigma_k^2}$$
  - If $\text{Var}_{\text{norm}} > \text{Threshold}_{\text{motion}}$ (e.g. 3.0), state transitions to `MOTION_ACTIVE`.
- **Occupancy Baseline Shift Metric**:
  - Evaluates long-term static attenuation across 3.0-second sliding window:
    $$\Delta \mu_{\text{shift}} = \frac{1}{|K_{\text{active}}|} \sum_{k \in K_{\text{active}}} \frac{|\bar{H}_{k, \text{window}} - \mu_k|}{\mu_k}$$
  - If $\Delta \mu_{\text{shift}} > \text{Threshold}_{\text{occupancy}}$ (e.g. 0.15) and $\text{Var}_{\text{norm}} \le \text{Threshold}_{\text{motion}}$, state transitions to `OCCUPIED_STATIC`.
  - If both metrics fall below thresholds, room state returns to `EMPTY`.

### 5. Breathing & Micro-Motion Detector (`BreathingDetector.swift`)
- **Bandpass Filter**:
  - 2nd-order IIR filter with cutoffs:
    - Low Cutoff: $f_{\text{low}} = 0.15\text{ Hz}$ (9 Breaths/min)
    - High Cutoff: $f_{\text{high}} = 0.50\text{ Hz}$ (30 Breaths/min)
    - Sampling Frequency: $F_s = 20\text{ Hz}$ or $100\text{ Hz}$ (dynamically adapted based on frame rate).
- **Subcarrier Selection**:
  - Dynamically selects the top 5 subcarriers exhibiting the highest variance in the 0.15–0.50 Hz band (subcarriers most sensitive to chest reflections).
- **Rate Estimation**:
  - Performs Zero-Crossing and Peak Interval Analysis on the filtered signal.
  - Computes FFT magnitude spectrum over an 8-second window; dominant spectral peak in $[0.15, 0.50]\text{ Hz}$ yields Respiration Frequency $f_{\text{resp}}$.
  - Computes $\text{BPM} = f_{\text{resp}} \times 60$.
  - Assigns a confidence score (0–100%) based on spectral peak prominence over the out-of-band noise floor.

---

## Acceptance Criteria

1. **Amplitude & Phase Precision**:
   - For an input subcarrier with $I = 30, Q = 40$, computed amplitude $|H_k| = 50.0 \pm 0.001$ and phase $\angle H_k = 0.9273 \pm 0.001$ radians.
2. **Auto-Calibration Baseline Establishment**:
   - Ingesting 200 synthetic calibration frames sets `isCalibrated == true`.
   - Baseline mean $\mu_k$ and standard deviation $\sigma_k$ match mathematical ground truth within $\pm 0.01$.
3. **Motion Detection Responsiveness**:
   - Injecting a 2.0-second burst of high-variance noise ($3\times$ baseline $\sigma_k$) triggers `PresenceState.motionActive` within 100 ms of window arrival.
4. **Occupancy Baseline Shift Detection**:
   - Injecting a static attenuation step (simulating a seated person absorbing 20% signal amplitude with zero variance) triggers `PresenceState.occupiedStatic` within 2 seconds.
   - Restoring baseline amplitudes returns state to `PresenceState.empty`.
5. **Breathing Detection Accuracy**:
   - Ingesting a synthetic CSI stream modulated with a $0.25\text{ Hz}$ sine wave (15.0 Breaths/min) across 300 frames:
     - Filtered output waveform matches sinusoidal oscillation.
     - Detected breathing rate equals $15.0 \pm 0.8\text{ RPM}$.
     - Confidence score exceeds $80\%$.
6. **Out-of-Band Rejection**:
   - Low-frequency drift ($< 0.10\text{ Hz}$) and high-frequency motion ($> 1.0\text{ Hz}$) are attenuated by $> 20\text{ dB}$ in the breathing output.

---

## Test Plan & Verification Criteria

### Step 1: Execute DSP Unit Test Target
Run automated tests in `macOS/CSIRadarTests/DSPPipelineTests.swift`:
```bash
swift test --filter DSPPipelineTests
```
*Verification Criteria*: All tests pass with 0 failures.

### Step 2: Auto-Calibration Convergence Test
Feed 200 frames of known Gaussian distribution ($\mu = 25.0, \sigma = 2.0$):
```swift
// Check calibrator output
XCTAssertTrue(calibrator.isCalibrated)
XCTAssertEqual(calibrator.baselineMean[10], 25.0, accuracy: 0.15)
XCTAssertEqual(calibrator.baselineStdDev[10], 2.0, accuracy: 0.15)
```

### Step 3: Motion & Occupancy State Transition Test
Run sequence:
1. Feed 100 idle frames -> Verify state is `.empty`.
2. Feed 30 high-variance frames -> Verify state transitions to `.motionActive`.
3. Feed 100 shifted static frames -> Verify state transitions to `.occupiedStatic`.
4. Feed 100 idle frames -> Verify state transitions to `.empty`.

### Step 4: Synthetic Breathing Frequency Verification
Generate synthetic frames with breathing modulation:
```python
# Rate = 18 RPM -> 0.30 Hz
# Time vector t: 0 to 15s at 20 Hz
# H_k(t) = 30.0 + 2.5 * sin(2 * pi * 0.30 * t)
```
*Verification Criteria*: `BreathingDetector` outputs `breathingRateBPM` between `17.2` and `18.8 RPM`.
