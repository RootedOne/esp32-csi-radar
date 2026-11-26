//
//  RadarSweepViewModel.swift
//  CSIRadar
//
//  Display View Model & Decoupled 60 FPS Visualization Synchronizer
//  Conforms to TASK-05 specifications.
//

import Foundation
import SwiftUI
import Combine

// MARK: - Supporting Data Structures

/// Represents a detected radar activity blip positioned on the polar radar canvas.
public struct RadarBlip: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let angle: Double      // Azimuth angle in radians [0, 2*pi)
    public let distance: Double   // Normalized radial distance [0.0, 1.0] (0m to 4m)
    public let intensity: Double  // Normalized motion perturbation intensity [0.0, 1.0]
    public let timestamp: Date
    public var decay: Double      // Phosphor decay factor: starts at 1.0, fades to 0.0

    public init(
        id: UUID = UUID(),
        angle: Double,
        distance: Double,
        intensity: Double,
        timestamp: Date = Date(),
        decay: Double = 1.0
    ) {
        self.id = id
        self.angle = angle
        self.distance = distance
        self.intensity = intensity
        self.timestamp = timestamp
        self.decay = decay
    }
}

/// Classification of subcarriers in 64-subcarrier HT20 OFDM standard.
public enum SubcarrierClassification: Sendable, Equatable {
    case activeData
    case pilot
    case nullGuardOrDC
}

/// A point in the 15-second rolling subcarrier variance history.
public struct VarianceHistoryPoint: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let variance: Float

    public init(id: UUID = UUID(), timestamp: Date = Date(), variance: Float) {
        self.id = id
        self.timestamp = timestamp
        self.variance = variance
    }
}

/// Peak marker point in the respiratory oscilloscope trace.
public struct BreathingPeakMarker: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let index: Int
    public let value: Float
    public let isPeak: Bool // true for inhalation crest, false for exhalation trough

    public init(id: UUID = UUID(), index: Int, value: Float, isPeak: Bool) {
        self.id = id
        self.index = index
        self.value = value
        self.isPeak = isPeak
    }
}

// MARK: - RadarSweepViewModel

/// MainActor View Model coordinating 60 FPS UI rendering while decoupling 100 Hz background DSP ingestion.
@MainActor
public final class RadarSweepViewModel: ObservableObject {

    // MARK: - Published Display State

    /// Continuous radar beam sweep angle in radians [0, 2*pi).
    @Published public private(set) var sweepAngle: Double = 0.0

    /// Rotation period in seconds per 360-degree sweep revolution (default: 2.5s).
    @Published public var sweepPeriod: Double = 2.5

    /// Active activity blips persisting and decaying on the radar canvas.
    @Published public private(set) var blips: [RadarBlip] = []

    /// Current live subcarrier amplitudes across all 64 subcarriers.
    @Published public private(set) var amplitudes: [Float] = [Float](repeating: 0, count: 64)

    /// Empty-room baseline mean amplitudes ($\mu_k$).
    @Published public private(set) var baselineMean: [Float] = []

    /// Empty-room baseline standard deviations ($\sigma_k$).
    @Published public private(set) var baselineStdDev: [Float] = []

    /// Baseline upper envelope threshold ($\mu_k + 2\sigma_k$).
    @Published public private(set) var baselineUpperBound: [Float] = []

    /// Baseline lower envelope threshold ($\max(0, \mu_k - 2\sigma_k)$).
    @Published public private(set) var baselineLowerBound: [Float] = []

    /// Rolling 15-second history of composite motion variance points.
    @Published public private(set) var varianceHistory: [VarianceHistoryPoint] = []

    /// Latest computed motion metric ($Var_{norm}$).
    @Published public private(set) var currentMotionMetric: Float = 0.0

    /// Motion trigger threshold (from PresenceDetector, default: 3.0).
    @Published public private(set) var motionThreshold: Float = 3.0

    /// Latest computed static occupancy metric ($\Delta\mu_{shift}$).
    @Published public private(set) var currentOccupancyMetric: Float = 0.0

    /// Static occupancy trigger threshold (default: 0.15).
    @Published public private(set) var occupancyThreshold: Float = 0.15

    /// Current room presence state (.empty, .occupiedStatic, .motionActive).
    @Published public private(set) var presenceState: PresenceState = .empty

    /// Bandpass-filtered respiratory waveform samples (0.15–0.50 Hz).
    @Published public private(set) var breathingWaveform: [Float] = []

    /// Detected inhalation/exhalation peak markers for oscilloscope display.
    @Published public private(set) var breathingPeaks: [BreathingPeakMarker] = []

    /// Estimated breathing rate in Breaths Per Minute (RPM / BPM).
    @Published public private(set) var breathingRateBPM: Float = 0.0

    /// Respiration signal confidence percentage (0% to 100%).
    @Published public private(set) var breathingConfidence: Float = 0.0

    /// Dominant respiration frequency in Hz.
    @Published public private(set) var dominantFrequencyHz: Float = 0.0

    /// Presence & breathing status description badge.
    @Published public private(set) var breathingStatusText: String = "ROOM EMPTY"

    /// Baseline calibration completion status.
    @Published public private(set) var isCalibrated: Bool = false

    /// Baseline calibration progress (0.0 to 1.0).
    @Published public private(set) var calibrationProgress: Float = 0.0

    /// Measured incoming CSI frame ingestion rate in Hz.
    @Published public private(set) var frameRateHz: Double = 0.0

    // MARK: - Pipeline Dependencies

    public let frameBuffer: CSIFrameBuffer
    public let calibrator: AutoCalibrator
    public let presenceDetector: PresenceDetector
    public let breathingDetector: BreathingDetector
    public let uniformResampler: UniformResampler
    public let pcaDenoiser: PCADenoiser

    // MARK: - Published Advanced DSP Pipeline State (Tier 1)

    /// Whether to fuse sanitized CSI phase variation with amplitude variation.
    @Published public var isPhaseFusionEnabled: Bool = true {
        didSet {
            presenceDetector.isPhaseFusionEnabled = isPhaseFusionEnabled
        }
    }

    /// Whether sliding-window PCA denoising and common-mode rejection is active.
    @Published public var isPCADenoisingEnabled: Bool = true

    /// Whether slow-drift adaptive baseline tracking is enabled during empty room conditions.
    @Published public var isAdaptiveBaselineEnabled: Bool = true {
        didSet {
            presenceDetector.isAdaptiveBaselineEnabled = isAdaptiveBaselineEnabled
        }
    }

    /// Uniform resampler output grid rate in Hz.
    @Published public private(set) var resamplerRateHz: Double = 20.0

    /// Rolling inter-arrival packet jitter in milliseconds.
    @Published public private(set) var packetJitterMs: Double = 0.0

    // MARK: - Internal Concurrency & Staging State

    private let stagingLock = NSLock()
    private var stagedLatestAmplitudes: [Float] = [Float](repeating: 0, count: 64)
    private var stagedPresenceState: PresenceState = .empty
    private var stagedMotionMetric: Float = 0.0
    private var stagedOccupancyMetric: Float = 0.0
    private var stagedRateBPM: Float = 0.0
    private var stagedConfidence: Float = 0.0
    private var stagedDominantHz: Float = 0.0
    private var stagedWaveform: [Float] = []
    private var stagedIsCalibrated: Bool = false
    private var stagedProgress: Float = 0.0
    private var stagedBaselineMean: [Float] = []
    private var stagedBaselineStdDev: [Float] = []
    private var stagedResamplerRate: Double = 20.0
    private var stagedPacketJitter: Double = 0.0
    private var stagedFrameCount: Int = 0
    private var hasNewStagedData: Bool = false

    private var lastDisplayUpdateTime: Date = Date()
    private var lastBlipSpawnTime: Date = Date.distantPast
    private var frameRateWindowStart: Date = Date()
    private var framesReceivedInWindow: Int = 0

    private var displayTimer: Timer?

    // MARK: - Initialization & Lifecycle

    public init(
        frameBuffer: CSIFrameBuffer = CSIFrameBuffer(capacity: 1000),
        calibrator: AutoCalibrator = AutoCalibrator(targetFrames: 200),
        presenceDetector: PresenceDetector = PresenceDetector(),
        breathingDetector: BreathingDetector = BreathingDetector(),
        uniformResampler: UniformResampler = UniformResampler(targetRateHz: 20.0),
        pcaDenoiser: PCADenoiser = PCADenoiser(topK: 20, windowDurationSec: 3.0),
        startTimer: Bool = true
    ) {
        self.frameBuffer = frameBuffer
        self.calibrator = calibrator
        self.presenceDetector = presenceDetector
        self.breathingDetector = breathingDetector
        self.uniformResampler = uniformResampler
        self.pcaDenoiser = pcaDenoiser
        self.motionThreshold = presenceDetector.motionVarianceThreshold
        self.occupancyThreshold = presenceDetector.occupancyShiftThreshold

        self.presenceDetector.isPhaseFusionEnabled = self.isPhaseFusionEnabled
        self.presenceDetector.isAdaptiveBaselineEnabled = self.isAdaptiveBaselineEnabled

        if startTimer {
            startThrottledUpdates()
        }
    }

    deinit {
        displayTimer?.invalidate()
    }

    // MARK: - 60 FPS Throttling & Display Clock

    /// Starts the 60 FPS UI display update timer on @MainActor.
    public func startThrottledUpdates(targetFPS: Double = 60.0) {
        displayTimer?.invalidate()
        let interval = 1.0 / max(10.0, min(120.0, targetFPS))
        lastDisplayUpdateTime = Date()
        displayTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickDisplayUpdate()
            }
        }
    }

    /// Stops the display update timer.
    public func stopThrottledUpdates() {
        displayTimer?.invalidate()
        displayTimer = nil
    }

    // MARK: - Ingestion (Called from any thread at up to 100 Hz)

    /// Ingests a raw CSI frame from background transport queues without blocking the UI.
    public func ingestFrame(_ frame: CSIRawFrame) {
        // Step 1: Thread-safe storage in frame buffer
        frameBuffer.append(frame)

        // Step 2: Auto-Calibration baseline accumulation
        if !calibrator.isCalibrated {
            calibrator.feed(frame)
            if calibrator.isCalibrated {
                presenceDetector.configure(from: calibrator)
            }
        }

        // Dynamically track incoming frame rate on resampler and presence detector
        if frame.csiRateHz > 0 && abs(Double(frame.csiRateHz) - uniformResampler.targetRateHz) > 0.5 {
            uniformResampler.setTargetRate(rateHz: Double(frame.csiRateHz))
            presenceDetector.sampleRateHz = Float(frame.csiRateHz)
        }

        // Filter / sanitize incoming frame
        let filtered = frame.filteredFrame
        let normAmps = filtered.normalizedAmplitudes
        let sanitizedPhases = filtered.sanitizedPhases

        // Step 3: Uniform Timestamp Resampling
        let resampledSamples = uniformResampler.feed(
            timestampUs: UInt32(frame.timestampUs & 0xFFFFFFFF),
            amplitudes: normAmps,
            phases: sanitizedPhases
        )
        let currentJitterMs = uniformResampler.rollingJitterMs

        // Step 4: Presence detection processing
        var pState: PresenceState = presenceDetector.state
        if calibrator.isCalibrated {
            pState = presenceDetector.process(
                amplitudes: normAmps,
                phases: isPhaseFusionEnabled ? sanitizedPhases : []
            )
        } else {
            pState = .empty
        }

        // Step 5: Respiratory processing with optional PCA denoising
        if isPCADenoisingEnabled {
            let topIndices = !presenceDetector.selectedSubcarrierIndices.isEmpty
                ? presenceDetector.selectedSubcarrierIndices
                : SubcarrierFilter.activeArrayIndices
            let kValues = topIndices.prefix(20).map { normAmps.indices.contains($0) ? normAmps[$0] : 0.0 }
            _ = pcaDenoiser.process(subcarrierValues: Array(kValues), samplingRateHz: uniformResampler.targetRateHz)
        }

        let targetRate = Float(uniformResampler.targetRateHz)
        let breathRes: (bpm: Float, confidence: Float)?
        if !resampledSamples.isEmpty {
            var lastRes: (bpm: Float, confidence: Float)? = nil
            for sample in resampledSamples {
                lastRes = breathingDetector.process(amplitudes: sample.amplitudes, rateHz: targetRate, presenceState: pState)
            }
            breathRes = lastRes
        } else {
            breathRes = breathingDetector.process(amplitudes: normAmps, rateHz: targetRate, presenceState: pState)
        }

        // Step 6: Stage computed metrics atomically for next 60 FPS display tick
        stagingLock.lock()
        stagedLatestAmplitudes = frame.amplitudes
        stagedPresenceState = pState
        stagedMotionMetric = presenceDetector.currentMotionMetric
        stagedOccupancyMetric = presenceDetector.currentOccupancyMetric
        if let res = breathRes {
            stagedRateBPM = res.bpm
            stagedConfidence = res.confidence
        }
        stagedDominantHz = breathingDetector.dominantFrequencyHz
        stagedWaveform = breathingDetector.filteredWaveform
        stagedIsCalibrated = calibrator.isCalibrated
        stagedProgress = calibrator.calibrationProgress
        stagedBaselineMean = calibrator.baselineMean
        stagedBaselineStdDev = calibrator.baselineStdDev
        stagedResamplerRate = uniformResampler.targetRateHz
        stagedPacketJitter = currentJitterMs
        stagedFrameCount += 1
        hasNewStagedData = true
        stagingLock.unlock()
    }

    // MARK: - MainActor Display Update

    /// Synchronously flushes staging buffer and advances animation by `dt` seconds.
    /// Used by display timer and deterministic unit tests.
    public func updateDisplayNow(dt: Double = 1.0 / 60.0) {
        applyDisplayTick(dt: dt)
    }

    private func tickDisplayUpdate() {
        let now = Date()
        let dt = now.timeIntervalSince(lastDisplayUpdateTime)
        lastDisplayUpdateTime = now
        // Clamp dt to reasonable bounds to prevent jumps during frame drops or app pause
        let clampedDt = min(max(dt, 0.001), 0.2)
        applyDisplayTick(dt: clampedDt)
    }

    private func applyDisplayTick(dt: Double) {
        let now = Date()

        // 1. Snapshot staging data under lock
        let snapshot: (
            amps: [Float],
            state: PresenceState,
            motion: Float,
            occupancy: Float,
            bpm: Float,
            conf: Float,
            dominantHz: Float,
            wave: [Float],
            calibrated: Bool,
            prog: Float,
            bMean: [Float],
            bStd: [Float],
            resamplerRate: Double,
            packetJitter: Double,
            framesDelta: Int,
            hasData: Bool
        )

        stagingLock.lock()
        snapshot = (
            stagedLatestAmplitudes,
            stagedPresenceState,
            stagedMotionMetric,
            stagedOccupancyMetric,
            stagedRateBPM,
            stagedConfidence,
            stagedDominantHz,
            stagedWaveform,
            stagedIsCalibrated,
            stagedProgress,
            stagedBaselineMean,
            stagedBaselineStdDev,
            stagedResamplerRate,
            stagedPacketJitter,
            stagedFrameCount,
            hasNewStagedData
        )
        stagedFrameCount = 0
        hasNewStagedData = false
        stagingLock.unlock()

        // 2. Measure incoming frame rate
        framesReceivedInWindow += snapshot.framesDelta
        let elapsedFrameRateTime = now.timeIntervalSince(frameRateWindowStart)
        if elapsedFrameRateTime >= 0.5 {
            frameRateHz = Double(framesReceivedInWindow) / elapsedFrameRateTime
            framesReceivedInWindow = 0
            frameRateWindowStart = now
        }

        // 3. Update continuous radar sweep angle
        let angularVelocity = (2.0 * .pi) / max(0.1, sweepPeriod)
        sweepAngle = (sweepAngle + angularVelocity * dt).truncatingRemainder(dividingBy: 2.0 * .pi)
        if sweepAngle < 0 {
            sweepAngle += 2.0 * .pi
        }

        // 4. Update and decay existing blips
        var updatedBlips: [RadarBlip] = []
        updatedBlips.reserveCapacity(blips.count)
        let decayStep = dt / max(0.1, sweepPeriod)

        for var blip in blips {
            blip.decay -= decayStep
            if blip.decay > 0.0 {
                updatedBlips.append(blip)
            }
        }

        // 5. Blip spawning based on RF perturbations & cluster variance
        if snapshot.state == .motionActive && snapshot.motion > motionThreshold {
            let timeSinceLastBlip = now.timeIntervalSince(lastBlipSpawnTime)
            if timeSinceLastBlip >= 0.08 { // throttle blip generation to ~12 blips/sec
                lastBlipSpawnTime = now

                // Identify peak subcarrier perturbation
                var peakCarrierIdx = 32
                var maxDeviation: Float = 0.0
                let amps = snapshot.amps
                let means = snapshot.bMean

                if !means.isEmpty && amps.count == means.count {
                    for idx in SubcarrierFilter.activeArrayIndices {
                        let dev = abs(amps[idx] - means[idx])
                        if dev > maxDeviation {
                            maxDeviation = dev
                            peakCarrierIdx = idx
                        }
                    }
                } else if !amps.isEmpty {
                    for idx in SubcarrierFilter.activeArrayIndices {
                        if amps[idx] > maxDeviation {
                            maxDeviation = amps[idx]
                            peakCarrierIdx = idx
                        }
                    }
                }

                // Spatial projection:
                // Radial distance mapped to motion metric and localized attenuation
                let normMotion = min(1.0, max(0.0, (snapshot.motion - motionThreshold) / 10.0))
                let projectedDistance = 0.20 + 0.70 * Double(normMotion)

                // Azimuth angle: swept beam angle with offset derived from carrier frequency cluster
                let clusterOffset = (Double(peakCarrierIdx - 32) / 32.0) * (Double.pi / 4.0)
                var blipAngle = (sweepAngle + clusterOffset).truncatingRemainder(dividingBy: 2.0 * .pi)
                if blipAngle < 0 { blipAngle += 2.0 * .pi }

                let blipIntensity = Double(min(1.0, max(0.3, snapshot.motion / (motionThreshold * 3.0))))

                let newBlip = RadarBlip(
                    angle: blipAngle,
                    distance: min(0.95, max(0.15, projectedDistance)),
                    intensity: blipIntensity,
                    timestamp: now,
                    decay: 1.0
                )
                updatedBlips.append(newBlip)
            }
        }
        blips = updatedBlips

        // 6. Update Subcarrier Amplitudes & Baseline Envelopes
        if snapshot.hasData || !snapshot.amps.isEmpty {
            amplitudes = snapshot.amps
        }

        isCalibrated = snapshot.calibrated
        calibrationProgress = snapshot.prog

        if snapshot.calibrated && !snapshot.bMean.isEmpty && !snapshot.bStd.isEmpty {
            baselineMean = snapshot.bMean
            baselineStdDev = snapshot.bStd
            baselineUpperBound = zip(snapshot.bMean, snapshot.bStd).map { mu, sigma in mu + 2.0 * sigma }
            baselineLowerBound = zip(snapshot.bMean, snapshot.bStd).map { mu, sigma in max(0.0, mu - 2.0 * sigma) }
        }

        // 7. Update Presence State & Rolling 15-Second Variance History
        presenceState = snapshot.state
        currentMotionMetric = snapshot.motion
        currentOccupancyMetric = snapshot.occupancy
        motionThreshold = presenceDetector.motionVarianceThreshold
        occupancyThreshold = presenceDetector.occupancyShiftThreshold

        // Append to rolling history
        varianceHistory.append(VarianceHistoryPoint(timestamp: now, variance: snapshot.motion))

        // Purge points older than 15.0 seconds
        let cutoffTime = now.addingTimeInterval(-15.0)
        if let firstValidIdx = varianceHistory.firstIndex(where: { $0.timestamp >= cutoffTime }) {
            if firstValidIdx > 0 {
                varianceHistory.removeSubrange(0..<firstValidIdx)
            }
        } else {
            varianceHistory.removeAll(keepingCapacity: true)
        }

        // 8. Update Respiratory Oscilloscope Waveform & Peak Markers
        breathingWaveform = snapshot.wave
        breathingRateBPM = snapshot.bpm
        breathingConfidence = snapshot.conf
        dominantFrequencyHz = snapshot.dominantHz

        // Compute peak markers across recent waveform
        breathingPeaks = detectWaveformPeaks(snapshot.wave)

        // 9. Update Presence Status Text Badge (strictly requires occupiedStatic for breathing)
        if snapshot.state == .motionActive {
            breathingStatusText = "ACTIVE MOTION"
        } else if snapshot.state == .occupiedStatic && snapshot.conf >= 40.0 {
            breathingStatusText = "BREATHING DETECTED"
        } else if snapshot.state == .occupiedStatic {
            breathingStatusText = "OCCUPIED STATIC"
        } else {
            breathingStatusText = "ROOM EMPTY"
        }

        // 10. Update Advanced DSP Telemetry
        resamplerRateHz = snapshot.resamplerRate
        packetJitterMs = snapshot.packetJitter
    }

    /// Resets the RF baseline calibration and clears presence and breathing detector states.
    public func reZeroBaseline() {
        calibrator.reset()
        presenceDetector.reset()
        breathingDetector.reset()
        uniformResampler.reset()
        pcaDenoiser.reset()
        stagingLock.lock()
        stagedIsCalibrated = false
        stagedProgress = 0.0
        stagedBaselineMean.removeAll()
        stagedBaselineStdDev.removeAll()
        stagedPresenceState = .empty
        stagedMotionMetric = 0.0
        stagedOccupancyMetric = 0.0
        stagedRateBPM = 0.0
        stagedConfidence = 0.0
        stagedWaveform.removeAll()
        stagedPacketJitter = 0.0
        stagingLock.unlock()
        isCalibrated = false
        calibrationProgress = 0.0
        baselineMean.removeAll()
        baselineStdDev.removeAll()
        baselineUpperBound.removeAll()
        baselineLowerBound.removeAll()
        presenceState = .empty
        currentMotionMetric = 0.0
        currentOccupancyMetric = 0.0
        breathingRateBPM = 0.0
        breathingConfidence = 0.0
        breathingWaveform.removeAll()
        packetJitterMs = 0.0
        breathingStatusText = "CALIBRATING BASELINE..."
    }

    // MARK: - Peak Detection Helper

    private func detectWaveformPeaks(_ wave: [Float]) -> [BreathingPeakMarker] {
        let count = wave.count
        guard count >= 5 else { return [] }

        var markers: [BreathingPeakMarker] = []
        // Look for local extrema with minimum amplitude excursion
        let minProminence: Float = 0.05

        for i in 2..<(count - 2) {
            let prev2 = wave[i - 2]
            let prev1 = wave[i - 1]
            let curr = wave[i]
            let next1 = wave[i + 1]
            let next2 = wave[i + 2]

            // Inhalation peak (local maximum)
            if curr > prev1 && curr > prev2 && curr > next1 && curr > next2 && curr > minProminence {
                markers.append(BreathingPeakMarker(index: i, value: curr, isPeak: true))
            }
            // Exhalation trough (local minimum)
            else if curr < prev1 && curr < prev2 && curr < next1 && curr < next2 && curr < -minProminence {
                markers.append(BreathingPeakMarker(index: i, value: curr, isPeak: false))
            }
        }
        return markers
    }

    // MARK: - Subcarrier Classification Static Utility

    /// Classifies an array index (0..63) according to 802.11 HT20 OFDM standard.
    /// Pilot tones: k in {-21, -7, +7, +21} -> array indices 11, 25, 39, 53.
    /// Null / DC: array indices 0..3 (-32..-29), 32 (DC 0), 61..63 (+29..+31).
    /// Active data: all other indices.
    nonisolated public static func classifySubcarrier(index: Int) -> SubcarrierClassification {
        if SubcarrierFilter.nullArrayIndices.contains(index) {
            return .nullGuardOrDC
        }
        let pilotIndices = [11, 25, 39, 53]
        if pilotIndices.contains(index) {
            return .pilot
        }
        return .activeData
    }
}
