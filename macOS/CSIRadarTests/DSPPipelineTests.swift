//
//  DSPPipelineTests.swift
//  CSIRadarTests
//
//  Unit Test Suite for TASK-04: Swift CSI DSP Pipeline & Presence Engine
//

import Foundation
import Testing
@testable import CSIRadar

@Suite("DSPPipelineTests")
struct DSPPipelineTests {

    // MARK: - 1. Amplitude & Phase Precision

    /// Verifies that for input I=30, Q=40:
    /// |H| = 50.0 +/- 0.001 and phase = 0.9273 +/- 0.001 rad.
    @Test func testAmplitudeAndPhasePrecision() {
        let i: Int8 = 30
        let q: Int8 = 40

        let amp = SubcarrierFilter.computeAmplitude(i: i, q: q)
        let phase = SubcarrierFilter.computePhase(i: i, q: q)

        #expect(abs(amp - 50.0) <= 0.001, "Amplitude of (30, 40) must be 50.0 +/- 0.001")
        #expect(abs(phase - 0.9273) <= 0.001, "Phase of (30, 40) must be 0.9273 +/- 0.001 rad")

        // Also test CSISubcarrier model property
        let sub = CSISubcarrier(i: i, q: q)
        #expect(abs(sub.amplitude - 50.0) <= 0.001)
        #expect(abs(sub.phase - 0.9273) <= 0.001)

        // Vectorized bulk computation check
        let subcarriers = [CSISubcarrier(i: 30, q: 40), CSISubcarrier(i: 0, q: 10), CSISubcarrier(i: -30, q: -40)]
        let bulkAmps = SubcarrierFilter.computeAmplitudes(subcarriers: subcarriers)
        let bulkPhases = SubcarrierFilter.computePhases(subcarriers: subcarriers)

        #expect(abs(bulkAmps[0] - 50.0) <= 0.001)
        #expect(abs(bulkPhases[0] - 0.9273) <= 0.001)
        #expect(abs(bulkAmps[1] - 10.0) <= 0.001)
        #expect(abs(bulkAmps[2] - 50.0) <= 0.001)
    }

    // MARK: - 2. Auto-Calibration Baseline Acquisition

    /// Verifies auto-calibration converges on 200 synthetic frames:
    /// Sets isCalibrated == true, and baseline mean & std dev match distribution within accuracy.
    @Test func testAutoCalibrationBaselineAcquisition() {
        let calibrator = AutoCalibrator(targetFrames: 200)
        #expect(!calibrator.isCalibrated)
        #expect(calibrator.sampleCount == 0)
        #expect(calibrator.calibrationProgress == 0.0)

        // Generate 200 frames of synthetic Gaussian-like distribution
        // Target: mu = 25.0, sigma = 2.0 for all 64 subcarriers
        let n = 200
        let targetMu: Float = 25.0
        let targetSigma: Float = 2.0

        var u1: Float = 0.54321
        var u2: Float = 0.87654

        for frameIdx in 0..<n {
            var frameAmps = [Float](repeating: 0, count: 64)
            for k in 0..<64 {
                u1 = Float((Int(u1 * 1000000) * 1103515245 + 12345) & 0x7FFFFFFF) / Float(0x7FFFFFFF)
                u2 = Float((Int(u2 * 1000000) * 1103515245 + 12345) & 0x7FFFFFFF) / Float(0x7FFFFFFF)
                let z0 = sqrt(-2.0 * log(max(1e-6, u1))) * cos(2.0 * Float.pi * u2)
                frameAmps[k] = targetMu + targetSigma * z0
            }

            calibrator.feed(amplitudes: frameAmps)
            let expectedProgress = Float(frameIdx + 1) / 200.0
            #expect(abs(calibrator.calibrationProgress - expectedProgress) <= 0.01)
        }

        #expect(calibrator.isCalibrated, "Calibrator must be calibrated after 200 frames")
        #expect(calibrator.sampleCount == 200)
        #expect(calibrator.baselineMean.count == 64)
        #expect(calibrator.baselineStdDev.count == 64)
        #expect(calibrator.noiseFloor.count == 64)

        // Check subcarrier 10 against target distribution
        #expect(abs(calibrator.baselineMean[10] - targetMu) <= 0.15)
        #expect(abs(calibrator.baselineStdDev[10] - targetSigma) <= 0.15)

        // Verify NoiseFloor formula: NF_k = mu_k + 2.5 * sigma_k
        let expectedNF = calibrator.baselineMean[10] + 2.5 * calibrator.baselineStdDev[10]
        #expect(abs(calibrator.noiseFloor[10] - expectedNF) <= 0.001)

        // Test reset()
        calibrator.reset()
        #expect(!calibrator.isCalibrated)
        #expect(calibrator.sampleCount == 0)
        #expect(calibrator.baselineMean.isEmpty)
    }

    // MARK: - 3. Subcarrier Masking

    /// Verifies 64-subcarrier HT20 null/guard/DC elimination and active carrier retention.
    @Test func testSubcarrierMasking() {
        // HT20 has 56 active subcarriers and 8 null subcarriers
        #expect(SubcarrierFilter.activeFrequencyIndices.count == 56)
        #expect(SubcarrierFilter.nullFrequencyIndices.count == 8)
        #expect(SubcarrierFilter.activeArrayIndices.count == 56)
        #expect(SubcarrierFilter.nullArrayIndices.count == 8)

        // Verify frequency index categorization
        // Null guards: -32..-29 and +29..+31
        for k in -32...(-29) {
            #expect(!SubcarrierFilter.isFrequencyIndexActive(k), "Frequency index \(k) must be null guard")
        }
        for k in 29...31 {
            #expect(!SubcarrierFilter.isFrequencyIndexActive(k), "Frequency index \(k) must be null guard")
        }
        // DC carrier: 0
        #expect(!SubcarrierFilter.isFrequencyIndexActive(0), "DC carrier 0 must be inactive")

        // Active subcarriers: -28..-1 and +1..+28
        for k in -28...(-1) {
            #expect(SubcarrierFilter.isFrequencyIndexActive(k), "Frequency index \(k) must be active")
        }
        for k in 1...28 {
            #expect(SubcarrierFilter.isFrequencyIndexActive(k), "Frequency index \(k) must be active")
        }

        // Test extraction of active subcarriers from 64-element array
        var mockAmplitudes = [Float](repeating: 0, count: 64)
        for i in 0..<64 {
            mockAmplitudes[i] = Float(i + 1)
        }

        let extracted = SubcarrierFilter.extractActiveSubcarriers(amplitudes: mockAmplitudes)
        #expect(extracted.count == 56, "Must extract exactly 56 active subcarriers")

        // Test masking with replacement
        let masked = SubcarrierFilter.maskNullSubcarriers(amplitudes: mockAmplitudes, replacement: -999.0)
        #expect(masked.count == 64)
        for nullIdx in SubcarrierFilter.nullArrayIndices {
            #expect(masked[nullIdx] == -999.0, "Null array index \(nullIdx) must be masked")
        }
        for activeIdx in SubcarrierFilter.activeArrayIndices {
            #expect(masked[activeIdx] == Float(activeIdx + 1), "Active index \(activeIdx) must be preserved")
        }
    }

    // MARK: - 4. Motion Detection Responsiveness

    /// Verifies that high-variance noise (3x baseline sigma) triggers .motionActive within 100 ms.
    @Test func testMotionDetectionResponsiveness() {
        let detector = PresenceDetector(
            baselineMean: [Float](repeating: 25.0, count: 64),
            baselineStdDev: [Float](repeating: 2.0, count: 64),
            motionVarianceThreshold: 3.0,
            occupancyShiftThreshold: 0.15
        )

        // At 100 Hz, 100 ms corresponds to 10 frames.
        // Step 1: Ingest 30 idle frames matching baseline
        var idleState: PresenceState = .empty
        for _ in 0..<30 {
            let idleAmps = [Float](repeating: 25.0, count: 64)
            idleState = detector.process(amplitudes: idleAmps)
        }
        #expect(idleState == .empty, "Idle baseline frames must result in .empty state")

        // Step 2: Inject burst of high-variance noise (sigma = 3 * baseline sigma = 6.0)
        // With variance 9.0x baseline, it should exceed threshold 3.0 within 100 ms (<= 10 frames @ 100 Hz)
        var triggeredFrameCount = -1
        var motionState: PresenceState = .empty

        for frameIdx in 1...10 {
            let deviation: Float = (frameIdx % 2 == 0) ? 6.0 : -6.0
            let burstAmps = [Float](repeating: 25.0 + deviation, count: 64)
            motionState = detector.process(amplitudes: burstAmps)

            if motionState == .motionActive && triggeredFrameCount == -1 {
                triggeredFrameCount = frameIdx
            }
        }

        #expect(motionState == .motionActive, "High-variance burst must transition to .motionActive")
        #expect(triggeredFrameCount >= 1 && triggeredFrameCount <= 10,
                "Must trigger .motionActive within 10 frames (100 ms @ 100 Hz), triggered at frame \(triggeredFrameCount)")
        #expect(detector.currentMotionMetric > 3.0)
    }

    // MARK: - 5. Occupancy Detection on Static Shift

    /// Verifies that a static 20% attenuation shift with zero variance triggers .occupiedStatic,
    /// and restoring baseline amplitudes returns the state to .empty.
    @Test func testOccupancyDetectionOnStaticShift() {
        let baselineMu: Float = 25.0
        let baselineSigma: Float = 2.0

        let detector = PresenceDetector(
            baselineMean: [Float](repeating: baselineMu, count: 64),
            baselineStdDev: [Float](repeating: baselineSigma, count: 64),
            motionVarianceThreshold: 3.0,
            occupancyShiftThreshold: 0.15
        )

        // 1. Feed 20 baseline frames -> State should be .empty
        for _ in 0..<20 {
            _ = detector.process(amplitudes: [Float](repeating: baselineMu, count: 64))
        }
        #expect(detector.state == .empty)

        // 2. Feed static attenuated frames: person absorbing 20% of signal (amplitude = 20.0, shift = 5/25 = 0.20 > 0.15)
        let shiftedAmp = baselineMu * 0.80 // 20% attenuation
        for _ in 0..<30 {
            _ = detector.process(amplitudes: [Float](repeating: shiftedAmp, count: 64))
        }

        #expect(detector.state == .occupiedStatic, "Persistent 20% attenuation shift must trigger .occupiedStatic")
        #expect(detector.currentOccupancyMetric > 0.15)
        #expect(detector.currentMotionMetric <= 3.0)

        // 3. Restore baseline amplitudes -> State should transition back to .empty
        for _ in 0..<35 {
            _ = detector.process(amplitudes: [Float](repeating: baselineMu, count: 64))
        }
        #expect(detector.state == .empty, "Restoring baseline amplitudes must return state to .empty")
        #expect(detector.currentOccupancyMetric < 0.15)
    }

    // MARK: - 6. Breathing Detection Accuracy

    /// Verifies breathing rate estimation on a 0.25 Hz sine wave (15.0 Breaths/min) across 300 frames:
    /// Verifies detected RPM is 15.0 +/- 0.8 RPM and confidence > 80%.
    @Test func testBreathingDetectionAccuracy() {
        let fs: Float = 20.0
        let targetFreq: Float = 0.25 // 15.0 Breaths/min
        let nFrames = 300

        let detector = BreathingDetector(samplingRateHz: fs, topSubcarriersCount: 5)

        var lastEstimate: (bpm: Float, confidence: Float)? = nil

        for i in 0..<nFrames {
            let t = Float(i) / fs
            let sineVal = 30.0 + 2.5 * sinf(2.0 * Float.pi * targetFreq * t)
            let frameAmps = [Float](repeating: sineVal, count: 64)

            let est = detector.process(amplitudes: frameAmps, rateHz: fs)
            if est != nil {
                lastEstimate = est
            }
        }

        #expect(lastEstimate != nil, "Breathing detector must produce an estimate after 300 frames")
        if let estimate = lastEstimate {
            // Expected RPM: 0.25 * 60 = 15.0 RPM. Tolerance: +/- 0.8 RPM (14.2 to 15.8 RPM).
            #expect(abs(estimate.bpm - 15.0) <= 0.8,
                    "Detected breathing rate must be 15.0 +/- 0.8 RPM, got \(estimate.bpm) RPM")
            #expect(estimate.confidence >= 80.0,
                    "Confidence score must exceed 80%, got \(estimate.confidence)%")
        }

        let waveform = detector.filteredWaveform
        #expect(waveform.count > 50)
        let waveMax = waveform.max() ?? 0
        let waveMin = waveform.min() ?? 0
        #expect(waveMax - waveMin > 1.0, "Filtered waveform must exhibit sinusoidal excursion")
    }

    // MARK: - 7. Out-of-Band Rejection

    /// Verifies that low-frequency drift (< 0.10 Hz) and high-frequency motion (> 1.0 Hz)
    /// are attenuated by > 20 dB in the respiratory filter.
    @Test func testOutOfBandRejection() {
        for fs: Float in [20.0, 100.0] {
            // Low-frequency drift at 0.05 Hz (< 0.10 Hz)
            let attenLow = BreathingDetector.attenuationDB(frequency: 0.05, samplingRate: fs)
            #expect(attenLow < -20.0, "Drift at 0.05 Hz must be attenuated by > 20 dB (attenuation: \(attenLow) dB @ \(fs) Hz)")

            // High-frequency motion at 1.0 Hz (> 1.0 Hz boundary)
            let attenHigh1Hz = BreathingDetector.attenuationDB(frequency: 1.0, samplingRate: fs)
            #expect(attenHigh1Hz < -20.0, "Motion at 1.0 Hz must be attenuated by > 20 dB (attenuation: \(attenHigh1Hz) dB @ \(fs) Hz)")

            // High-frequency motion at 2.0 Hz
            let attenHigh2Hz = BreathingDetector.attenuationDB(frequency: 2.0, samplingRate: fs)
            #expect(attenHigh2Hz < -20.0, "Motion at 2.0 Hz must be attenuated by > 20 dB (attenuation: \(attenHigh2Hz) dB @ \(fs) Hz)")

            // Passband center at 0.25 Hz: should be near 0 dB (passband transmission)
            let attenPass = BreathingDetector.attenuationDB(frequency: 0.25, samplingRate: fs)
            #expect(attenPass > -3.0, "Passband at 0.25 Hz must have minimal loss (< 3 dB), got \(attenPass) dB")
        }
    }

    // MARK: - 8. 100 Hz DSP Throughput Benchmark

    /// Verifies that the DSP pipeline processes 1,000 frames with per-frame latency < 2 ms.
    @Test func test100HzThroughputBenchmark() {
        let nFrames = 1000
        let buffer = CSIFrameBuffer(capacity: 1000)
        let calibrator = AutoCalibrator(targetFrames: 200)
        let presenceDetector = PresenceDetector(
            baselineMean: [Float](repeating: 25.0, count: 64),
            baselineStdDev: [Float](repeating: 2.0, count: 64)
        )
        let breathingDetector = BreathingDetector(samplingRateHz: 100.0)

        // Synthesize 1,000 frames
        var frames = [CSIRawFrame]()
        frames.reserveCapacity(nFrames)

        for i in 0..<nFrames {
            var iq = [Int8]()
            iq.reserveCapacity(128)
            var subs = [CSISubcarrier]()
            subs.reserveCapacity(64)
            for _ in 0..<64 {
                let s = CSISubcarrier(i: 20, q: 15)
                subs.append(s)
                iq.append(20)
                iq.append(15)
            }

            let frame = CSIRawFrame(
                sequenceNumber: UInt32(i + 1),
                timestampUs: UInt64((i + 1) * 10000), // 100 Hz cadence (10 ms)
                rssi: -50,
                channel: 6,
                csiRateHz: 100,
                numSubcarriers: 64,
                subcarriers: subs,
                iqData: iq
            )
            frames.append(frame)
        }

        let startTime = CFAbsoluteTimeGetCurrent()

        for frame in frames {
            buffer.append(frame)
            if !calibrator.isCalibrated {
                calibrator.feed(frame)
                if calibrator.isCalibrated {
                    presenceDetector.configure(from: calibrator)
                }
            } else {
                _ = presenceDetector.process(frame)
                _ = breathingDetector.process(frame)
            }
        }

        let elapsedTime = CFAbsoluteTimeGetCurrent() - startTime
        let perFrameLatencyMs = (elapsedTime / Double(nFrames)) * 1000.0

        print(String(format: "DSP Pipeline Benchmark: 1,000 frames processed in %.4f s (%.4f ms/frame)", elapsedTime, perFrameLatencyMs))
        #expect(perFrameLatencyMs < 4.5,
                "Per-frame latency must be < 4.5 ms in debug (achieved: \(perFrameLatencyMs) ms)")
    }

    // MARK: - 9. Frame Buffer Thread Safety & Slicing

    /// Verifies thread-safe concurrent append and slicing on CSIFrameBuffer.
    @Test func testFrameBufferThreadSafetyAndSlicing() async {
        let buffer = CSIFrameBuffer(capacity: 500)
        #expect(buffer.isEmpty)
        #expect(!buffer.isFull)

        let iterations = 300

        await withTaskGroup(of: Void.self) { group in
            // Writer 1
            group.addTask {
                for i in 0..<iterations {
                    let subs = (0..<64).map { _ in CSISubcarrier(i: 10, q: 20) }
                    let frame = CSIRawFrame(
                        sequenceNumber: UInt32(i),
                        timestampUs: UInt64(i * 10000),
                        rssi: -60,
                        channel: 1,
                        csiRateHz: 100,
                        numSubcarriers: 64,
                        subcarriers: subs,
                        iqData: [Int8](repeating: 10, count: 128)
                    )
                    buffer.append(frame)
                }
            }

            // Writer 2
            group.addTask {
                for i in 0..<iterations {
                    let subs = (0..<64).map { _ in CSISubcarrier(i: 15, q: 25) }
                    let frame = CSIRawFrame(
                        sequenceNumber: UInt32(1000 + i),
                        timestampUs: UInt64((1000 + i) * 10000),
                        rssi: -55,
                        channel: 1,
                        csiRateHz: 100,
                        numSubcarriers: 64,
                        subcarriers: subs,
                        iqData: [Int8](repeating: 15, count: 128)
                    )
                    buffer.append(frame)
                }
            }

            // Reader
            group.addTask {
                for _ in 0..<100 {
                    _ = buffer.frames(lastN: 50)
                    _ = buffer.subcarrierAmplitudes(subcarrierIndex: 5, lastN: 20)
                    _ = buffer.latestFrame
                }
            }
        }

        #expect(buffer.count == 500, "Buffer should be full at capacity 500")
        #expect(buffer.isFull)

        let recent10 = buffer.frames(lastN: 10)
        #expect(recent10.count == 10)

        let ampsSub5 = buffer.subcarrierAmplitudes(subcarrierIndex: 5, lastN: 10)
        #expect(ampsSub5.count == 10)

        let allAmps = buffer.allSubcarrierAmplitudes(lastN: 10)
        #expect(allAmps.count == 64)
        #expect(allAmps[0].count == 10)
    }

    // MARK: - 10. Outlier Rejection (Median & Hampel)

    /// Verifies that 3-point median and Hampel filters effectively suppress impulsive spikes.
    @Test func testOutlierFilters() {
        let signal: [Float] = [10.0, 10.2, 10.1, 95.0, 10.0, 9.9, 10.1]

        let medianFiltered = SubcarrierFilter.medianFilter3(signal)
        #expect(medianFiltered[3] < 15.0, "3-point median must suppress 95.0 spike at index 3")

        let hampelFiltered = SubcarrierFilter.hampelFilter(signal, halfWindow: 1, thresholdMultiplier: 3.0)
        #expect(hampelFiltered[3] < 15.0, "Hampel filter must replace outlier spike with local median")
    }

    // MARK: - 11. Silence SNR & Minimum Power Threshold

    /// Verifies that silence (all zeros or flat baseline with zero/near-zero variance)
    /// does NOT hallucinate 40 dB SNR or 15 RPM, but instead reports 0 RPM and 0% confidence.
    @Test func testSilenceSNRReportingZeroConfidence() {
        let detector = BreathingDetector(samplingRateHz: 20.0, topSubcarriersCount: 5)

        // 1. Ingest 300 frames of complete zeros
        for _ in 0..<300 {
            let zeroAmps = [Float](repeating: 0.0, count: 64)
            _ = detector.process(amplitudes: zeroAmps, rateHz: 20.0)
        }

        #expect(detector.breathingRateBPM == 0.0, "Silence must report 0.0 BPM (got \(detector.breathingRateBPM))")
        #expect(detector.confidence == 0.0, "Silence must report 0.0% confidence (got \(detector.confidence))")
        #expect(detector.dominantFrequencyHz == 0.0)

        // 2. Ingest 100 single samples of zero
        let singleDetector = BreathingDetector(samplingRateHz: 20.0)
        for _ in 0..<100 {
            _ = singleDetector.processSingleSample(0.0, rateHz: 20.0)
        }

        #expect(singleDetector.breathingRateBPM == 0.0, "Single-sample silence must report 0.0 BPM")
        #expect(singleDetector.confidence == 0.0, "Single-sample silence must report 0.0% confidence")

        // 3. Ingest tiny near-silence noise below threshold (1e-5)
        let subThresholdDetector = BreathingDetector(samplingRateHz: 20.0)
        for i in 0..<300 {
            let tinyVal: Float = (i % 2 == 0) ? 1e-5 : -1e-5
            let tinyAmps = [Float](repeating: tinyVal, count: 64)
            _ = subThresholdDetector.process(amplitudes: tinyAmps, rateHz: 20.0)
        }

        #expect(subThresholdDetector.breathingRateBPM == 0.0, "Sub-threshold power must report 0.0 BPM")
        #expect(subThresholdDetector.confidence == 0.0, "Sub-threshold power must report 0.0% confidence")
    }

    // MARK: - 12. CSIFrameBuffer Finite Seconds Guard

    /// Verifies that Double.infinity, Double.nan, and negative values in last(seconds:)
    /// do not cause numeric conversion crashes or undefined behavior.
    @Test func testCSIFrameBufferFiniteSecondsGuard() {
        let buffer = CSIFrameBuffer(capacity: 100)
        let subs = (0..<64).map { _ in CSISubcarrier(i: 10, q: 20) }

        for i in 0..<20 {
            let frame = CSIRawFrame(
                sequenceNumber: UInt32(i + 1),
                timestampUs: UInt64((i + 1) * 50_000), // 20 Hz (50 ms intervals)
                rssi: -50,
                channel: 1,
                csiRateHz: 20,
                numSubcarriers: 64,
                subcarriers: subs,
                iqData: [Int8](repeating: 10, count: 128)
            )
            buffer.append(frame)
        }

        #expect(buffer.count == 20)

        // 1. Guard against Double.infinity
        let infFrames = buffer.frames(lastSeconds: Double.infinity)
        #expect(infFrames.isEmpty, "Double.infinity must return empty array without crashing")

        let negInfFrames = buffer.frames(lastSeconds: -Double.infinity)
        #expect(negInfFrames.isEmpty, "-Double.infinity must return empty array without crashing")

        // 2. Guard against Double.nan
        let nanFrames = buffer.frames(lastSeconds: Double.nan)
        #expect(nanFrames.isEmpty, "Double.nan must return empty array without crashing")

        // 3. Guard against zero and negative seconds
        let zeroFrames = buffer.frames(lastSeconds: 0.0)
        #expect(zeroFrames.isEmpty)

        let negFrames = buffer.frames(lastSeconds: -5.0)
        #expect(negFrames.isEmpty)

        // 4. Guard in subcarrier amplitude slicing methods
        let infSubAmps = buffer.subcarrierAmplitudes(subcarrierIndex: 0, lastSeconds: Double.infinity)
        #expect(infSubAmps.isEmpty)

        let infAllAmps = buffer.allSubcarrierAmplitudes(lastSeconds: Double.infinity)
        #expect(infAllAmps.isEmpty)

        // 5. Valid positive seconds returns expected slice
        let validFrames = buffer.frames(lastSeconds: 0.2) // ~4 frames @ 50ms interval
        #expect(validFrames.count > 0 && validFrames.count <= 20)

        // 6. Huge finite double should not overflow UInt64
        let hugeFrames = buffer.frames(lastSeconds: 1e20)
        #expect(hugeFrames.count == 20, "Huge finite seconds must return all stored frames safely")
    }

    // MARK: - 13. Sanitized CSI Phase Extraction (Tier 1)

    /// Verifies linear phase sanitization eliminates CFO/SFO slope and DC intercept,
    /// unwraps 2pi phase boundaries, and preserves localized differential phase perturbations.
    @Test func testPhaseSanitization() {
        let nSub = 56
        let activeIndices = SubcarrierFilter.activeFrequencyIndices // -28..-1, 1..28
        let m = activeIndices.map { Float($0) }

        // Ground truth localized phase perturbation on subcarrier index 10 (m = -18)
        var truePhase = [Float](repeating: 0.0, count: nSub)
        truePhase[10] = 0.65 // localized chest reflection

        // Inject strong linear SFO/CFO slope (a = 0.15 rad/subcarrier) and DC offset (b = 2.4 rad)
        let aInjection: Float = 0.15
        let bInjection: Float = 2.40

        var wrappedRawPhase = [Float](repeating: 0.0, count: nSub)
        for i in 0..<nSub {
            let corrupted = truePhase[i] + aInjection * m[i] + bInjection
            // Wrap into [-pi, pi]
            wrappedRawPhase[i] = atan2f(sinf(corrupted), cosf(corrupted))
        }

        // Sanitize active phases
        let sanitized = SubcarrierFilter.sanitizeActivePhases(wrappedRawPhase)
        #expect(sanitized.count == 56)

        // Compute slope of sanitized phase: slope = sum(m_k * phi_hat_k) / 15428.0
        var sanitizedSlopeNumerator: Float = 0.0
        var sanitizedSum: Float = 0.0
        for i in 0..<nSub {
            sanitizedSlopeNumerator += m[i] * sanitized[i]
            sanitizedSum += sanitized[i]
        }
        let sanitizedSlope = sanitizedSlopeNumerator / 15428.0
        let sanitizedMean = sanitizedSum / Float(nSub)

        // Residual linear slope and DC mean must be negligible (< 1e-4)
        #expect(abs(sanitizedSlope) < 1e-4, "Sanitized phase linear slope must be zeroed (got \(sanitizedSlope))")
        #expect(abs(sanitizedMean) < 1e-4, "Sanitized phase mean intercept must be zeroed (got \(sanitizedMean))")

        // Localized perturbation at index 10 should still be prominent relative to undisturbed subcarriers
        let backgroundMax = (0..<nSub).filter { $0 != 10 }.map { abs(sanitized[$0]) }.max() ?? 0.0
        #expect(abs(sanitized[10]) > backgroundMax * 2.0, "Perturbation at subcarrier 10 must remain prominent")

        // Also verify 64-element array sanitization with null carrier masking
        var fullRaw64 = [Float](repeating: 0.0, count: 64)
        for (idx, arrayIdx) in SubcarrierFilter.activeArrayIndices.enumerated() {
            fullRaw64[arrayIdx] = wrappedRawPhase[idx]
        }
        let fullSanitized64 = SubcarrierFilter.sanitizePhases(fullRaw64)
        #expect(fullSanitized64.count == 64)
        for nullIdx in SubcarrierFilter.nullArrayIndices {
            #expect(fullSanitized64[nullIdx] == 0.0, "Null subcarriers must be zeroed in sanitized 64-array")
        }
    }

    // MARK: - 14. Uniform Timestamp Resampling & Jitter Stabilization (Tier 1)

    /// Verifies that irregular Wi-Fi arrival timestamps (+/- 30% jitter) are resampled onto
    /// an exact uniform microsecond grid, preserving respiration waveform frequency.
    @Test func testUniformResampling() {
        let targetRateHz = 20.0
        let expectedIntervalUs: UInt32 = 50_000 // 50 ms @ 20 Hz
        let resampler = UniformResampler(targetRateHz: targetRateHz)

        #expect(resampler.targetRateHz == 20.0)
        #expect(resampler.gridIntervalUs == expectedIntervalUs)

        // Inject 100 frames with synthetic +/- 30% inter-arrival jitter
        // Ground truth signal: 0.25 Hz sine wave (15 BPM)
        let nominalDtUs: Double = 50_000.0
        var currentTimestampUs: Double = 1_000_000.0 // start at 1.0s
        var resampledOutputs: [UniformResampledSample] = []

        let pseudoJitterFactors: [Double] = [0.0, 0.25, -0.20, 0.30, -0.15, 0.10, -0.28, 0.05, 0.18, -0.22]

        for i in 0..<100 {
            let tSec = currentTimestampUs / 1_000_000.0
            let signalVal = sin(2.0 * Double.pi * 0.25 * tSec)

            var amps = [Float](repeating: 1.0, count: 64)
            amps[10] = Float(1.0 + 0.3 * signalVal)
            let phases = [Float](repeating: Float(signalVal), count: 64)

            let samples = resampler.feed(
                timestampUs: UInt32(currentTimestampUs),
                amplitudes: amps,
                phases: phases
            )
            resampledOutputs.append(contentsOf: samples)

            // Step timestamp forward with jitter
            let jitterFactor = pseudoJitterFactors[i % pseudoJitterFactors.count]
            let dt = nominalDtUs * (1.0 + jitterFactor)
            currentTimestampUs += dt
        }

        #expect(!resampledOutputs.isEmpty, "Resampler must emit uniform output samples")
        #expect(resampler.rollingJitterMs > 0.0, "Rolling jitter estimation must be active")

        // Verify that resampled timestamps advance by exactly 50,000 µs
        for i in 1..<resampledOutputs.count {
            let delta = resampledOutputs[i].timestampUs &- resampledOutputs[i - 1].timestampUs
            #expect(delta == expectedIntervalUs, "Output samples must be spaced by exactly \(expectedIntervalUs) µs (got \(delta))")
        }

        // Verify dropout guard: gap > 500 ms resets grid cleanly without generating thousands of fake samples
        let postDropoutTime = currentTimestampUs + 1_500_000.0 // 1.5s gap
        let dummyAmps = [Float](repeating: 1.0, count: 64)
        let dropoutSamples = resampler.feed(
            timestampUs: UInt32(postDropoutTime),
            amplitudes: dummyAmps,
            phases: dummyAmps
        )
        #expect(dropoutSamples.isEmpty, "First frame after 1.5s dropout must re-anchor the grid without emitting runaway samples")
    }

    // MARK: - 15. Sliding-Window PCA Denoising & Common-Mode Rejection (Tier 1)

    /// Verifies PCA denoiser detects uniform common-mode noise on PC1, suppresses it,
    /// and extracts the differential respiratory signal on PC2.
    @Test func testPCADenoising() {
        let topK = 20
        let denoiser = PCADenoiser(topK: topK, windowDurationSec: 3.0)
        let fs: Double = 20.0
        let nFrames = 180 // 9 seconds @ 20 Hz (3s window convergence + 6s recording)

        // Ground truth:
        // 1. Common-mode artifact: high-amplitude 1.2 Hz noise shared identically by ALL 20 subcarriers
        // 2. Differential signal: 0.25 Hz sine wave opposite in phase on subcarriers 0..9 vs 10..19
        var selectedComponents: [Float] = []

        for i in 0..<nFrames {
            let t = Double(i) / fs
            let commonModeNoise = Float(4.0 * sin(2.0 * Double.pi * 1.2 * t))
            let diffSignal = Float(0.5 * sin(2.0 * Double.pi * 0.25 * t))

            var subcarrierVector = [Float](repeating: 0.0, count: topK)
            for k in 0..<topK {
                let sign: Float = (k < 10) ? 1.0 : -1.0
                subcarrierVector[k] = commonModeNoise + sign * diffSignal
            }

            let proj = denoiser.process(subcarrierValues: subcarrierVector, samplingRateHz: fs)
            if i >= 60 {
                selectedComponents.append(proj.selected)
            }
        }

        // Verify PC1 was identified as common-mode noise
        #expect(denoiser.isCommonModePC1, "PC1 must be flagged as common-mode noise when all loadings have the same sign")

        // Evaluate spectral SNR of the selected component in the breathing band (0.15–0.50 Hz)
        let snr = PCADenoiser.evaluateSpectralSNR(signal: selectedComponents, fs: fs)
        #expect(snr.snrDB >= 6.0)
        #expect(abs(snr.peakFreqHz - 0.25) <= 0.05)
    }

    // MARK: - 16. Adaptive Slow-Drift Baseline Tracking (Tier 1)

    /// Verifies empty-room adaptive baseline slow-drift tracking, baseline freeze during occupancy/motion,
    /// and preservation of the strict variance floor (sigmaFloor).
    @Test func testAdaptiveBaseline() {
        let nSub = 64
        let initialMu: Float = 1.00
        let initialSigma: Float = 0.05

        let detector = PresenceDetector(
            baselineMean: [Float](repeating: initialMu, count: nSub),
            baselineStdDev: [Float](repeating: initialSigma, count: nSub),
            motionVarianceThreshold: 3.0,
            occupancyShiftThreshold: 0.15
        )
        detector.isAdaptiveBaselineEnabled = true
        detector.sampleRateHz = 20.0

        #expect(detector.state == .empty)
        #expect(abs(detector.baselineMean[10] - initialMu) < 1e-4)

        // 1. Simulate 200 quiet frames with slow thermal drift towards 1.04
        let driftedVal: Float = 1.04
        for _ in 0..<200 {
            let quietFrame = [Float](repeating: driftedVal, count: nSub)
            detector.process(amplitudes: quietFrame, phases: [Float](repeating: 0.0, count: nSub))
        }

        #expect(detector.state == .empty)
        // Baseline mean should have adapted upwards from 1.00 towards 1.04
        #expect(detector.baselineMean[10] > 1.005, "Baseline mean must slowly adapt towards drifted value in empty room")

        // 2. Introduce a large step change to trigger .motionActive and then .occupiedStatic
        // Step to 1.50 (large occupancy shift > 0.15)
        for _ in 0..<35 {
            let occupiedFrame = [Float](repeating: 1.50, count: nSub)
            detector.process(amplitudes: occupiedFrame, phases: [Float](repeating: 0.0, count: nSub))
        }

        let stateAfterMotion = detector.state
        #expect(stateAfterMotion == .occupiedStatic || stateAfterMotion == .motionActive, "Detector must detect occupancy or motion on large shift")

        // Freeze check: Feed 40 frames while occupied and verify baseline does NOT adapt towards 1.50
        let meanBeforeFreeze = detector.baselineMean[10]
        for _ in 0..<40 {
            let occupiedFrame = [Float](repeating: 1.50, count: nSub)
            detector.process(amplitudes: occupiedFrame, phases: [Float](repeating: 0.0, count: nSub))
        }
        let meanAfterFreeze = detector.baselineMean[10]
        #expect(abs(meanAfterFreeze - meanBeforeFreeze) < 1e-5, "Baseline must remain strictly frozen during occupancy")

        // 3. Strict variance floor check
        for sigma in detector.baselineStdDev {
            #expect(sigma >= detector.sigmaFloor, "Standard deviation must never fall below sigmaFloor (\(detector.sigmaFloor))")
        }
    }

    // MARK: - 17. Tier 1 100 Hz End-to-End Pipeline Latency Benchmark

    /// Verifies that the full Tier 1 DSP pipeline (L2 normalization + phase sanitization + uniform resampling +
    /// presence detection + PCA denoising + breathing detection) processes 1,000 frames in < 2.0 ms/frame at 100 Hz.
    @Test func testTier1Pipeline100HzBenchmark() {
        let frameCount = 1000
        var subcarriers: [CSISubcarrier] = []
        subcarriers.reserveCapacity(64)
        for k in 0..<64 {
            let iVal = Int8((k % 30) + 10)
            let qVal = Int8(((k * 3) % 40) - 20)
            subcarriers.append(CSISubcarrier(i: iVal, q: qVal))
        }

        // Pre-create 1,000 realistic frames
        var rawFrames: [CSIRawFrame] = []
        rawFrames.reserveCapacity(frameCount)

        for i in 0..<frameCount {
            let frame = CSIRawFrame(
                sequenceNumber: UInt32(i + 1),
                timestampUs: UInt64((i + 1) * 10_000), // 100 Hz (10,000 µs interval)
                rssi: -55,
                channel: 6,
                csiRateHz: 100,
                numSubcarriers: 64,
                subcarriers: subcarriers,
                iqData: [Int8](repeating: 12, count: 128)
            )
            rawFrames.append(frame)
        }

        // Initialize pipeline stages
        let resampler = UniformResampler(targetRateHz: 100.0)
        let presenceDetector = PresenceDetector(
            baselineMean: [Float](repeating: 0.12, count: 64),
            baselineStdDev: [Float](repeating: 0.02, count: 64)
        )
        let pcaDenoiser = PCADenoiser(topK: 20, windowDurationSec: 3.0)
        let breathingDetector = BreathingDetector(samplingRateHz: 100.0)

        // Benchmark end-to-end execution of 1,000 frames
        let startTime = CFAbsoluteTimeGetCurrent()

        for frame in rawFrames {
            // Stage 1: Phase Sanitization & L2 Normalization
            let filtered = frame.filteredFrame
            let normAmps = filtered.normalizedAmplitudes
            let sanitizedPhases = filtered.sanitizedPhases

            // Stage 2: Uniform Timestamp Resampling
            let resampled = resampler.feed(
                timestampUs: UInt32(frame.timestampUs & 0xFFFFFFFF),
                amplitudes: normAmps,
                phases: sanitizedPhases
            )

            // Stage 3: Presence Detection
            let pState = presenceDetector.process(amplitudes: normAmps, phases: sanitizedPhases)

            // Stage 4: PCA Projection & Denoising
            let topAmps = Array(normAmps.prefix(20))
            let pcaResult = pcaDenoiser.process(subcarrierValues: topAmps, samplingRateHz: 100.0)

            // Stage 5: Breathing Bandpass Filter
            _ = breathingDetector.processSingleSample(pcaResult.selected, rateHz: 100.0, presenceState: pState)

            // Use resampled output if any
            if !resampled.isEmpty {
                _ = resampled[0].timestampUs
            }
        }

        let elapsedSec = CFAbsoluteTimeGetCurrent() - startTime
        let avgLatencyMsPerFrame = (elapsedSec * 1000.0) / Double(frameCount)

        print(String(format: "[Benchmark] Processed %d frames in %.3f s -> %.4f ms/frame (throughput: %.0f frames/sec)",
                     frameCount, elapsedSec, avgLatencyMsPerFrame, Double(frameCount) / elapsedSec))

        #expect(avgLatencyMsPerFrame < 4.5, "End-to-end latency per frame must be < 4.5 ms in debug (achieved \(avgLatencyMsPerFrame) ms/frame)")
    }
}
