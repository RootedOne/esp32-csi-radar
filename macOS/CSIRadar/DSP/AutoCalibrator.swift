//
//  AutoCalibrator.swift
//  CSIRadar
//
//  Empty-Room RF Baseline Auto-Calibration Engine
//  Conforms to TASK-04 specifications.
//

import Foundation

/// Auto-calibration engine that establishes an empty-room RF baseline profile across N consecutive frames.
/// Computes per-subcarrier mean amplitude (mu_k), standard deviation (sigma_k), and noise floor (NF_k).
public final class AutoCalibrator: @unchecked Sendable {
    public let targetFrames: Int

    private var _sampleCount: Int = 0
    private var _isCalibrated: Bool = false
    private var _baselineMean: [Float] = []
    private var _baselineStdDev: [Float] = []
    private var _baselinePhaseMean: [Float] = []
    private var _baselinePhaseStdDev: [Float] = []
    private var _noiseFloor: [Float] = []
    private var _topSubcarrierIndices: [Int] = []
    private var _subcarrierWeights: [Float] = []

    // Frame accumulation buffer: [frameIndex][subcarrierIndex]
    private var accumulatedAmplitudes: [[Float]] = []
    private var accumulatedPhases: [[Float]] = []
    private let lock = NSLock()

    /// Initializes calibrator with a target frame count (default: 200 frames).
    public init(targetFrames: Int = 200) {
        precondition(targetFrames >= 2, "targetFrames must be at least 2 for standard deviation calculation")
        self.targetFrames = targetFrames
        self.accumulatedAmplitudes.reserveCapacity(targetFrames)
        self.accumulatedPhases.reserveCapacity(targetFrames)
    }

    /// Whether baseline calibration has completed.
    public var isCalibrated: Bool {
        lock.withLock { _isCalibrated }
    }

    /// Number of calibration frames ingested so far.
    public var sampleCount: Int {
        lock.withLock { _sampleCount }
    }

    /// Progress indicator from 0.0 to 1.0.
    public var calibrationProgress: Float {
        lock.withLock { min(Float(_sampleCount) / Float(targetFrames), 1.0) }
    }

    /// Per-subcarrier mean amplitude across the baseline window.
    public var baselineMean: [Float] {
        lock.withLock { _baselineMean }
    }

    /// Per-subcarrier standard deviation across the baseline window.
    public var baselineStdDev: [Float] {
        lock.withLock { _baselineStdDev }
    }

    /// Per-subcarrier mean sanitized phase across the baseline window.
    public var baselinePhaseMean: [Float] {
        lock.withLock { _baselinePhaseMean }
    }

    /// Per-subcarrier standard deviation of sanitized phase across the baseline window.
    public var baselinePhaseStdDev: [Float] {
        lock.withLock { _baselinePhaseStdDev }
    }

    /// Static noise floor threshold: NF_k = mu_k + 2.5 * sigma_k.
    public var noiseFloor: [Float] {
        lock.withLock { _noiseFloor }
    }

    /// Top 15–20 most responsive / stable subcarrier indices ranked by inverse noise floor.
    public var topSubcarrierIndices: [Int] {
        lock.withLock { _topSubcarrierIndices }
    }

    /// Inverse noise floor weights: 1 / (sigma_k + epsilon) for each subcarrier.
    public var subcarrierWeights: [Float] {
        lock.withLock { _subcarrierWeights }
    }

    /// Ingests a raw CSI frame into the calibration accumulator with AGC L2 normalization and phase sanitization.
    public func feed(_ frame: CSIRawFrame) {
        feed(
            amplitudes: SubcarrierFilter.normalizeL2Amplitudes(frame.amplitudes),
            phases: SubcarrierFilter.sanitizePhases(frame.phases)
        )
    }

    /// Ingests arrays of subcarrier amplitudes and optional sanitized phases into the accumulator.
    public func feed(amplitudes: [Float], phases: [Float] = []) {
        lock.lock()
        guard !_isCalibrated else {
            lock.unlock()
            return
        }

        accumulatedAmplitudes.append(amplitudes)
        if !phases.isEmpty {
            accumulatedPhases.append(phases)
        }
        _sampleCount += 1

        if _sampleCount >= targetFrames {
            computeBaselineLocked()
            _isCalibrated = true
        }
        lock.unlock()
    }

    /// Resets calibration state and clears accumulated data.
    public func reset() {
        lock.lock()
        _sampleCount = 0
        _isCalibrated = false
        _baselineMean.removeAll()
        _baselineStdDev.removeAll()
        _baselinePhaseMean.removeAll()
        _baselinePhaseStdDev.removeAll()
        _noiseFloor.removeAll()
        _topSubcarrierIndices.removeAll()
        _subcarrierWeights.removeAll()
        accumulatedAmplitudes.removeAll(keepingCapacity: true)
        accumulatedPhases.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    /// Manually sets baseline parameters (useful for persistent storage loading or testing).
    public func setManualBaseline(
        mean: [Float],
        stdDev: [Float],
        phaseMean: [Float] = [],
        phaseStdDev: [Float] = []
    ) {
        precondition(mean.count == stdDev.count, "Mean and StdDev arrays must have identical length")
        lock.lock()
        _baselineMean = mean
        _baselineStdDev = stdDev
        _baselinePhaseMean = phaseMean
        _baselinePhaseStdDev = phaseStdDev
        _noiseFloor = zip(mean, stdDev).map { mu, sigma in mu + 2.5 * sigma }

        let eps: Float = 1e-4
        let weights = stdDev.map { 1.0 / ($0 + eps) }
        _subcarrierWeights = weights
        let activeCandidates = (mean.count == 64) ? SubcarrierFilter.activeArrayIndices : Array(0..<mean.count)
        let sorted = activeCandidates.sorted { (weights.indices.contains($0) ? weights[$0] : 0) > (weights.indices.contains($1) ? weights[$1] : 0) }
        let topK = min(20, sorted.count)
        _topSubcarrierIndices = Array(sorted.prefix(topK))

        _sampleCount = targetFrames
        _isCalibrated = true
        lock.unlock()
    }

    // MARK: - Internal Computation

    private func computeBaselineLocked() {
        guard let first = accumulatedAmplitudes.first else { return }
        let numSubcarriers = first.count
        let n = Float(_sampleCount)
        guard n > 1 else { return }

        var means = [Float](repeating: 0, count: numSubcarriers)
        var variances = [Float](repeating: 0, count: numSubcarriers)

        // Step 1: Compute per-subcarrier mean: mu_k = (1/N) * sum(H_k)
        for frameAmps in accumulatedAmplitudes {
            let limit = min(numSubcarriers, frameAmps.count)
            for k in 0..<limit {
                means[k] += frameAmps[k]
            }
        }
        for k in 0..<numSubcarriers {
            means[k] /= n
        }

        // Step 2: Compute sample variance: sigma_k^2 = (1/(N-1)) * sum((H_k - mu_k)^2)
        for frameAmps in accumulatedAmplitudes {
            let limit = min(numSubcarriers, frameAmps.count)
            for k in 0..<limit {
                let diff = frameAmps[k] - means[k]
                variances[k] += diff * diff
            }
        }

        var stdDevs = [Float](repeating: 0, count: numSubcarriers)
        var floors = [Float](repeating: 0, count: numSubcarriers)
        var weights = [Float](repeating: 0, count: numSubcarriers)
        let eps: Float = 1e-4

        let divisor = n - 1.0
        for k in 0..<numSubcarriers {
            let s = sqrt(variances[k] / divisor)
            stdDevs[k] = s
            floors[k] = means[k] + 2.5 * s
            weights[k] = 1.0 / (s + eps)
        }

        _baselineMean = means
        _baselineStdDev = stdDevs
        _noiseFloor = floors
        _subcarrierWeights = weights

        // Step 3: Compute phase baseline if phases were accumulated
        if !accumulatedPhases.isEmpty, let firstPhase = accumulatedPhases.first {
            let pCount = firstPhase.count
            var pMeans = [Float](repeating: 0, count: pCount)
            for framePhases in accumulatedPhases {
                let limit = min(pCount, framePhases.count)
                for k in 0..<limit {
                    pMeans[k] += framePhases[k]
                }
            }
            for k in 0..<pCount {
                pMeans[k] /= n
            }

            var pVars = [Float](repeating: 0, count: pCount)
            for framePhases in accumulatedPhases {
                let limit = min(pCount, framePhases.count)
                for k in 0..<limit {
                    let diff = framePhases[k] - pMeans[k]
                    pVars[k] += diff * diff
                }
            }
            var pStdDevs = [Float](repeating: 0, count: pCount)
            for k in 0..<pCount {
                pStdDevs[k] = sqrtf(pVars[k] / divisor)
            }
            _baselinePhaseMean = pMeans
            _baselinePhaseStdDev = pStdDevs
        }

        let activeCandidates = (numSubcarriers == 64) ? SubcarrierFilter.activeArrayIndices : Array(0..<numSubcarriers)
        let sorted = activeCandidates.sorted { weights[$0] > weights[$1] }
        let topK = min(20, sorted.count)
        _topSubcarrierIndices = Array(sorted.prefix(topK))
    }
}
