//
//  BreathingDetector.swift
//  CSIRadar
//
//  Human Respiratory & Micro-Motion Bandpass Filter & BPM Estimator
//  Conforms to TASK-04 specifications.
//

import Foundation

/// 2nd-order IIR Biquad section parameters.
public struct BiquadParameters: Sendable {
    public let b0: Float
    public let b1: Float
    public let b2: Float
    public let a1: Float
    public let a2: Float

    public init(b0: Float, b1: Float, b2: Float, a1: Float, a2: Float) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    /// Evaluates the complex transfer function magnitude |H(e^(j*omega))| at frequency `f` with sampling rate `fs`.
    public func magnitudeResponse(at f: Float, fs: Float) -> Float {
        let w = 2.0 * Float.pi * f / fs
        let cosW = cosf(w)
        let sinW = sinf(w)
        let cos2W = cosf(2.0 * w)
        let sin2W = sinf(2.0 * w)

        // Numerator: b0 + b1 * e^(-j*w) + b2 * e^(-j*2w)
        let numRe = b0 + b1 * cosW + b2 * cos2W
        let numIm = -b1 * sinW - b2 * sin2W
        let numMagSq = numRe * numRe + numIm * numIm

        // Denominator: 1 + a1 * e^(-j*w) + a2 * e^(-j*2w)
        let denRe = 1.0 + a1 * cosW + a2 * cos2W
        let denIm = -a1 * sinW - a2 * sin2W
        let denMagSq = max(1e-12, denRe * denRe + denIm * denIm)

        return sqrtf(numMagSq / denMagSq)
    }
}

/// Stateful single Biquad filter stage using Direct Form II / Transposed Direct Form.
public struct BiquadStage: Sendable {
    public var params: BiquadParameters
    private var x1: Float = 0
    private var x2: Float = 0
    private var y1: Float = 0
    private var y2: Float = 0

    public init(params: BiquadParameters) {
        self.params = params
    }

    public mutating func process(_ x: Float) -> Float {
        let y = params.b0 * x + params.b1 * x1 + params.b2 * x2 - params.a1 * y1 - params.a2 * y2
        x2 = x1
        x1 = x
        y2 = y1
        y1 = y
        return y
    }

    public mutating func reset() {
        x1 = 0
        x2 = 0
        y1 = 0
        y2 = 0
    }
}

/// Digital Signal Processing engine for human breathing and chest micro-motion detection.
/// Features a dynamic 2nd-order cascaded IIR bandpass filter (0.15 Hz to 0.50 Hz / 9 to 30 RPM),
/// automatic subcarrier selection, zero-crossing & spectral rate estimation, and confidence scoring.
public final class BreathingDetector: @unchecked Sendable {

    // MARK: - Filter Cutoff Frequencies

    public static let lowCutoffHz: Float = 0.15    // 9 Breaths/min
    public static let highCutoffHz: Float = 0.50   // 30 Breaths/min

    // MARK: - Engine Configuration

    public private(set) var samplingRateHz: Float
    public let topSubcarriersCount: Int

    // Filter stages: 2-stage Butterworth HPF + 2-stage Butterworth LPF
    private var filterStages: [BiquadStage] = []
    private var subcarrierFilters: [[BiquadStage]] = []

    // Live measurements
    private var _breathingRateBPM: Float = 0.0
    private var _confidence: Float = 0.0
    private var _dominantFrequencyHz: Float = 0.0
    private var _filteredWaveform: [Float] = []
    private var _selectedSubcarrierIndices: [Int] = []

    // Rolling DC removal and filtered history
    private var runningMean: Float = 0.0
    private var isMeanInitialized: Bool = false
    private var subcarrierMeans: [Float] = []
    private let maxHistoryLength: Int = 1000 // up to 10s @ 100 Hz or 50s @ 20 Hz

    // Subcarrier variance tracking
    private var subcarrierHistory: [[Float]] = []
    private let subcarrierVarWindow: Int = 60

    // Decimated / Periodic estimation tracking (5 Hz cadence = 200 ms)
    private var framesSinceLastEstimation: Int = 0
    private var hasEstimatedOnce: Bool = false

    private let lock = NSLock()

    // MARK: - Initialization

    /// Initializes breathing detector for specified sampling rate (default: 20 Hz).
    public init(samplingRateHz: Float = 20.0, topSubcarriersCount: Int = 5) {
        self.samplingRateHz = samplingRateHz
        self.topSubcarriersCount = topSubcarriersCount
        self._filteredWaveform.reserveCapacity(maxHistoryLength)
        configureFilters(fs: samplingRateHz)
    }

    // MARK: - Public State Accessors

    /// Estimated breathing rate in Breaths Per Minute (RPM / BPM).
    public var breathingRateBPM: Float {
        lock.withLock { _breathingRateBPM }
    }

    /// Respiration signal confidence index (0% to 100%).
    public var confidence: Float {
        lock.withLock { _confidence }
    }

    /// Dominant respiration frequency in Hz.
    public var dominantFrequencyHz: Float {
        lock.withLock { _dominantFrequencyHz }
    }

    /// Recent bandpass-filtered breathing waveform.
    public var filteredWaveform: [Float] {
        lock.withLock { _filteredWaveform }
    }

    /// Subcarriers currently selected for respiratory composite.
    public var selectedSubcarrierIndices: [Int] {
        lock.withLock { _selectedSubcarrierIndices }
    }

    // MARK: - Configuration & Filter Coefficients

    /// Dynamically adapts filter coefficients if sampling rate changes.
    public func updateSamplingRate(to newRate: Float) {
        lock.lock()
        defer { lock.unlock() }
        guard abs(newRate - samplingRateHz) > 0.5, newRate >= 5.0 else { return }
        self.samplingRateHz = newRate
        configureFilters(fs: newRate)
    }

    /// Resets all filter stages and waveform history.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        _breathingRateBPM = 0.0
        _confidence = 0.0
        _dominantFrequencyHz = 0.0
        _filteredWaveform.removeAll(keepingCapacity: true)
        _selectedSubcarrierIndices.removeAll()
        runningMean = 0.0
        isMeanInitialized = false
        subcarrierMeans.removeAll()
        framesSinceLastEstimation = 0
        hasEstimatedOnce = false
        configureFilters(fs: samplingRateHz)
    }

    private func configureFilters(fs: Float) {
        let params = BreathingDetector.calculateBiquadParams(fs: fs, fLow: Self.lowCutoffHz, fHigh: Self.highCutoffHz)
        filterStages = params.map { BiquadStage(params: $0) }
        subcarrierFilters.removeAll()
        subcarrierHistory.removeAll()
        subcarrierMeans.removeAll()
        framesSinceLastEstimation = 0
        hasEstimatedOnce = false
    }

    /// Computes cascaded Biquad parameters for 4th-order Butterworth bandpass (2 HPF + 2 LPF biquads).
    public static func calculateBiquadParams(fs: Float, fLow: Float, fHigh: Float) -> [BiquadParameters] {
        // 4th order Butterworth pole Q-factors
        let q1: Float = 0.5411961
        let q2: Float = 1.306563

        let hp1 = makeHPFBiquad(fc: fLow, q: q1, fs: fs)
        let hp2 = makeHPFBiquad(fc: fLow, q: q2, fs: fs)
        let lp1 = makeLPFBiquad(fc: fHigh, q: q1, fs: fs)
        let lp2 = makeLPFBiquad(fc: fHigh, q: q2, fs: fs)

        return [hp1, hp2, lp1, lp2]
    }

    private static func makeHPFBiquad(fc: Float, q: Float, fs: Float) -> BiquadParameters {
        let w0 = 2.0 * Float.pi * fc / fs
        let cosW0 = cosf(w0)
        let sinW0 = sinf(w0)
        let alpha = sinW0 / (2.0 * q)

        let b0 = (1.0 + cosW0) / 2.0
        let b1 = -(1.0 + cosW0)
        let b2 = (1.0 + cosW0) / 2.0
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosW0
        let a2 = 1.0 - alpha

        return BiquadParameters(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    private static func makeLPFBiquad(fc: Float, q: Float, fs: Float) -> BiquadParameters {
        let w0 = 2.0 * Float.pi * fc / fs
        let cosW0 = cosf(w0)
        let sinW0 = sinf(w0)
        let alpha = sinW0 / (2.0 * q)

        let b0 = (1.0 - cosW0) / 2.0
        let b1 = 1.0 - cosW0
        let b2 = (1.0 - cosW0) / 2.0
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosW0
        let a2 = 1.0 - alpha

        return BiquadParameters(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// Evaluates the total filter cascade magnitude response |H(f)| at frequency `f` in linear gain.
    public static func frequencyResponse(frequency f: Float, samplingRate fs: Float) -> Float {
        let params = calculateBiquadParams(fs: fs, fLow: lowCutoffHz, fHigh: highCutoffHz)
        var totalMag: Float = 1.0
        for p in params {
            totalMag *= p.magnitudeResponse(at: f, fs: fs)
        }
        return totalMag
    }

    /// Evaluates the filter attenuation at frequency `f` in decibels (dB).
    public static func attenuationDB(frequency f: Float, samplingRate fs: Float) -> Float {
        let mag = max(1e-10, frequencyResponse(frequency: f, samplingRate: fs))
        return 20.0 * log10f(mag)
    }

    // MARK: - Frame Processing

    /// Ingests a raw CSI frame into the respiratory detector with AGC L2 normalization and presence gating.
    @discardableResult
    public func process(_ frame: CSIRawFrame, presenceState: PresenceState = .occupiedStatic) -> (bpm: Float, confidence: Float)? {
        let rate = frame.csiRateHz > 0 ? Float(frame.csiRateHz) : samplingRateHz
        let normAmps = SubcarrierFilter.normalizeL2Amplitudes(frame.amplitudes)
        return process(amplitudes: normAmps, rateHz: rate, presenceState: presenceState)
    }

    /// Ingests an amplitude vector with optional sampling rate update and presence gating.
    /// Strictly requires presenceState == .occupiedStatic to output valid breathing telemetry.
    @discardableResult
    public func process(
        amplitudes: [Float],
        rateHz: Float? = nil,
        presenceState: PresenceState = .occupiedStatic
    ) -> (bpm: Float, confidence: Float)? {
        lock.lock()
        defer { lock.unlock() }

        if let r = rateHz, abs(r - samplingRateHz) > 0.5, r >= 5.0 {
            samplingRateHz = r
            configureFilters(fs: r)
        }

        // Presence gating: if room is empty or active motion, eliminate phantom readings
        guard presenceState == .occupiedStatic else {
            _breathingRateBPM = 0.0
            _confidence = 0.0
            _dominantFrequencyHz = 0.0
            return (0.0, 0.0)
        }

        let numSubcarriers = amplitudes.count
        guard numSubcarriers > 0 else { return nil }

        // --- Subcarrier Filtering & Selection ---
        let activeIndices: [Int]
        if numSubcarriers == 64 {
            activeIndices = SubcarrierFilter.activeArrayIndices
        } else {
            activeIndices = Array(0..<numSubcarriers)
        }

        // Initialize per-subcarrier filters if count changed
        if subcarrierFilters.count != numSubcarriers {
            let params = BreathingDetector.calculateBiquadParams(fs: samplingRateHz, fLow: Self.lowCutoffHz, fHigh: Self.highCutoffHz)
            subcarrierFilters = (0..<numSubcarriers).map { _ in
                params.map { BiquadStage(params: $0) }
            }
            subcarrierHistory = [[Float]](repeating: [Float](), count: numSubcarriers)
        }

        // Update per-subcarrier running DC means
        if subcarrierMeans.count != numSubcarriers {
            subcarrierMeans = amplitudes
        } else {
            for k in 0..<numSubcarriers {
                subcarrierMeans[k] = subcarrierMeans[k] * 0.99 + amplitudes[k] * 0.01
            }
        }

        // Filter active subcarriers
        var filteredActive = [Float](repeating: 0, count: numSubcarriers)
        for k in activeIndices {
            var val = amplitudes[k] - subcarrierMeans[k]
            for sIdx in 0..<subcarrierFilters[k].count {
                val = subcarrierFilters[k][sIdx].process(val)
            }
            filteredActive[k] = val

            subcarrierHistory[k].append(val)
            if subcarrierHistory[k].count > subcarrierVarWindow {
                subcarrierHistory[k].removeFirst(subcarrierHistory[k].count - subcarrierVarWindow)
            }
        }

        // Score subcarriers by variance in respiratory band
        var subcarrierScores: [(index: Int, variance: Float)] = []
        subcarrierScores.reserveCapacity(activeIndices.count)

        for k in activeIndices {
            let hist = subcarrierHistory[k]
            guard hist.count >= 4 else { continue }
            let countF = Float(hist.count)
            let mean = hist.reduce(0.0, +) / countF
            let varSum = hist.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            let variance = varSum / max(1.0, countF - 1.0)
            subcarrierScores.append((index: k, variance: variance))
        }

        // Pick top subcarriers (default top 5)
        subcarrierScores.sort { $0.variance > $1.variance }
        let topCount = min(topSubcarriersCount, subcarrierScores.count)
        let selected: [Int]
        if topCount > 0 {
            selected = subcarrierScores.prefix(topCount).map { $0.index }
        } else {
            selected = activeIndices.prefix(topSubcarriersCount).map { $0 }
        }
        _selectedSubcarrierIndices = selected

        // Compute composite filtered sample with variance weighting across selected subcarriers
        var compositeFiltered: Float = 0.0
        var totalWeight: Float = 0.0
        if !selected.isEmpty {
            for k in selected {
                let w = max(1e-4, subcarrierScores.first(where: { $0.index == k })?.variance ?? 1.0)
                compositeFiltered += w * filteredActive[k]
                totalWeight += w
            }
            compositeFiltered /= max(1e-4, totalWeight)
        } else {
            compositeFiltered = filteredActive[activeIndices.first ?? 0]
        }

        _filteredWaveform.append(compositeFiltered)
        if _filteredWaveform.count > maxHistoryLength {
            _filteredWaveform.removeFirst(_filteredWaveform.count - maxHistoryLength)
        }

        // --- Rate & Confidence Estimation ---
        // Need at least 4 seconds of data for reliable respiration rate
        let minSamples = Int(4.0 * samplingRateHz)
        guard _filteredWaveform.count >= minSamples else {
            return nil
        }

        let estimationInterval = max(1, Int(samplingRateHz / 5.0))
        framesSinceLastEstimation += 1

        if !hasEstimatedOnce || framesSinceLastEstimation >= estimationInterval {
            framesSinceLastEstimation = 0
            hasEstimatedOnce = true

            let estimationWindowLength = min(_filteredWaveform.count, Int(10.0 * samplingRateHz))
            let rawWindow = Array(_filteredWaveform.suffix(estimationWindowLength))

            // Apply Hampel filter to strip any impulsive outlier spikes from waveform before FFT/autocorrelation
            let window = SubcarrierFilter.hampelFilter(rawWindow, halfWindow: 2, thresholdMultiplier: 3.0)

            // When running at high sampling rates (e.g. 100 Hz), downsample estimation window to ~20 Hz
            // (10x above 0.5 Hz respiratory Nyquist) for optimal throughput and DSP cache locality
            let strideStep = max(1, Int(round(samplingRateHz / 20.0)))
            let estimate: (dominantHz: Float, bpm: Float, confidence: Float)
            if strideStep > 1 {
                var downsampled = [Float]()
                downsampled.reserveCapacity(window.count / strideStep + 1)
                for idx in stride(from: 0, to: window.count, by: strideStep) {
                    downsampled.append(window[idx])
                }
                let effFs = samplingRateHz / Float(strideStep)
                estimate = estimateBreathing(window: downsampled, fs: effFs)
            } else {
                estimate = estimateBreathing(window: window, fs: samplingRateHz)
            }

            _dominantFrequencyHz = estimate.dominantHz
            _breathingRateBPM = estimate.bpm
            _confidence = estimate.confidence
        }

        return (_breathingRateBPM, _confidence)
    }

    /// Single float signal processing method (useful for unit testing 1D sine waves).
    @discardableResult
    public func processSingleSample(
        _ sample: Float,
        rateHz: Float? = nil,
        presenceState: PresenceState = .occupiedStatic
    ) -> (bpm: Float, confidence: Float)? {
        lock.lock()
        defer { lock.unlock() }

        if let r = rateHz, abs(r - samplingRateHz) > 0.5, r >= 5.0 {
            samplingRateHz = r
            configureFilters(fs: r)
        }

        guard presenceState == .occupiedStatic else {
            _breathingRateBPM = 0.0
            _confidence = 0.0
            _dominantFrequencyHz = 0.0
            return (0.0, 0.0)
        }

        // Adaptive DC removal: subtract smooth running mean to prevent startup step transient
        if !isMeanInitialized {
            runningMean = sample
            isMeanInitialized = true
        } else {
            runningMean = runningMean * 0.99 + sample * 0.01
        }
        let centeredSample = sample - runningMean

        var val = centeredSample
        for i in 0..<filterStages.count {
            val = filterStages[i].process(val)
        }

        _filteredWaveform.append(val)
        if _filteredWaveform.count > maxHistoryLength {
            _filteredWaveform.removeFirst(_filteredWaveform.count - maxHistoryLength)
        }

        let minSamples = Int(4.0 * samplingRateHz)
        guard _filteredWaveform.count >= minSamples else {
            return nil
        }

        let estimationInterval = max(1, Int(samplingRateHz / 5.0))
        framesSinceLastEstimation += 1

        if !hasEstimatedOnce || framesSinceLastEstimation >= estimationInterval {
            framesSinceLastEstimation = 0
            hasEstimatedOnce = true

            let estimationWindowLength = min(_filteredWaveform.count, Int(10.0 * samplingRateHz))
            let rawWindow = Array(_filteredWaveform.suffix(estimationWindowLength))
            let window = SubcarrierFilter.hampelFilter(rawWindow, halfWindow: 2, thresholdMultiplier: 3.0)

            let strideStep = max(1, Int(round(samplingRateHz / 20.0)))
            let estimate: (dominantHz: Float, bpm: Float, confidence: Float)
            if strideStep > 1 {
                var downsampled = [Float]()
                downsampled.reserveCapacity(window.count / strideStep + 1)
                for idx in stride(from: 0, to: window.count, by: strideStep) {
                    downsampled.append(window[idx])
                }
                let effFs = samplingRateHz / Float(strideStep)
                estimate = estimateBreathing(window: downsampled, fs: effFs)
            } else {
                estimate = estimateBreathing(window: window, fs: samplingRateHz)
            }

            _dominantFrequencyHz = estimate.dominantHz
            _breathingRateBPM = estimate.bpm
            _confidence = estimate.confidence
        }

        return (_breathingRateBPM, _confidence)
    }

    // MARK: - Frequency & Confidence Estimator

    private func estimateBreathing(window: [Float], fs: Float) -> (dominantHz: Float, bpm: Float, confidence: Float) {
        let n = window.count
        guard n >= 8 else { return (0, 0, 0) }

        // 1. Discrete Power Spectrum in Respiratory Band [0.15, 0.50] Hz (step 0.005 Hz)
        var maxPower: Float = 0.0
        var bestFreq: Float = 0.25

        let stepHz: Float = 0.005
        let numBins = Int((Self.highCutoffHz - Self.lowCutoffHz) / stepHz) + 1

        for i in 0..<numBins {
            let f = Self.lowCutoffHz + Float(i) * stepHz
            var sumCos: Float = 0.0
            var sumSin: Float = 0.0
            let omega = 2.0 * Float.pi * f / fs

            for t in 0..<n {
                let angle = omega * Float(t)
                let x = window[t]
                sumCos += x * cosf(angle)
                sumSin += -x * sinf(angle)
            }

            let power = sumCos * sumCos + sumSin * sumSin
            if power > maxPower {
                maxPower = power
                bestFreq = f
            }
        }

        // Enforce minimum power threshold to avoid hallucinating respiratory signals on dead/silent sensors
        guard maxPower > 1e-4 else {
            return (0.0, 0.0, 0.0)
        }

        // 2. Measure out-of-band power floor (< 0.10 Hz and > 0.80 Hz)
        let oobFreqs: [Float] = [0.03, 0.05, 0.08, 0.9, 1.0, 1.2, 1.5]
        var totalOOBPower: Float = 0.0
        for f in oobFreqs {
            var sumCos: Float = 0.0
            var sumSin: Float = 0.0
            let omega = 2.0 * Float.pi * f / fs
            for t in 0..<n {
                let angle = omega * Float(t)
                let x = window[t]
                sumCos += x * cosf(angle)
                sumSin += -x * sinf(angle)
            }
            totalOOBPower += (sumCos * sumCos + sumSin * sumSin)
        }
        let avgOOBPower = totalOOBPower / Float(oobFreqs.count)

        // 3. Peak SNR in dB over out-of-band noise floor
        let snrDb = 10.0 * log10f(max(1e-6, maxPower) / max(1e-10, avgOOBPower))

        // Strict Requirement: require SNR > 6.0 dB before reporting breathing
        guard snrDb > 6.0 else {
            return (0.0, 0.0, 0.0)
        }

        // 4. Autocorrelation Analysis for Fundamental Respiration Period
        // Lags corresponding to 0.15 Hz .. 0.50 Hz -> periods 2.0s .. 6.67s
        let minLag = max(2, Int(fs / Self.highCutoffHz))     // Period for 0.50 Hz = 2.0s
        let maxLag = min(n - 2, Int(fs / Self.lowCutoffHz) + 1) // Period for 0.15 Hz = 6.67s

        var autoFreq: Float? = nil
        if maxLag > minLag && n > maxLag {
            var bestAutoCorr: Float = -Float.greatestFiniteMagnitude
            var bestLag: Int = minLag

            for lag in minLag...maxLag {
                var r: Float = 0.0
                let count = n - lag
                for t in 0..<count {
                    r += window[t] * window[t + lag]
                }
                let normR = r / Float(count)
                if normR > bestAutoCorr {
                    bestAutoCorr = normR
                    bestLag = lag
                }
            }

            if bestLag > 0 {
                autoFreq = fs / Float(bestLag)
            }
        }

        // 5. Zero-crossing Interval Analysis for Auxiliary Check
        var zeroCrossings: [Float] = []
        for i in 1..<n {
            let prev = window[i - 1]
            let curr = window[i]
            if prev <= 0 && curr > 0 {
                let delta = curr - prev
                let fraction = delta > 1e-6 ? (-prev / delta) : 0.0
                let zc = (Float(i - 1) + fraction) / fs
                zeroCrossings.append(zc)
            }
        }

        // 6. Multi-Factor Confidence Scoring
        // Base confidence from SNR (6 dB -> 30%, 15 dB -> 80%, 20+ dB -> 100%)
        var conf: Float
        if snrDb <= 6.0 {
            conf = 0.0
        } else if snrDb >= 20.0 {
            conf = 100.0
        } else {
            conf = 30.0 + ((snrDb - 6.0) / 14.0) * 70.0
        }

        // If autocorrelation fundamental period agrees with spectral peak within 25%, boost confidence
        if let af = autoFreq, abs(af - bestFreq) / bestFreq < 0.25 {
            conf = min(100.0, max(conf, 85.0))
        }

        // If zero-crossing interval agrees within 20%, boost confidence
        if zeroCrossings.count >= 2 {
            var intervals: [Float] = []
            for i in 1..<zeroCrossings.count {
                intervals.append(zeroCrossings[i] - zeroCrossings[i - 1])
            }
            let meanInterval = intervals.reduce(0, +) / Float(intervals.count)
            let zcFreq = meanInterval > 0.1 ? (1.0 / meanInterval) : 0.0
            if zcFreq >= Self.lowCutoffHz && zcFreq <= Self.highCutoffHz {
                if abs(zcFreq - bestFreq) / bestFreq < 0.20 {
                    conf = min(100.0, max(conf, 85.0))
                }
            }
        }

        let bpm = bestFreq * 60.0
        return (bestFreq, bpm, conf)
    }
}
