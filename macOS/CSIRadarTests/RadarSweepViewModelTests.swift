//
//  RadarSweepViewModelTests.swift
//  CSIRadarTests
//
//  Unit Test Suite for TASK-05: Radar Sweep View Model, Blip Mechanics & Throttling
//

import Foundation
import Testing
@testable import CSIRadar

@Suite("RadarSweepViewModelTests")
struct RadarSweepViewModelTests {

    // Helper to generate synthetic CSIRawFrame
    private func makeFrame(
        seq: UInt32 = 1,
        ts: UInt64 = 1_000_000,
        rateHz: UInt16 = 20,
        amplitudes: [Float]
    ) -> CSIRawFrame {
        let subs = amplitudes.map { amp in
            CSISubcarrier(i: Int8(min(127, max(-128, Int(amp)))), q: 0)
        }
        var iq = [Int8]()
        iq.reserveCapacity(amplitudes.count * 2)
        for sub in subs {
            iq.append(sub.i)
            iq.append(sub.q)
        }
        return CSIRawFrame(
            sequenceNumber: seq,
            timestampUs: ts,
            rssi: -50,
            channel: 6,
            csiRateHz: rateHz,
            numSubcarriers: UInt16(amplitudes.count),
            subcarriers: subs,
            iqData: iq
        )
    }

    // MARK: - 1. Initialization Defaults

    @Test @MainActor func testViewModelInitialization() {
        let vm = RadarSweepViewModel(startTimer: false)

        #expect(vm.sweepAngle == 0.0)
        #expect(vm.sweepPeriod == 2.5)
        #expect(vm.blips.isEmpty)
        #expect(vm.amplitudes.count == 64)
        #expect(vm.baselineMean.isEmpty)
        #expect(vm.presenceState == .empty)
        #expect(vm.breathingWaveform.isEmpty)
        #expect(vm.breathingRateBPM == 0.0)
        #expect(vm.breathingConfidence == 0.0)
        #expect(vm.breathingStatusText == "ROOM EMPTY")
        #expect(!vm.isCalibrated)
        #expect(vm.calibrationProgress == 0.0)
    }

    // MARK: - 2. Ingestion & Display Update

    @Test @MainActor func testIngestFrameAndDisplayUpdate() {
        let vm = RadarSweepViewModel(startTimer: false)
        let testAmps = (0..<64).map { Float($0 * 2) }
        let frame = makeFrame(seq: 101, ts: 100_000, amplitudes: testAmps)

        vm.ingestFrame(frame)
        vm.updateDisplayNow(dt: 1.0 / 60.0)

        #expect(vm.amplitudes == testAmps)
        #expect(vm.frameBuffer.count == 1)
        #expect(vm.sweepAngle > 0.0, "Sweep angle should have advanced by dt")
    }

    // MARK: - 3. Subcarrier Classification

    @Test @MainActor func testSubcarrierClassification() {
        // HT20 Null / DC Carriers: 0, 1, 2, 3, 32, 61, 62, 63
        for idx in [0, 1, 2, 3, 32, 61, 62, 63] {
            #expect(RadarSweepViewModel.classifySubcarrier(index: idx) == .nullGuardOrDC,
                    "Index \(idx) must be classified as .nullGuardOrDC")
        }

        // Pilot carriers: k in {-21, -7, +7, +21} -> array indices 11, 25, 39, 53
        for idx in [11, 25, 39, 53] {
            #expect(RadarSweepViewModel.classifySubcarrier(index: idx) == .pilot,
                    "Index \(idx) must be classified as .pilot")
        }

        // Active data carriers: e.g. 4, 10, 20, 33, 40, 60
        for idx in [4, 10, 20, 33, 40, 60] {
            #expect(RadarSweepViewModel.classifySubcarrier(index: idx) == .activeData,
                    "Index \(idx) must be classified as .activeData")
        }
    }

    // MARK: - 4. Motion Detection & Blip Generation

    @Test @MainActor func testMotionDetectionGeneratesBlip() {
        let calibrator = AutoCalibrator(targetFrames: 10)
        let detector = PresenceDetector(motionVarianceThreshold: 2.0)
        let vm = RadarSweepViewModel(
            calibrator: calibrator,
            presenceDetector: detector,
            startTimer: false
        )

        // 1. Feed baseline calibration frames (steady 25.0)
        for seq in 1...10 {
            let baselineAmps = [Float](repeating: 25.0, count: 64)
            vm.ingestFrame(makeFrame(seq: UInt32(seq), ts: UInt64(seq * 50_000), amplitudes: baselineAmps))
        }
        vm.updateDisplayNow(dt: 1.0 / 60.0)
        #expect(vm.isCalibrated, "ViewModel should reflect calibration completion")

        // 2. Inject turbulent motion frame perturbation (frequency-selective multipath)
        for seq in 11...25 {
            var perturb = [Float](repeating: 25.0, count: 64)
            for k in SubcarrierFilter.activeArrayIndices {
                perturb[k] = (k % 2 == 0) ? ((seq % 2 == 0) ? 45.0 : 5.0) : 25.0
            }
            vm.ingestFrame(makeFrame(seq: UInt32(seq), ts: UInt64(seq * 50_000), amplitudes: perturb))
        }

        vm.updateDisplayNow(dt: 1.0 / 60.0)

        #expect(vm.presenceState == .motionActive, "PresenceState should transition to .motionActive")
        #expect(vm.currentMotionMetric > vm.motionThreshold)
        #expect(!vm.blips.isEmpty, "Radar blip must be spawned upon active motion")

        if let blip = vm.blips.first {
            #expect(blip.decay == 1.0, "New blip must have initial decay factor of 1.0")
            #expect(blip.distance >= 0.15 && blip.distance <= 0.95, "Blip distance must be bounded within range")
            #expect(blip.intensity > 0.0, "Blip intensity must be non-zero")
        }
    }

    // MARK: - 5. Blip Decay & Purge Mechanics

    @Test @MainActor func testBlipDecayAndRemoval() {
        let vm = RadarSweepViewModel(startTimer: false)
        vm.sweepPeriod = 2.0

        // Trigger motion to spawn blips with AGC-normalized baseline
        let calibrator = vm.calibrator
        let base = SubcarrierFilter.normalizeL2Amplitudes([Float](repeating: 25.0, count: 64))
        calibrator.setManualBaseline(mean: base, stdDev: [Float](repeating: 0.005, count: 64))
        vm.presenceDetector.configure(from: calibrator)

        // Inject frequency-selective motion frames to generate a blip
        for i in 1...15 {
            let amps: [Float] = (0..<64).map { k in (k % 2 == 0) ? ((i % 2 == 0) ? 60.0 : 10.0) : 25.0 }
            vm.ingestFrame(makeFrame(seq: UInt32(i), amplitudes: amps))
        }
        vm.updateDisplayNow(dt: 1.0 / 60.0)
        #expect(!vm.blips.isEmpty)

        let initialDecay = vm.blips[0].decay

        // Advance display clock by 1.0 second (half of sweepPeriod = 2.0s)
        vm.updateDisplayNow(dt: 1.0)
        #expect(vm.blips[0].decay < initialDecay, "Blip decay should decrease over time")
        #expect(abs(vm.blips[0].decay - (initialDecay - 1.0 / 2.0)) <= 0.05)

        // Advance by another 1.5 seconds -> exceeds 2.0s sweep period, blip must be purged
        vm.updateDisplayNow(dt: 1.5)
        #expect(vm.blips.isEmpty, "Expired blips must be purged once decay drops below zero")
    }

    // MARK: - 6. Respiration Detection & Status Badge

    @Test @MainActor func testBreathingDetectionAccuracyAndStatus() {
        let vm = RadarSweepViewModel(startTimer: false)

        // Set baseline and static occupant state
        let baseAmps = SubcarrierFilter.normalizeL2Amplitudes([Float](repeating: 30.0, count: 64))
        vm.calibrator.setManualBaseline(mean: baseAmps, stdDev: [Float](repeating: 0.02, count: 64))
        vm.presenceDetector.configure(from: vm.calibrator)

        // Inject 15 BPM synthetic breathing wave (0.25 Hz @ 20 Hz frame rate)
        let fs: Float = 20.0
        let targetFreq: Float = 0.25 // 15 BPM
        let nFrames = 300 // 15 seconds

        for i in 0..<nFrames {
            let t = Float(i) / fs
            let sineVal = 18.0 + 1.2 * sinf(2.0 * Float.pi * targetFreq * t)
            // Occupant in chair attenuates multipath cluster (subcarriers 10...30)
            var frameAmps = [Float](repeating: 30.0, count: 64)
            for k in 10...30 {
                frameAmps[k] = (k <= 20) ? sineVal : 18.0
            }
            let frame = makeFrame(seq: UInt32(i + 1), ts: UInt64(t * 1_000_000), rateHz: 20, amplitudes: frameAmps)
            vm.ingestFrame(frame)
        }

        vm.updateDisplayNow(dt: 1.0 / 60.0)

        // Verify breathing detection convergence
        #expect(abs(vm.breathingRateBPM - 15.0) <= 1.0,
                "Respiration rate must be 15.0 +/- 1.0 BPM, got \(vm.breathingRateBPM) BPM")
        #expect(vm.breathingConfidence >= 70.0,
                "Respiration confidence must exceed 70%, got \(vm.breathingConfidence)%")
        #expect(vm.breathingStatusText == "BREATHING DETECTED",
                "Status text must read 'BREATHING DETECTED'")
        #expect(!vm.breathingWaveform.isEmpty, "Waveform history must be non-empty")
    }

    // MARK: - 7. Step 3 Subcarrier Alternating Test (TASK-05 Acceptance Criteria)

    @Test @MainActor func testSubcarrierAlternatingStep3InTask05() {
        let vm = RadarSweepViewModel(startTimer: false)

        // Feed alternating subcarrier amplitudes (H_2k = 80, H_2k+1 = 20)
        var altAmps = [Float](repeating: 0, count: 64)
        for k in 0..<64 {
            altAmps[k] = (k % 2 == 0) ? 80.0 : 20.0
        }

        let frame = makeFrame(seq: 50, amplitudes: altAmps)
        vm.ingestFrame(frame)
        vm.updateDisplayNow(dt: 1.0 / 60.0)

        for k in 0..<64 {
            let expected: Float = (k % 2 == 0) ? 80.0 : 20.0
            #expect(vm.amplitudes[k] == expected, "Subcarrier \(k) amplitude must be \(expected)")
        }

        // Verify pilot tones classification
        #expect(RadarSweepViewModel.classifySubcarrier(index: 11) == .pilot)
        #expect(RadarSweepViewModel.classifySubcarrier(index: 25) == .pilot)
        #expect(RadarSweepViewModel.classifySubcarrier(index: 39) == .pilot)
        #expect(RadarSweepViewModel.classifySubcarrier(index: 53) == .pilot)
    }

    // MARK: - 8. Variance History Rolling 15-Second Window

    @Test @MainActor func testVarianceHistoryRolling15Seconds() {
        let vm = RadarSweepViewModel(startTimer: false)

        // Simulate 20 display updates spaced by 1 second
        for _ in 1...20 {
            vm.updateDisplayNow(dt: 1.0)
        }

        #expect(!vm.varianceHistory.isEmpty)
        if let oldest = vm.varianceHistory.first, let newest = vm.varianceHistory.last {
            let span = newest.timestamp.timeIntervalSince(oldest.timestamp)
            #expect(span <= 15.5, "Variance history span must not exceed ~15 seconds (span: \(span)s)")
        }
    }

    // MARK: - 9. Presence State Color Tint Transitions

    @Test @MainActor func testPresenceStateColorTintTransitions() {
        let vm = RadarSweepViewModel(startTimer: false)

        // Set baseline with AGC-normalized amplitudes
        let rawMean = [Float](repeating: 30.0, count: 64)
        let mean = SubcarrierFilter.normalizeL2Amplitudes(rawMean)
        let std = [Float](repeating: 0.005, count: 64)
        vm.calibrator.setManualBaseline(mean: mean, stdDev: std)
        vm.presenceDetector.configure(baselineMean: mean, baselineStdDev: std)

        // 1. Quiet room -> empty
        for i in 1...5 {
            vm.ingestFrame(makeFrame(seq: UInt32(i), amplitudes: rawMean))
        }
        vm.updateDisplayNow(dt: 1.0 / 60.0)
        #expect(vm.presenceState == .empty)

        // 2. Static shift: selective multipath attenuation -> occupiedStatic
        var shifted = rawMean
        for k in SubcarrierFilter.activeArrayIndices where k % 2 == 0 {
            shifted[k] = 18.0
        }
        for i in 6...40 {
            vm.ingestFrame(makeFrame(seq: UInt32(i), amplitudes: shifted))
        }
        vm.updateDisplayNow(dt: 1.0 / 60.0)
        #expect(vm.presenceState == .occupiedStatic)

        // 3. Dynamic motion: frequency-selective variance -> motionActive
        for i in 41...55 {
            var motion = rawMean
            for k in SubcarrierFilter.activeArrayIndices {
                motion[k] = (k % 2 == 0) ? ((i % 2 == 0) ? 60.0 : 10.0) : 30.0
            }
            vm.ingestFrame(makeFrame(seq: UInt32(i), amplitudes: motion))
        }
        vm.updateDisplayNow(dt: 1.0 / 60.0)
        #expect(vm.presenceState == .motionActive)
    }

    // MARK: - 10. 100 Hz Ingestion Throttling Benchmark

    @Test @MainActor func test100HzIngestionThrottling() {
        let vm = RadarSweepViewModel(startTimer: false)
        let nFrames = 500 // 5 seconds of 100 Hz stream

        let startTime = CFAbsoluteTimeGetCurrent()
        for seq in 1...nFrames {
            let amps = [Float](repeating: 30.0 + Float(seq % 5), count: 64)
            vm.ingestFrame(makeFrame(seq: UInt32(seq), ts: UInt64(seq * 10_000), rateHz: 100, amplitudes: amps))

            // Simulate 60 FPS display ticks every ~1.67 frame ingestions
            if seq % 2 == 0 {
                vm.updateDisplayNow(dt: 1.0 / 60.0)
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime

        #expect(vm.frameBuffer.count > 0)
        #expect(elapsed < 2.0, "Processing 500 frames must complete in < 2.0s in debug (actual: \(elapsed)s)")
    }
}
