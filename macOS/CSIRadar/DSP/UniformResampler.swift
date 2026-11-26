//
//  UniformResampler.swift
//  CSIRadar
//
//  Uniform Timestamp Resampling & Wi-Fi Inter-Arrival Jitter Stabilizer
//  Conforms to Tier 1 DSP specifications.
//

import Foundation

/// Represents a uniformly resampled CSI sample anchored to an exact microsecond grid.
public struct UniformResampledSample: Equatable, Sendable {
    public let timestampUs: UInt32
    public let amplitudes: [Float]
    public let phases: [Float]

    public init(timestampUs: UInt32, amplitudes: [Float], phases: [Float]) {
        self.timestampUs = timestampUs
        self.amplitudes = amplitudes
        self.phases = phases
    }
}

/// Resamples irregular Wi-Fi packet arrivals onto a microsecond-exact uniform temporal grid
/// matching the active CSI rate (e.g., 20 Hz -> 50,000 µs, 50 Hz -> 20,000 µs, 100 Hz -> 10,000 µs).
///
/// Features:
/// - Safe 32-bit unsigned microsecond wrap-around math (`tNow &- tPrev`).
/// - Linear interpolation for both amplitudes and phase vectors.
/// - Circular phase unwrapping during interpolation across +/- pi boundaries.
/// - 500 ms dropout guard: pauses or link disruptions cleanly re-anchor the grid without ramps.
/// - Rolling inter-arrival jitter estimation (ms) for RF health diagnostics.
public final class UniformResampler: @unchecked Sendable {

    // MARK: - Configuration & Public State

    /// Target output grid rate in Hz (e.g. 20, 50, 100).
    public private(set) var targetRateHz: Double

    /// Nominal microsecond duration between grid samples: 1,000,000 / targetRateHz.
    public private(set) var gridIntervalUs: UInt32

    /// Rolling exponential moving average of inter-arrival packet jitter in milliseconds.
    public var rollingJitterMs: Double {
        lock.withLock { _rollingJitterMs }
    }

    /// Total count of uniformly resampled output samples emitted.
    public var totalResampledCount: UInt64 {
        lock.withLock { _totalResampledCount }
    }

    // MARK: - Internal State

    private var _rollingJitterMs: Double = 0.0
    private var _totalResampledCount: UInt64 = 0

    private var prevTimestampUs: UInt32?
    private var prevAmplitudes: [Float] = []
    private var prevPhases: [Float] = []

    private var nextGridTickUs: UInt32 = 0
    private var isGridActive: Bool = false

    private let lock = NSLock()

    // MARK: - Initialization

    public init(targetRateHz: Double = 20.0) {
        let validRate = max(1.0, min(200.0, targetRateHz))
        self.targetRateHz = validRate
        self.gridIntervalUs = UInt32(max(1.0, round(1_000_000.0 / validRate)))
    }

    // MARK: - Rate & Lifecycle Control

    /// Dynamically reconfigures the target resampling rate and resets grid synchronization.
    public func setTargetRate(rateHz: Double) {
        lock.lock()
        defer { lock.unlock() }

        let validRate = max(1.0, min(200.0, rateHz))
        guard abs(validRate - targetRateHz) > 0.5 else { return }

        self.targetRateHz = validRate
        self.gridIntervalUs = UInt32(max(1.0, round(1_000_000.0 / validRate)))
        resetGridLocked()
    }

    /// Resets the temporal grid and clears historical interpolation anchors.
    public func reset() {
        lock.lock()
        resetGridLocked()
        _rollingJitterMs = 0.0
        lock.unlock()
    }

    private func resetGridLocked() {
        prevTimestampUs = nil
        prevAmplitudes.removeAll(keepingCapacity: true)
        prevPhases.removeAll(keepingCapacity: true)
        isGridActive = false
        nextGridTickUs = 0
    }

    // MARK: - Ingestion & Resampling

    /// Ingests an incoming CSI packet arrival with 32-bit microsecond timestamp.
    /// Emits zero, one, or multiple uniformly spaced samples matching the target grid.
    public func feed(
        timestampUs: UInt32,
        amplitudes: [Float],
        phases: [Float]
    ) -> [UniformResampledSample] {
        lock.lock()
        defer { lock.unlock() }

        guard let pTime = prevTimestampUs else {
            // First frame: anchor the grid
            prevTimestampUs = timestampUs
            prevAmplitudes = amplitudes
            prevPhases = phases
            nextGridTickUs = timestampUs &+ gridIntervalUs
            isGridActive = true
            return []
        }

        // Unsigned wrapping delta handles 32-bit timer rollover every ~71.5 minutes
        let deltaUs = timestampUs &- pTime

        // Guard: Gap > 500 ms (500,000 µs) indicates link dropout, radio pause, or reconnection
        if deltaUs > 500_000 {
            prevTimestampUs = timestampUs
            prevAmplitudes = amplitudes
            prevPhases = phases
            nextGridTickUs = timestampUs &+ gridIntervalUs
            isGridActive = true
            return []
        }

        // Duplicate or out-of-order frame: ignore
        guard deltaUs > 0 else {
            return []
        }

        // Update rolling packet arrival jitter (ms)
        let actualDtMs = Double(deltaUs) / 1000.0
        let nominalDtMs = 1000.0 / targetRateHz
        let instantJitter = abs(actualDtMs - nominalDtMs)
        _rollingJitterMs = (_rollingJitterMs == 0.0) ? instantJitter : (0.95 * _rollingJitterMs + 0.05 * instantJitter)

        var resampledSamples: [UniformResampledSample] = []
        let deltaUsF = Float(deltaUs)
        let nAmps = min(amplitudes.count, prevAmplitudes.count)
        let nPhases = min(phases.count, prevPhases.count)

        // Generate all uniform grid ticks that fall strictly between pTime and timestampUs
        // Using wrapping subtraction: if tick is between pTime and timestampUs:
        // (nextGridTickUs &- pTime) > 0 and (timestampUs &- nextGridTickUs) <= deltaUs
        while (nextGridTickUs &- pTime) > 0 && (timestampUs &- nextGridTickUs) <= deltaUs {
            let offsetUs = nextGridTickUs &- pTime
            if offsetUs > deltaUs {
                break
            }

            let alpha = Float(offsetUs) / deltaUsF
            let oneMinusAlpha = 1.0 - alpha

            // Linear interpolation of subcarrier amplitudes
            var interpAmps = [Float](repeating: 0, count: nAmps)
            for i in 0..<nAmps {
                interpAmps[i] = oneMinusAlpha * prevAmplitudes[i] + alpha * amplitudes[i]
            }

            // Circular/linear interpolation of subcarrier phases
            var interpPhases = [Float](repeating: 0, count: nPhases)
            for i in 0..<nPhases {
                var pDiff = phases[i] - prevPhases[i]
                if pDiff > Float.pi {
                    pDiff -= 2.0 * Float.pi
                } else if pDiff < -Float.pi {
                    pDiff += 2.0 * Float.pi
                }
                interpPhases[i] = prevPhases[i] + alpha * pDiff
            }

            resampledSamples.append(UniformResampledSample(
                timestampUs: nextGridTickUs,
                amplitudes: interpAmps,
                phases: interpPhases
            ))
            _totalResampledCount += 1
            nextGridTickUs = nextGridTickUs &+ gridIntervalUs
        }

        prevTimestampUs = timestampUs
        prevAmplitudes = amplitudes
        prevPhases = phases

        return resampledSamples
    }

    /// Convenience feed method accepting UInt64 microsecond timestamp.
    public func feed(
        timestampUs: UInt64,
        amplitudes: [Float],
        phases: [Float]
    ) -> [UniformResampledSample] {
        return feed(
            timestampUs: UInt32(timestampUs & 0xFFFFFFFF),
            amplitudes: amplitudes,
            phases: phases
        )
    }

    /// Convenience feed method accepting CSIRawFrame directly.
    public func feed(frame: CSIRawFrame) -> [UniformResampledSample] {
        return feed(
            timestampUs: frame.timestampUs,
            amplitudes: frame.normalizedAmplitudes,
            phases: frame.sanitizedPhases
        )
    }
}
