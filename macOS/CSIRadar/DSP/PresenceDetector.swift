//
//  PresenceDetector.swift
//  CSIRadar
//
//  Human Presence State Machine & Motion / Static Occupancy Engine
//  Conforms to TASK-04 specifications.
//

import Foundation

/// Presence states recognized by the RF perception engine.
public enum PresenceState: String, CaseIterable, Equatable, Sendable {
    case empty          = "empty"
    case occupiedStatic = "occupiedStatic"
    case motionActive   = "motionActive"
}

/// Real-time presence detection engine based on normalized subcarrier variance (motion)
/// and static centroid attenuation baseline shift (occupancy).
public final class PresenceDetector: @unchecked Sendable {

    // MARK: - Configuration Thresholds

    /// Normalized variance threshold above which motion is triggered (default: 3.0).
    public var motionVarianceThreshold: Float = 3.0

    /// Relative baseline attenuation shift threshold above which static occupancy is triggered (default: 0.15).
    public var occupancyShiftThreshold: Float = 0.15

    /// Sensitivity tuning multiplier (0.25x to 3.0x, default: 1.0).
    /// Scales enter/exit thresholds inversely: higher sensitivity lowers detection barriers.
    public var sensitivity: Float = 1.0

    /// Schmitt-trigger hysteresis ratio: exit threshold is hysteresisFactor * enter threshold (default: 0.70).
    public var hysteresisFactor: Float = 0.70

    /// Minimum dwell hold frames before demoting from motion/occupancy state (default: 8 frames).
    public var holdFrames: Int = 8

    /// Number of recent frames used for short-term motion variance calculation (default: 10).
    public var motionWindowSize: Int = 10

    /// Number of recent frames used for occupancy centroid baseline shift calculation (default: 30).
    public var occupancyWindowSize: Int = 30

    /// Top-K subcarrier indices selected for weighted presence analysis (15–20 subcarriers).
    public var selectedSubcarrierIndices: [Int] = []

    /// Inverse noise floor weights for subcarriers: 1 / (sigma_k + epsilon).
    public var subcarrierWeights: [Float] = []

    // MARK: - Advanced Tier 1 Settings

    /// Whether to fuse sanitized CSI phase variation with amplitude variation (default: true).
    public var isPhaseFusionEnabled: Bool = true

    /// Phase contribution weight to composite presence metrics (default: 0.30 = 30% phase, 70% amplitude).
    public var phaseFusionWeight: Float = 0.30

    /// Whether slow-drift adaptive baseline tracking is enabled during empty room conditions (default: true).
    public var isAdaptiveBaselineEnabled: Bool = true

    /// Strict standard deviation floor to prevent variance collapse during prolonged quiet periods (default: 0.005).
    public var sigmaFloor: Float = 0.005

    /// Active sampling rate in Hz used to scale the adaptive baseline time constant (default: 20.0 Hz).
    public var sampleRateHz: Float = 20.0

    // MARK: - Live Engine State

    private var _state: PresenceState = .empty
    private var _currentMotionMetric: Float = 0.0
    private var _currentOccupancyMetric: Float = 0.0
    private var holdCount: Int = 0

    public private(set) var baselineMean: [Float] = []
    public private(set) var baselineStdDev: [Float] = []
    public private(set) var baselinePhaseMean: [Float] = []
    public private(set) var baselinePhaseStdDev: [Float] = []

    /// Number of consecutive empty frames satisfying the clean room condition.
    public private(set) var emptyDwellFrames: Int = 0

    // Rolling circular window of recent frames: [frameIndex][subcarrierIndex]
    private var recentFrames: [[Float]] = []
    private var recentPhases: [[Float]] = []
    private let maxHistoryFrames: Int = 100

    private let lock = NSLock()

    // MARK: - Initialization

    /// Initializes a presence detector with baseline profile and optional custom thresholds.
    public init(
        baselineMean: [Float] = [],
        baselineStdDev: [Float] = [],
        baselinePhaseMean: [Float] = [],
        baselinePhaseStdDev: [Float] = [],
        motionVarianceThreshold: Float = 3.0,
        occupancyShiftThreshold: Float = 0.15,
        sensitivity: Float = 1.0,
        sampleRateHz: Float = 20.0
    ) {
        self.baselineMean = baselineMean
        self.baselineStdDev = baselineStdDev
        self.baselinePhaseMean = baselinePhaseMean
        self.baselinePhaseStdDev = baselinePhaseStdDev
        self.motionVarianceThreshold = motionVarianceThreshold
        self.occupancyShiftThreshold = occupancyShiftThreshold
        self.sensitivity = sensitivity
        self.sampleRateHz = sampleRateHz
        self.recentFrames.reserveCapacity(maxHistoryFrames)
        self.recentPhases.reserveCapacity(maxHistoryFrames)

        if !baselineStdDev.isEmpty {
            updateWeightsAndSelection(stdDev: baselineStdDev)
        }
    }

    private func updateWeightsAndSelection(stdDev: [Float]) {
        let eps: Float = 1e-4
        let weights = stdDev.map { 1.0 / ($0 + eps) }
        self.subcarrierWeights = weights
        let activeCandidates = (stdDev.count == 64) ? SubcarrierFilter.activeArrayIndices : Array(0..<stdDev.count)
        let sorted = activeCandidates.sorted { (weights.indices.contains($0) ? weights[$0] : 0) > (weights.indices.contains($1) ? weights[$1] : 0) }
        let topK = min(20, sorted.count)
        self.selectedSubcarrierIndices = Array(sorted.prefix(topK))
    }

    // MARK: - Public State Accessors

    /// Current room presence state.
    public var state: PresenceState {
        lock.withLock { _state }
    }

    /// Latest computed motion metric (Var_norm).
    public var currentMotionMetric: Float {
        lock.withLock { _currentMotionMetric }
    }

    /// Latest computed occupancy metric (Delta_mu_shift).
    public var currentOccupancyMetric: Float {
        lock.withLock { _currentOccupancyMetric }
    }

    /// Updates baseline parameters from a completed AutoCalibrator instance.
    public func configure(from calibrator: AutoCalibrator) {
        lock.lock()
        self.baselineMean = calibrator.baselineMean
        self.baselineStdDev = calibrator.baselineStdDev
        self.baselinePhaseMean = calibrator.baselinePhaseMean
        self.baselinePhaseStdDev = calibrator.baselinePhaseStdDev
        self.selectedSubcarrierIndices = calibrator.topSubcarrierIndices
        self.subcarrierWeights = calibrator.subcarrierWeights
        lock.unlock()
    }

    /// Updates baseline parameters directly.
    public func configure(
        baselineMean: [Float],
        baselineStdDev: [Float],
        baselinePhaseMean: [Float] = [],
        baselinePhaseStdDev: [Float] = []
    ) {
        lock.lock()
        self.baselineMean = baselineMean
        self.baselineStdDev = baselineStdDev
        self.baselinePhaseMean = baselinePhaseMean
        self.baselinePhaseStdDev = baselinePhaseStdDev
        updateWeightsAndSelection(stdDev: baselineStdDev)
        lock.unlock()
    }

    /// Resets the detector state and clears history buffers.
    public func reset() {
        lock.lock()
        _state = .empty
        _currentMotionMetric = 0.0
        _currentOccupancyMetric = 0.0
        holdCount = 0
        emptyDwellFrames = 0
        recentFrames.removeAll(keepingCapacity: true)
        recentPhases.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    // MARK: - Frame Ingestion & State Machine

    /// Ingests a raw CSI frame and transitions the state machine with AGC L2 normalization and phase sanitization.
    @discardableResult
    public func process(_ frame: CSIRawFrame) -> PresenceState {
        let normAmps = SubcarrierFilter.normalizeL2Amplitudes(frame.amplitudes)
        if isPhaseFusionEnabled && !baselinePhaseMean.isEmpty {
            return process(amplitudes: normAmps, phases: SubcarrierFilter.sanitizePhases(frame.phases))
        } else {
            return process(amplitudes: normAmps, phases: [])
        }
    }

    /// Ingests an amplitude array and optional sanitized phase array, updating metrics and state.
    @discardableResult
    public func process(amplitudes: [Float], phases: [Float] = []) -> PresenceState {
        lock.lock()
        defer { lock.unlock() }

        // Maintain rolling history
        recentFrames.append(amplitudes)
        if recentFrames.count > maxHistoryFrames {
            recentFrames.removeFirst(recentFrames.count - maxHistoryFrames)
        }

        if !phases.isEmpty {
            recentPhases.append(phases)
            if recentPhases.count > maxHistoryFrames {
                recentPhases.removeFirst(recentPhases.count - maxHistoryFrames)
            }
        }

        // Need at least 2 frames to compute variance
        guard recentFrames.count >= 2, !baselineMean.isEmpty, !baselineStdDev.isEmpty else {
            _currentMotionMetric = 0.0
            _currentOccupancyMetric = 0.0
            return _state
        }

        let numSubcarriers = amplitudes.count
        // Use Top-K subcarriers if available, else active array indices
        let activeIndices: [Int]
        if !selectedSubcarrierIndices.isEmpty {
            activeIndices = selectedSubcarrierIndices.filter { $0 < numSubcarriers && $0 < baselineMean.count }
        } else if numSubcarriers == 64 {
            let active = SubcarrierFilter.activeArrayIndices.filter { $0 < baselineMean.count }
            activeIndices = (active.count > 20) ? Array(active.prefix(20)) : active
        } else {
            activeIndices = Array(0..<min(20, min(numSubcarriers, baselineMean.count)))
        }

        guard !activeIndices.isEmpty else { return _state }

        // --- 1. Compute Short-Term Amplitude Motion & Occupancy Metrics ---
        let motionWindowCount = min(recentFrames.count, max(2, motionWindowSize))
        let motionSlice = recentFrames.suffix(motionWindowCount)
        let mCountF = Float(motionWindowCount)

        var totalWeightedVarianceAmp: Float = 0.0
        var totalMotionWeightAmp: Float = 0.0

        for k in activeIndices {
            guard k < baselineMean.count, k < baselineStdDev.count else { continue }
            let sigma = baselineStdDev[k]
            let sigmaSq = max(sigma * sigma, 1e-4) // Prevent divide-by-zero
            let w = (k < subcarrierWeights.count) ? subcarrierWeights[k] : (1.0 / (sigma + 1e-4))

            var winSum: Float = 0.0
            var winSumSq: Float = 0.0
            for frame in motionSlice {
                if k < frame.count {
                    let val = frame[k]
                    winSum += val
                    winSumSq += val * val
                }
            }
            let sampleVar = max(0.0, (winSumSq - (winSum * winSum) / mCountF) / max(1.0, mCountF - 1.0))
            let normVar = sampleVar / sigmaSq

            totalWeightedVarianceAmp += w * normVar
            totalMotionWeightAmp += w
        }

        let varNormAmp = totalMotionWeightAmp > 0 ? (totalWeightedVarianceAmp / totalMotionWeightAmp) : 0.0

        let occWindowCount = min(recentFrames.count, max(2, occupancyWindowSize))
        let occSlice = recentFrames.suffix(occWindowCount)
        let occCountF = Float(occWindowCount)

        var totalWeightedShiftAmp: Float = 0.0
        var totalOccWeightAmp: Float = 0.0

        for k in activeIndices {
            guard k < baselineMean.count else { continue }
            let mu = baselineMean[k]
            guard mu > 1e-4 else { continue }
            let sigma = (k < baselineStdDev.count) ? baselineStdDev[k] : 1.0
            let w = (k < subcarrierWeights.count) ? subcarrierWeights[k] : (1.0 / (sigma + 1e-4))

            var winSum: Float = 0.0
            for frame in occSlice {
                if k < frame.count {
                    winSum += frame[k]
                }
            }
            let winMean = winSum / occCountF
            let relShift = abs(winMean - mu) / mu

            totalWeightedShiftAmp += w * relShift
            totalOccWeightAmp += w
        }

        let deltaMuAmp = totalOccWeightAmp > 0 ? (totalWeightedShiftAmp / totalOccWeightAmp) : 0.0

        // --- 2. Compute Sanitized Phase Metrics & Apply Phase Fusion ---
        var varNorm = varNormAmp
        var deltaMu = deltaMuAmp

        let canFusePhase = isPhaseFusionEnabled &&
            recentPhases.count >= 2 &&
            !baselinePhaseMean.isEmpty &&
            !baselinePhaseStdDev.isEmpty

        if canFusePhase {
            let pMotionSlice = recentPhases.suffix(motionWindowCount)
            let pOccSlice = recentPhases.suffix(occWindowCount)

            var totalWeightedVariancePhase: Float = 0.0
            var totalMotionWeightPhase: Float = 0.0
            var totalWeightedShiftPhase: Float = 0.0
            var totalOccWeightPhase: Float = 0.0

            for k in activeIndices {
                guard k < baselinePhaseMean.count, k < baselinePhaseStdDev.count else { continue }
                let pSigma = baselinePhaseStdDev[k]
                let pSigmaSq = max(pSigma * pSigma, 1e-4)
                let w = (k < subcarrierWeights.count) ? subcarrierWeights[k] : (1.0 / (pSigma + 1e-4))

                var pWinSum: Float = 0.0
                var pWinSumSq: Float = 0.0
                for pFrame in pMotionSlice {
                    if k < pFrame.count {
                        let val = pFrame[k]
                        pWinSum += val
                        pWinSumSq += val * val
                    }
                }
                let pSampleVar = max(0.0, (pWinSumSq - (pWinSum * pWinSum) / mCountF) / max(1.0, mCountF - 1.0))
                let pNormVar = pSampleVar / pSigmaSq

                totalWeightedVariancePhase += w * pNormVar
                totalMotionWeightPhase += w

                // Phase occupancy shift
                var pOccSum: Float = 0.0
                for pFrame in pOccSlice {
                    if k < pFrame.count {
                        pOccSum += pFrame[k]
                    }
                }
                let pOccMean = pOccSum / occCountF
                let pBaseMean = baselinePhaseMean[k]
                let pShift = abs(pOccMean - pBaseMean)

                totalWeightedShiftPhase += w * pShift
                totalOccWeightPhase += w
            }

            let varNormPhase = totalMotionWeightPhase > 0 ? (totalWeightedVariancePhase / totalMotionWeightPhase) : 0.0
            let deltaMuPhase = totalOccWeightPhase > 0 ? (totalWeightedShiftPhase / totalOccWeightPhase) : 0.0

            let clampedW = max(0.0, min(1.0, phaseFusionWeight))
            varNorm = (1.0 - clampedW) * varNormAmp + clampedW * varNormPhase
            deltaMu = (1.0 - clampedW) * deltaMuAmp + clampedW * deltaMuPhase
        }

        _currentMotionMetric = varNorm
        _currentOccupancyMetric = deltaMu

        // --- 3. Schmitt-Trigger State Machine with Hysteresis & Dwell Hold ---
        let clampedSensitivity = max(0.25, min(3.0, sensitivity))
        let enterMotionThreshold = motionVarianceThreshold / clampedSensitivity
        let exitMotionThreshold = enterMotionThreshold * hysteresisFactor

        let enterOccupancyThreshold = occupancyShiftThreshold / clampedSensitivity
        let exitOccupancyThreshold = enterOccupancyThreshold * hysteresisFactor

        switch _state {
        case .motionActive:
            if varNorm >= exitMotionThreshold {
                holdCount = holdFrames
                _state = .motionActive
            } else if holdCount > 0 {
                holdCount -= 1
                _state = .motionActive
            } else {
                // Demote from motion: check static occupancy before empty
                if deltaMu >= exitOccupancyThreshold {
                    _state = .occupiedStatic
                    holdCount = holdFrames
                } else {
                    _state = .empty
                }
            }

        case .occupiedStatic:
            if varNorm >= enterMotionThreshold {
                _state = .motionActive
                holdCount = holdFrames
            } else if deltaMu >= exitOccupancyThreshold {
                holdCount = holdFrames
                _state = .occupiedStatic
            } else if holdCount > 0 {
                holdCount -= 1
                _state = .occupiedStatic
            } else {
                _state = .empty
            }

        case .empty:
            if varNorm >= enterMotionThreshold {
                _state = .motionActive
                holdCount = holdFrames
            } else if deltaMu >= enterOccupancyThreshold {
                _state = .occupiedStatic
                holdCount = holdFrames
            } else {
                _state = .empty
            }
        }

        // --- 4. Gated Adaptive Slow-Drift Baseline (Clutter Rejection) ---
        if isAdaptiveBaselineEnabled {
            if _state == .empty && varNorm < (0.4 * enterMotionThreshold) {
                emptyDwellFrames += 1
                let minEmptyDwell = max(5, Int(5.0 * sampleRateHz))
                if emptyDwellFrames >= minEmptyDwell {
                    // Slow Exponential Moving Average (time constant ~20 seconds)
                    let alpha = max(0.0001, min(0.05, 1.0 / (20.0 * sampleRateHz)))
                    let oneMinusAlpha = 1.0 - alpha

                    for k in activeIndices {
                        guard k < amplitudes.count, k < baselineMean.count, k < baselineStdDev.count else { continue }
                        let amp = amplitudes[k]
                        let oldMean = baselineMean[k]
                        let newMean = oneMinusAlpha * oldMean + alpha * amp
                        baselineMean[k] = newMean

                        let absDiff = abs(amp - newMean)
                        let oldSigma = baselineStdDev[k]
                        let newSigma = max(sigmaFloor, oneMinusAlpha * oldSigma + alpha * 1.2533 * absDiff)
                        baselineStdDev[k] = newSigma
                    }

                    if !phases.isEmpty && !baselinePhaseMean.isEmpty && !baselinePhaseStdDev.isEmpty {
                        for k in activeIndices {
                            guard k < phases.count, k < baselinePhaseMean.count, k < baselinePhaseStdDev.count else { continue }
                            let ph = phases[k]
                            let oldPMean = baselinePhaseMean[k]
                            let newPMean = oneMinusAlpha * oldPMean + alpha * ph
                            baselinePhaseMean[k] = newPMean

                            let absPDiff = abs(ph - newPMean)
                            let oldPSigma = baselinePhaseStdDev[k]
                            let newPSigma = max(sigmaFloor, oneMinusAlpha * oldPSigma + alpha * 1.2533 * absPDiff)
                            baselinePhaseStdDev[k] = newPSigma
                        }
                    }
                }
            } else if _state != .empty {
                // Strictly freeze baseline during .occupiedStatic and .motionActive!
                emptyDwellFrames = 0
            } else if varNorm >= (0.4 * enterMotionThreshold) {
                // Non-empty disturbance: reset empty dwell
                emptyDwellFrames = 0
            }
        }

        return _state
    }
}
