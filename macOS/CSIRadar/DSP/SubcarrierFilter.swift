//
//  SubcarrierFilter.swift
//  CSIRadar
//
//  OFDM Subcarrier Filtering, Vectorized Math, Masking & Outlier Removal
//  Conforms to TASK-04 specifications.
//

import Foundation
import Accelerate

/// Digital Signal Processing utilities for 64-subcarrier HT20 OFDM Wi-Fi CSI matrices.
public enum SubcarrierFilter {

    // MARK: - HT20 OFDM Subcarrier Index Definitions

    /// Active subcarrier frequency indices for 64-subcarrier 802.11n/ax HT20:
    /// Retains subcarriers -28..-1 and +1..+28 (total 56 active carriers).
    public static let activeFrequencyIndices: [Int] = {
        var list = [Int]()
        list.reserveCapacity(56)
        list.append(contentsOf: -28...(-1))
        list.append(contentsOf: 1...28)
        return list
    }()

    /// Null subcarrier frequency indices for 64-subcarrier HT20:
    /// - Guards: -32..-29 (4 carriers) and +29..+31 (3 carriers)
    /// - DC carrier: 0 (1 carrier)
    /// Total: 8 masked null carriers.
    public static let nullFrequencyIndices: [Int] = {
        var list = [Int]()
        list.reserveCapacity(8)
        list.append(contentsOf: -32...(-29))
        list.append(0)
        list.append(contentsOf: 29...31)
        return list
    }()

    /// 0-based array indices for active subcarriers in a 64-element array where array index = k + 32.
    /// Active indices: 4..31 (-28..-1) and 33..60 (+1..+28).
    public static let activeArrayIndices: [Int] = {
        var list = [Int]()
        list.reserveCapacity(56)
        list.append(contentsOf: 4...31)
        list.append(contentsOf: 33...60)
        return list
    }()

    /// 0-based array indices for null/guard/DC subcarriers in a 64-element array:
    /// Indices 0, 1, 2, 3 (-32..-29), 32 (DC 0), and 61, 62, 63 (+29..+31).
    public static let nullArrayIndices: [Int] = [0, 1, 2, 3, 32, 61, 62, 63]

    /// Determines whether a signed frequency index k (-32..+31) is active.
    @inlinable
    public static func isFrequencyIndexActive(_ k: Int) -> Bool {
        return (k >= -28 && k <= -1) || (k >= 1 && k <= 28)
    }

    /// Determines whether a 0-based array index (0..<totalSubcarriers) is active.
    @inlinable
    public static func isArrayIndexActive(_ i: Int, totalSubcarriers: Int = 64) -> Bool {
        guard totalSubcarriers == 64 else {
            // If not standard 64, exclude standard DC carrier if at midpoint
            return i != (totalSubcarriers / 2)
        }
        let k = i - 32
        return isFrequencyIndexActive(k)
    }

    // MARK: - Vectorized Amplitude & Phase Math

    /// Computes magnitude |H_k| = sqrt(I^2 + Q^2) for a single subcarrier.
    @inlinable
    public static func computeAmplitude(i: Int8, q: Int8) -> Float {
        let fI = Float(i)
        let fQ = Float(q)
        return hypotf(fI, fQ)
    }

    /// Computes phase angle phi_k = atan2(Q, I) in radians for a single subcarrier.
    @inlinable
    public static func computePhase(i: Int8, q: Int8) -> Float {
        return atan2f(Float(q), Float(i))
    }

    /// Computes both amplitude and phase for a single subcarrier.
    @inlinable
    public static func computeAmplitudeAndPhase(i: Int8, q: Int8) -> (amplitude: Float, phase: Float) {
        let fI = Float(i)
        let fQ = Float(q)
        return (hypotf(fI, fQ), atan2f(fQ, fI))
    }

    /// Vectorized computation of subcarrier amplitudes from an array of CSISubcarrier structs.
    public static func computeAmplitudes(subcarriers: [CSISubcarrier]) -> [Float] {
        let count = subcarriers.count
        guard count > 0 else { return [] }

        var amplitudes = [Float](repeating: 0, count: count)
        subcarriers.withUnsafeBufferPointer { subBuffer in
            guard let base = subBuffer.baseAddress else { return }
            for i in 0..<count {
                let s = base[i]
                amplitudes[i] = hypotf(Float(s.i), Float(s.q))
            }
        }
        return amplitudes
    }

    /// Vectorized computation of subcarrier phases from an array of CSISubcarrier structs.
    public static func computePhases(subcarriers: [CSISubcarrier]) -> [Float] {
        let count = subcarriers.count
        guard count > 0 else { return [] }

        var phases = [Float](repeating: 0, count: count)
        subcarriers.withUnsafeBufferPointer { subBuffer in
            guard let base = subBuffer.baseAddress else { return }
            for i in 0..<count {
                let s = base[i]
                phases[i] = atan2f(Float(s.q), Float(s.i))
            }
        }
        return phases
    }

    /// Vectorized computation of amplitudes from interleaved [I_0, Q_0, I_1, Q_1, ...] Int8 bytes.
    public static func computeAmplitudes(iqData: [Int8]) -> [Float] {
        let subcarrierCount = iqData.count / 2
        guard subcarrierCount > 0 else { return [] }

        var amplitudes = [Float](repeating: 0, count: subcarrierCount)
        iqData.withUnsafeBufferPointer { iqBuf in
            guard let ptr = iqBuf.baseAddress else { return }
            for idx in 0..<subcarrierCount {
                let iVal = Float(ptr[2 * idx])
                let qVal = Float(ptr[2 * idx + 1])
                amplitudes[idx] = hypotf(iVal, qVal)
            }
        }
        return amplitudes
    }

    /// Vectorized computation of phases from interleaved [I_0, Q_0, I_1, Q_1, ...] Int8 bytes.
    public static func computePhases(iqData: [Int8]) -> [Float] {
        let subcarrierCount = iqData.count / 2
        guard subcarrierCount > 0 else { return [] }

        var phases = [Float](repeating: 0, count: subcarrierCount)
        iqData.withUnsafeBufferPointer { iqBuf in
            guard let ptr = iqBuf.baseAddress else { return }
            for idx in 0..<subcarrierCount {
                let iVal = Float(ptr[2 * idx])
                let qVal = Float(ptr[2 * idx + 1])
                phases[idx] = atan2f(qVal, iVal)
            }
        }
        return phases
    }

    // MARK: - CSI Phase Unwrapping & Linear Sanitization

    /// Sum of squares of active HT20 subcarrier frequency indices:
    /// sum_{k=-28..-1, 1..28} k^2 = 2 * (28 * 29 * 57 / 6) = 15428.0
    public static let sumSquaredActiveIndices: Float = 15428.0

    /// Static pre-mapped float vector of active subcarrier frequency indices [-28..-1, 1..28].
    public static let activeMFloats: [Float] = activeFrequencyIndices.map { Float($0) }

    /// Sequential phase unwrapping along subcarrier frequency dimension:
    /// Removes 2*pi wrapping discontinuities such that |phi[k] - phi[k-1]| <= pi.
    public static func unwrapPhases(_ phases: [Float]) -> [Float] {
        guard phases.count > 1 else { return phases }
        var unwrapped = [Float](repeating: 0, count: phases.count)
        unwrapped[0] = phases[0]

        let twoPi = 2.0 * Float.pi
        for i in 1..<phases.count {
            var diff = phases[i] - phases[i - 1]
            while diff > Float.pi {
                diff -= twoPi
            }
            while diff < -Float.pi {
                diff += twoPi
            }
            unwrapped[i] = unwrapped[i - 1] + diff
        }
        return unwrapped
    }

    /// Applies Linear Phase Sanitization to remove Carrier Frequency Offset (CFO)
    /// and Sampling Frequency Offset (SFO) phase slopes and offsets.
    ///
    /// For a 64-element frame (or 56-element active vector):
    /// 1. Extracts phases for all 56 active subcarriers (indices -28..-1, 1..28).
    /// 2. Unwraps 2*pi phase discontinuities across active subcarriers.
    /// 3. Computes linear slope `a = sum(m_k * phi_k) / sum(m_k^2)` and intercept `b = mean(phi)`.
    /// 4. Computes sanitized phase `phi_hat[k] = phi[k] - a * m_k - b`.
    ///
    /// If input is 64 elements, returns a 64-element array with sanitized phases at active indices
    /// and 0.0 at null/guard/DC indices. If input is 56 elements, returns 56 sanitized active phases.
    public static func sanitizePhases(_ rawPhases: [Float]) -> [Float] {
        guard !rawPhases.isEmpty else { return [] }

        if rawPhases.count == 64 {
            // Extract 56 active subcarriers
            var activePhases = [Float](repeating: 0, count: 56)
            for (i, arrIdx) in activeArrayIndices.enumerated() {
                activePhases[i] = rawPhases[arrIdx]
            }

            let sanitizedActive = sanitizeActivePhases(activePhases)

            var output = [Float](repeating: 0.0, count: 64)
            for (i, arrIdx) in activeArrayIndices.enumerated() {
                output[arrIdx] = sanitizedActive[i]
            }
            return output
        } else if rawPhases.count == 56 {
            return sanitizeActivePhases(rawPhases)
        } else {
            // Generic array: unwrap and remove linear fit
            let unwrapped = unwrapPhases(rawPhases)
            let n = Float(unwrapped.count)
            guard n > 1 else { return unwrapped }

            let meanPhi = unwrapped.reduce(0, +) / n
            let center = (n - 1.0) / 2.0
            var sumM2: Float = 0.0
            var sumMPhi: Float = 0.0
            for (idx, p) in unwrapped.enumerated() {
                let m = Float(idx) - center
                sumM2 += m * m
                sumMPhi += m * p
            }
            let slope = sumM2 > 1e-6 ? (sumMPhi / sumM2) : 0.0
            var sanitized = [Float](repeating: 0, count: unwrapped.count)
            for (idx, p) in unwrapped.enumerated() {
                let m = Float(idx) - center
                sanitized[idx] = p - slope * m - meanPhi
            }
            return sanitized
        }
    }

    /// Sanitizes an exact 56-element active phase vector (ordered from subcarrier -28 to +28).
    public static func sanitizeActivePhases(_ activePhases: [Float]) -> [Float] {
        guard activePhases.count == 56 else {
            return sanitizePhases(activePhases)
        }

        // Step 1: Sequential 2*pi unwrapping
        let unwrapped = unwrapPhases(activePhases)

        // Step 2 & 3: Mean offset and slope
        var sumPhi: Float = 0.0
        var sumMPhi: Float = 0.0
        for i in 0..<56 {
            let p = unwrapped[i]
            sumPhi += p
            sumMPhi += activeMFloats[i] * p
        }
        let meanPhi = sumPhi / 56.0
        let slope = sumMPhi / sumSquaredActiveIndices

        // Step 4: phi_hat[k] = phi[k] - a * m_k - b
        var sanitized = [Float](repeating: 0, count: 56)
        for i in 0..<56 {
            sanitized[i] = unwrapped[i] - slope * activeMFloats[i] - meanPhi
        }
        return sanitized
    }

    /// Filters and packages a CSIRawFrame with L2-normalized amplitudes and sanitized phases.
    public static func filterFrame(_ frame: CSIRawFrame) -> CSIFilteredFrame {
        return CSIFilteredFrame(rawFrame: frame)
    }

    // MARK: - Subcarrier Masking

    /// Extracts only the active subcarriers (56 active carriers for HT20), stripping guards and DC carrier.
    public static func extractActiveSubcarriers(amplitudes: [Float]) -> [Float] {
        guard amplitudes.count == 64 else {
            // If not standard 64, return all
            return amplitudes
        }
        var active = [Float]()
        active.reserveCapacity(56)
        for idx in activeArrayIndices {
            active.append(amplitudes[idx])
        }
        return active
    }

    /// Extracts active subcarrier amplitudes from a CSIRawFrame.
    public static func extractActiveSubcarriers(frame: CSIRawFrame) -> [Float] {
        return extractActiveSubcarriers(amplitudes: frame.amplitudes)
    }

    /// Replaces null guard and DC subcarriers with `replacement` (default 0.0), maintaining 64-element array size.
    public static func maskNullSubcarriers(amplitudes: [Float], replacement: Float = 0.0) -> [Float] {
        guard amplitudes.count == 64 else { return amplitudes }
        var masked = amplitudes
        for nullIdx in nullArrayIndices {
            masked[nullIdx] = replacement
        }
        return masked
    }

    // MARK: - AGC Gain Normalization

    /// Normalizes subcarrier amplitudes by the Euclidean L2 norm of active subcarriers (unit-vector normalization).
    /// For 64-element HT20 arrays, computes the L2 norm across the 56 active subcarriers and scales active
    /// carriers such that sum(a_k^2) == 1.0, while zeroing null guard & DC subcarriers.
    /// Eliminates ESP32-C6 hardware AGC gain jumps that cause false spikes and baseline drift.
    public static func normalizeL2Amplitudes(_ amplitudes: [Float], epsilon: Float = 1e-6) -> [Float] {
        let count = amplitudes.count
        guard count > 0 else { return [] }
        var result = [Float](repeating: 0.0, count: count)

        var sumSq: Float = 0.0
        if count == 64 {
            for idx in activeArrayIndices {
                let val = amplitudes[idx]
                sumSq += val * val
            }
            let norm = sqrtf(sumSq)
            guard norm > epsilon else { return amplitudes }
            let invNorm = 1.0 / norm
            for idx in activeArrayIndices {
                result[idx] = amplitudes[idx] * invNorm
            }
            return result
        } else {
            vDSP_svesq(amplitudes, 1, &sumSq, vDSP_Length(count))
            let norm = sqrtf(sumSq)
            guard norm > epsilon else { return amplitudes }
            var invNorm = 1.0 / norm
            vDSP_vsmul(amplitudes, 1, &invNorm, &result, 1, vDSP_Length(count))
            return result
        }
    }

    /// Convenience alias for normalizeL2Amplitudes.
    @inlinable
    public static func normalizeL2(_ amplitudes: [Float], epsilon: Float = 1e-6) -> [Float] {
        return normalizeL2Amplitudes(amplitudes, epsilon: epsilon)
    }

    // MARK: - Outlier & Noise Rejection Filters

    /// Applies a 3-point median filter over a time-series or subcarrier vector:
    /// y[i] = median(x[i-1], x[i], x[i+1]).
    public static func medianFilter3(_ signal: [Float]) -> [Float] {
        let n = signal.count
        guard n >= 3 else { return signal }

        var output = [Float](repeating: 0, count: n)

        // Boundary edge 0: median(signal[0], signal[0], signal[1])
        output[0] = signal[0]

        // Interior elements
        for i in 1..<(n - 1) {
            let a = signal[i - 1]
            let b = signal[i]
            let c = signal[i + 1]
            // Fast 3-element median without allocation
            let low = min(a, b)
            let high = max(a, b)
            output[i] = max(low, min(high, c))
        }

        // Boundary edge n-1
        output[n - 1] = signal[n - 1]

        return output
    }

    /// Applies a Hampel filter for outlier detection and cleaning over a 1D signal.
    /// Replaces samples deviating by more than `thresholdMultiplier * 1.4826 * MAD` from local median.
    public static func hampelFilter(
        _ signal: [Float],
        halfWindow: Int = 1,
        thresholdMultiplier: Float = 3.0
    ) -> [Float] {
        let n = signal.count
        guard n > 2 * halfWindow else { return signal }

        var output = signal
        var window = [Float]()
        window.reserveCapacity(2 * halfWindow + 1)
        var deviations = [Float]()
        deviations.reserveCapacity(2 * halfWindow + 1)

        for i in 0..<n {
            let start = max(0, i - halfWindow)
            let end = min(n - 1, i + halfWindow)

            window.removeAll(keepingCapacity: true)
            for j in start...end {
                window.append(signal[j])
            }
            window.sort()

            let medianVal = window[window.count / 2]

            deviations.removeAll(keepingCapacity: true)
            for val in window {
                deviations.append(abs(val - medianVal))
            }
            deviations.sort()

            let mad = deviations[deviations.count / 2]
            let threshold = thresholdMultiplier * 1.4826 * mad

            if abs(signal[i] - medianVal) > threshold && threshold > 1e-6 {
                output[i] = medianVal
            }
        }

        return output
    }
}

// MARK: - Filtered CSI Frame Struct

/// Represents a processed CSI frame with L2-normalized amplitudes and sanitized phases.
public struct CSIFilteredFrame: Equatable, Sendable {
    public let rawFrame: CSIRawFrame

    /// 64-element L2-normalized amplitudes (null/guard/DC carriers zeroed).
    public let normalizedAmplitudes: [Float]

    /// 64-element raw subcarrier phases atan2(Q, I).
    public let rawPhases: [Float]

    /// 64-element sanitized phases with linear CFO/SFO slope and intercept removed.
    public let sanitizedPhases: [Float]

    /// 56-element active subcarrier normalized amplitudes.
    public let activeNormalizedAmplitudes: [Float]

    /// 56-element active subcarrier sanitized phases.
    public let activeSanitizedPhases: [Float]

    public init(rawFrame: CSIRawFrame) {
        self.rawFrame = rawFrame
        let normAmps = SubcarrierFilter.normalizeL2Amplitudes(rawFrame.amplitudes)
        let rPhases = rawFrame.phases
        let sPhases = SubcarrierFilter.sanitizePhases(rPhases)

        self.normalizedAmplitudes = normAmps
        self.rawPhases = rPhases
        self.sanitizedPhases = sPhases
        self.activeNormalizedAmplitudes = SubcarrierFilter.extractActiveSubcarriers(amplitudes: normAmps)
        self.activeSanitizedPhases = SubcarrierFilter.extractActiveSubcarriers(amplitudes: sPhases)
    }

    public init(
        rawFrame: CSIRawFrame,
        normalizedAmplitudes: [Float],
        rawPhases: [Float],
        sanitizedPhases: [Float],
        activeNormalizedAmplitudes: [Float],
        activeSanitizedPhases: [Float]
    ) {
        self.rawFrame = rawFrame
        self.normalizedAmplitudes = normalizedAmplitudes
        self.rawPhases = rawPhases
        self.sanitizedPhases = sanitizedPhases
        self.activeNormalizedAmplitudes = activeNormalizedAmplitudes
        self.activeSanitizedPhases = activeSanitizedPhases
    }
}
