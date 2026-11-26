# Tier 1 CSI Digital Signal Processing (DSP) Pipeline

This document specifies the real-time signal-processing pipeline implemented in [`macOS/CSIRadar/DSP/`](../macOS/CSIRadar/DSP/) and coordinated by [`RadarSweepViewModel.swift`](../macOS/CSIRadar/ViewModels/RadarSweepViewModel.swift).

---

## End-to-End Stage Flow

```mermaid
flowchart LR
    RAW["CSIRawFrame (64 x Int8 I/Q)"] --> NORM["SubcarrierFilter: HT20 Mask + L2 Norm + Phase Sanitization"]
    NORM --> RESAMP["UniformResampler: Wrap-Safe Microsecond Grid"]
    NORM --> CAL["AutoCalibrator (N = 200 Frames): Baseline + Top-K Weights"]
    NORM --> PRES["PresenceDetector: 70% Amp / 30% Phase Fusion + Slow-Drift EMA"]
    CAL --> PRES
    NORM --> PCA["PCADenoiser: Rolling K x K Covariance + Deflated Power Iteration"]
    RESAMP --> BREATH["BreathingDetector: 0.15-0.50 Hz 4-Pole Butterworth IIR"]
    PRES -.->|"PresenceState + Safe Freeze Gating"| BREATH
```

---

## 1. Subcarrier Extraction, L2 Normalization & Phase Sanitization

Implemented in [`SubcarrierFilter.swift`](../macOS/CSIRadar/DSP/SubcarrierFilter.swift).

### 1.1 HT20 Subcarrier Classification (N = 64)
For 20 MHz 802.11n/ax CSI frames (`numSubcarriers = 64`, array index $i = k + 32$):
- **Null Guard & DC Carriers (8 excluded)**:
  - Lower guard: $k \in \{-32, -31, -30, -29\}$ (array indices `0...3`)
  - DC carrier: $k = 0$ (array index `32`)
  - Upper guard: $k \in \{+29, +30, +31\}$ (array indices `61...63`)
- **Active Subcarriers (56 retained)**:
  - $m_k \in [-28, -1] \cup [+1, +28]$ (array indices `4...31`, `33...60`), including 4 pilot tones at $k \in \{-21, -7, +7, +21\}$.

### 1.2 Amplitude & AGC L2 Normalization
Raw amplitudes $|H_k| = \sqrt{I_k^2 + Q_k^2}$ suffer from sudden hardware Automatic Gain Control (AGC) step jumps on the ESP32-C6 PHY. Before calibration or detection, each frame is unit-vector normalized across the 56 active carriers:

$$\hat{A}_k = \begin{cases} \dfrac{|H_k|}{\sqrt{\sum_{j \in \mathcal{A}} |H_j|^2}} & k \in \mathcal{A} \\ 0 & k \notin \mathcal{A} \end{cases}$$

### 1.3 Sequential 2pi Unwrapping & Linear Phase Sanitization
Raw phases $\phi_k = \operatorname{atan2}(Q_k, I_k)$ contain hardware Carrier Frequency Offset (CFO) and Sampling Frequency Offset (SFO), which introduce an unknown linear slope across subcarrier frequency indices $m_k$ plus an arbitrary phase offset.

1. **Sequential Unwrapping (`unwrapPhases`)**: Iterates through the 56 ordered active subcarriers and adds/subtracts multiples of $2\pi$ so adjacent steps satisfy $|\phi_k - \phi_{k-1}| \le \pi$.
2. **Linear Detrending (`sanitizeActivePhases`)**: Since $\sum_{k \in \mathcal{A}} m_k = 0$ and $\sum_{k \in \mathcal{A}} m_k^2 = 2 \cdot \frac{28 \cdot 29 \cdot 57}{6} = 15428.0$, the least-squares slope $a$ and offset $b$ are computed directly:
   $$a = \frac{\sum_{k \in \mathcal{A}} m_k \phi_k}{15428.0}, \qquad b = \frac{1}{56}\sum_{k \in \mathcal{A}} \phi_k$$
   $$\hat{\phi}[k] = \phi[k] - a \cdot m_k - b$$

Both `normalizedAmplitudes` and `sanitizedPhases` are exposed cleanly via `CSIFilteredFrame`.

---

## 2. Uniform Timestamp Resampling

Implemented in [`UniformResampler.swift`](../macOS/CSIRadar/DSP/UniformResampler.swift).

Wi-Fi frames arrive with OS/MAC-layer scheduling jitter. Forward IIR bandpass filtering and spectral FFT estimation require exact constant sample spacing $\Delta t = 1 / f_s$.

- **Exact Microsecond Grid**: Synchronizes to incoming timestamps (`UInt32`) with wrapping-safe delta math (`tNow &- tPrev`), advancing uniform ticks separated by $\text{round}(10^6 / f_s)\text{ }\mu\text{s}$ (`50,000 µs` @ `20 Hz`, `20,000 µs` @ `50 Hz`, `10,000 µs` @ `100 Hz`).
- **Dual Vector Interpolation**:
  - Amplitudes are linearly interpolated between consecutive frames.
  - Phases use shortest-arc circular interpolation across $\pm\pi$ boundaries before interpolating.
- **Dropout & Rate-Change Guard**: Any inter-arrival gap exceeding **500 ms** (`500,000 µs`), backward timestamp jump, or target rate change (`setTargetRate`) resets and re-anchors the grid immediately instead of synthesizing artificial linear ramps.
- **Diagnostics**: Tracks rolling EMA inter-arrival jitter in milliseconds (`rollingJitterMs`), displayed live in the macOS Control Panel.

---

## 3. Auto-Calibration & Inverse Noise-Floor Weighting

Implemented in [`AutoCalibrator.swift`](../macOS/CSIRadar/DSP/AutoCalibrator.swift).

- Accumulates `targetFrames = 200` empty-room frames (10 s at 20 Hz; 2 s at 100 Hz) of both L2-normalized amplitudes and sanitized phases.
- Computes per-subcarrier baseline mean ($\mu_k$), sample standard deviation ($\sigma_k$), and static noise floor threshold ($\text{NF}_k = \mu_k + 2.5\,\sigma_k$).
- **Top-K Subcarrier Selection**: Assigns inverse noise-floor weights $w_k = \frac{1}{\sigma_k + \epsilon}$ ($\epsilon = 10^{-4}$) across active subcarriers and selects the Top **20** highest-weight (lowest baseline variance) subcarriers for downstream motion/occupancy/PCA processing.

---

## 4. Presence State Machine, Phase Fusion & Slow-Drift Adaptive Baseline

Implemented in [`PresenceDetector.swift`](../macOS/CSIRadar/DSP/PresenceDetector.swift).

### 4.1 Metrics & Amplitude-Phase Fusion
Over the selected Top-K subcarriers (weighted by amplitude-calibrated `subcarrierWeights` $w_k = 1 / (\sigma_k + 10^{-4})$, falling back to phase $\sigma_{\phi,k}$ if weights are unset):
- **Short-Term Normalized Motion Variance (`motionWindowSize = 10`)**:
  $$\text{Var}_{\text{norm}} = \frac{\sum_k w_k \cdot \frac{\operatorname{Var}_W(x_k)}{\max(\sigma_k^2, 10^{-4})}}{\sum_k w_k}$$
- **Static Baseline Centroid Shift (`occupancyWindowSize = 30`)**:
  - Amplitude: relative shift $|\bar{A}_k - \mu_k| / \mu_k$
  - Phase: mean absolute difference $|\bar{\phi}_k - \mu_{\phi, k}|$ in radians
- **Composite Fusion**: When **Phase Fusion** is enabled (`phaseFusionWeight = 0.30`), composite metrics combine **70% amplitude** and **30% sanitized phase**, preserving sensitivity even if a stationary subject stands at an amplitude multipath null.

### 4.2 Schmitt-Trigger Hysteresis
- Thresholds scale inversely with user `sensitivity` (`0.25x` to `3.0x`):
  - Motion enter: `3.0 / sensitivity`; exit: `0.70 * enterMotion`
  - Occupancy enter: `0.15 / sensitivity`; exit: `0.70 * enterOccupancy`
- Transitions between `.empty`, `.occupiedStatic`, and `.motionActive` require sustained crossing and respect a `holdFrames = 8` dwell counter before demotion.

### 4.3 Gated Adaptive Slow-Drift Baseline
To reject gradual environmental clutter/temperature drift without ever absorbing a stationary person into the background, baseline adaptation runs **only when all of the following hold**:
1. `isAdaptiveBaselineEnabled == true`
2. Current state is `.empty`
3. Normalized motion variance is strictly quiet: $\text{Var}_{\text{norm}} < 0.4 \cdot \text{enterMotionThreshold}$
4. Quiet empty condition has held continuously for at least **5.0 seconds** (`emptyDwellFrames >= 5 * sampleRateHz`)
5. Auto-calibration is already complete.

When active, means and standard deviations update gently via a slow EMA ($\alpha = \text{clamp}(\frac{1}{20 \cdot f_s}, 10^{-4}, 0.05)$), while enforcing a strict lower bound **`sigmaFloor = 0.005`** on all $\sigma_k$ so variance thresholds never collapse toward zero. Whenever state becomes `.occupiedStatic` or `.motionActive`, `emptyDwellFrames` resets and the baseline freezes immediately.

---

## 5. Sliding-Window PCA Denoising & Common-Mode Rejection

Implemented in [`PCADenoiser.swift`](../macOS/CSIRadar/DSP/PCADenoiser.swift).

- Maintains a rolling circular window (`windowDurationSec = 3.0 s`) over the Top-$K$ ($K = 20$) subcarriers.
- Every ~0.5 s (`max(2, Int(0.5 * samplingRateHz))` frames), computes the mean-centered $K \times K$ sample covariance matrix and extracts the top 3 eigenvectors (`PC1`, `PC2`, `PC3`) via **deflated power iteration** with **Gram-Schmidt orthogonalization**.
- **Temporal Continuity**: Each update seeds power iteration with the prior eigenvector (or max diagonal variance column on boot) and enforces positive inner-product sign alignment against the prior update ($\langle v_k, v_{k,\text{prev}} \rangle \ge 0$), preventing $180^\circ$ phase inversions across windows.
- **Common-Mode Rejection**: Checks `PC1` against the uniform vector $\mathbf{u} = \frac{1}{\sqrt{K}}\mathbf{1}$: if $|\mathbf{v}_1 \cdot \mathbf{u}| \ge 0.70$ or $\ge 85\%$ of entries share the same sign, `PC1` is flagged as common-mode clock/AGC noise (`isCommonModePC1 = true`) and `PC2` (differential mode) is selected as `selected`.
- **Spectral SNR Utility & Live Pipeline Wiring**: `evaluateSpectralSNR(signal:fs:)` evaluates Hann-windowed respiratory band power ($0.15\text{--}0.50\text{ Hz}$) relative to out-of-band energy against a `6.0 dB` gate. In live `RadarSweepViewModel.ingestFrame`, `PCADenoiser` runs alongside the pipeline on the Top-20 normalized subcarriers when **PCA Denoise** is enabled, while uniformly resampled multi-subcarrier amplitude vectors feed directly into `BreathingDetector`.

---

## 6. Respiratory Bandpass Filter & BPM Estimator

Implemented in [`BreathingDetector.swift`](../macOS/CSIRadar/DSP/BreathingDetector.swift).

- **Cascaded Butterworth IIR Bandpass**: Two 2nd-order Butterworth high-pass biquads ($f_c = 0.15\text{ Hz}$ / $9\text{ BPM}$, $Q \in \{0.5412, 1.3066\}$) cascaded with two 2nd-order Butterworth low-pass biquads ($f_c = 0.50\text{ Hz}$ / $30\text{ BPM}$), dynamically recalculated for active sample rate ($f_s \ge 5\text{ Hz}$). Verified for $> 20\text{ dB}$ attenuation of slow drift ($0.05\text{ Hz}$) and motion ($\ge 1.0\text{ Hz}$) at both `20 Hz` and `100 Hz`.
- **Per-Subcarrier Filtering & Selection**: Subtracts an EMA DC baseline (`0.99 * mean + 0.01 * x`) per active subcarrier, bandpass-filters each carrier, scores carriers by rolling 60-sample filtered variance, and combines the Top `5` (`topSubcarriersCount`) into a variance-weighted composite waveform.
- **Presence Gating & Spectral/Time-Domain Estimator**: Strictly requires `presenceState == .occupiedStatic` (outputs `0.0 BPM` and `0%` confidence during `.empty` or `.motionActive`). Once $\ge 4\text{ s}$ of samples exist, re-estimates at `5 Hz` over up to a `10 s` window: strips spikes with a 5-point `hampelFilter`, strides down toward `~20 Hz`, scans `0.15–0.50 Hz` (`0.005 Hz` step) requiring `maxPower > 1e-4` and `snrDb > 6.0 dB` against out-of-band frequencies, and boosts SNR-derived confidence (`30%–100%`) to $\ge 85\%$ when autocorrelation lag or zero-crossing frequency agrees.
- **Live Controls**: `ControlPanelView` provides instant runtime toggles for **Phase Fusion**, **PCA Denoise**, and **Adaptive Baseline** (all ON by default).
