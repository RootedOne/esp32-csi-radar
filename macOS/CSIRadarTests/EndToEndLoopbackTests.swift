//
//  EndToEndLoopbackTests.swift
//  CSIRadarTests
//
//  Automated End-to-End Loopback Test Suite for TASK-07
//  Conforms strictly to docs/WIRE_PROTOCOL.md and PHASE-4-review.md.
//  Verification rows: V-P4-01, V-P4-02, V-P4-03, V-P4-04, V-P4-08, V-P4-12.
//

import Foundation
import Testing
@testable import CSIRadar

@Suite("EndToEndLoopbackTests")
struct EndToEndLoopbackTests {

    // MARK: - Synthetic Frame & Packet Generators (Bit-Accurate to Mock Simulator)

    /// Base subcarrier profile: H_base,k = 30 + 10 * sin(k / 8) for k = 0..63
    private static func makeBaseSubcarriers() -> [Float] {
        return (0..<64).map { k in
            30.0 + 10.0 * sinf(Float(k) / 8.0)
        }
    }

    /// Generates a bit-accurate 152-byte CSI Data frame matching WIRE_PROTOCOL.md Section 3.2
    private static func makeCSIFrame(
        sequence: UInt32,
        timestampUs: UInt64,
        amplitudes: [Float],
        rateHz: UInt16 = 20
    ) -> CSIRawFrame {
        var dummySubs = [CSISubcarrier]()
        var iq = [Int8]()
        dummySubs.reserveCapacity(64)
        iq.reserveCapacity(128)

        for amp in amplitudes {
            let iVal = Int8(clamping: Int(round(amp)))
            let qVal: Int8 = 0
            dummySubs.append(CSISubcarrier(i: iVal, q: qVal))
            iq.append(iVal)
            iq.append(qVal)
        }

        return CSIRawFrame(
            sequenceNumber: sequence,
            timestampUs: timestampUs,
            rssi: -50,
            channel: 6,
            csiRateHz: rateHz,
            numSubcarriers: 64,
            subcarriers: dummySubs,
            iqData: iq
        )
    }

    /// Builds a raw 152-byte binary CSI packet including CRC-16
    private static func buildRawCSIPacket(
        sequence: UInt32,
        timestampUs: UInt64,
        amplitudes: [Float],
        rateHz: UInt16 = 20
    ) -> Data {
        var pkt = Data()
        pkt.reserveCapacity(152)
        pkt.append(WireProtocolConstants.magicByte0)
        pkt.append(WireProtocolConstants.magicByte1)
        pkt.append(PacketType.csiData.rawValue)
        pkt.append(WireProtocolConstants.version)

        var seqLE = sequence.littleEndian
        withUnsafeBytes(of: &seqLE) { pkt.append(contentsOf: $0) }

        var tsLE = timestampUs.littleEndian
        withUnsafeBytes(of: &tsLE) { pkt.append(contentsOf: $0) }

        let rssi: Int8 = -50
        pkt.append(UInt8(bitPattern: rssi))
        pkt.append(6) // Channel 6

        var rateLE = rateHz.littleEndian
        withUnsafeBytes(of: &rateLE) { pkt.append(contentsOf: $0) }

        var numSubLE = UInt16(64).littleEndian
        withUnsafeBytes(of: &numSubLE) { pkt.append(contentsOf: $0) }

        for amp in amplitudes {
            let iVal = Int8(clamping: Int(round(amp)))
            let qVal: Int8 = 0
            pkt.append(UInt8(bitPattern: iVal))
            pkt.append(UInt8(bitPattern: qVal))
        }

        let crc = WireProtocolParser.crc16(pkt)
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { pkt.append(contentsOf: $0) }

        return pkt
    }

    /// Builds a raw 43-byte NODE_STATUS telemetry packet
    private static func buildRawNodeStatusPacket(
        sequence: UInt32,
        timestampUs: UInt64,
        heapFree: UInt32 = 184320,
        uptimeMs: UInt64 = 12345,
        wifiRssi: Int8 = -55,
        actualHz: UInt16 = 20,
        droppedFrames: UInt32 = 0,
        transportMode: TransportMode = .both,
        activeGatewayIP: UInt32 = 0x0104A8C0, // 192.168.4.1
        targetMode: TargetMode = .autoGateway
    ) -> Data {
        var pkt = Data()
        pkt.reserveCapacity(43)
        pkt.append(WireProtocolConstants.magicByte0)
        pkt.append(WireProtocolConstants.magicByte1)
        pkt.append(PacketType.nodeStatus.rawValue)
        pkt.append(WireProtocolConstants.version)

        var seqLE = sequence.littleEndian
        withUnsafeBytes(of: &seqLE) { pkt.append(contentsOf: $0) }

        var tsLE = timestampUs.littleEndian
        withUnsafeBytes(of: &tsLE) { pkt.append(contentsOf: $0) }

        var heapLE = heapFree.littleEndian
        withUnsafeBytes(of: &heapLE) { pkt.append(contentsOf: $0) }

        var uptimeLE = uptimeMs.littleEndian
        withUnsafeBytes(of: &uptimeLE) { pkt.append(contentsOf: $0) }

        pkt.append(UInt8(bitPattern: wifiRssi))

        var hzLE = actualHz.littleEndian
        withUnsafeBytes(of: &hzLE) { pkt.append(contentsOf: $0) }

        var dropsLE = droppedFrames.littleEndian
        withUnsafeBytes(of: &dropsLE) { pkt.append(contentsOf: $0) }

        pkt.append(transportMode.rawValue)

        var ipLE = activeGatewayIP.littleEndian
        withUnsafeBytes(of: &ipLE) { pkt.append(contentsOf: $0) }

        pkt.append(targetMode.rawValue)

        let crc = WireProtocolParser.crc16(pkt)
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { pkt.append(contentsOf: $0) }

        return pkt
    }

    // MARK: - 1. V-P4-01: End-to-End Auto Calibrate (Empty-Room Baseline)

    /// Verifies auto-calibration converges on 200 mock frames:
    /// Establishes baseline mean and noise floor within strict 5.0s timeout.
    @Test func testLoopbackCalibration() {
        let startTime = CFAbsoluteTimeGetCurrent()
        let calibrator = AutoCalibrator(targetFrames: 200)
        let baseProfile = Self.makeBaseSubcarriers()

        #expect(!calibrator.isCalibrated)
        #expect(calibrator.calibrationProgress == 0.0)

        // Feed 200 empty-room frames with small noise
        for seq in 1...200 {
            let noisyAmps = baseProfile.map { $0 + Float.random(in: -0.5...0.5) }
            let frame = Self.makeCSIFrame(sequence: UInt32(seq), timestampUs: UInt64(seq * 50_000), amplitudes: noisyAmps)
            calibrator.feed(frame)
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Calibration must complete well within 5.0s timeout")
        #expect(calibrator.isCalibrated, "AutoCalibrator must be calibrated after 200 frames")
        #expect(calibrator.sampleCount == 200)
        #expect(calibrator.calibrationProgress == 1.0)
        #expect(calibrator.baselineMean.count == 64)
        #expect(calibrator.noiseFloor.count == 64)

        // Verify baseline mean matches AGC-normalized ground truth
        let expectedNormalized = SubcarrierFilter.normalizeL2Amplitudes(baseProfile)
        for k in SubcarrierFilter.activeArrayIndices {
            let groundTruth = expectedNormalized[k]
            let measured = calibrator.baselineMean[k]
            #expect(abs(measured - groundTruth) <= 0.05, "Subcarrier \(k) mean must match ground truth within 0.05")
        }
    }

    // MARK: - 2. V-P4-02: End-to-End Motion Detection

    /// Verifies high-variance motion burst triggers PresenceState.motionActive within 150 ms (<= 15 frames @ 100 Hz).
    @Test func testLoopbackMotionDetection() {
        let startTime = CFAbsoluteTimeGetCurrent()
        let baseProfile = Self.makeBaseSubcarriers()
        let calibrator = AutoCalibrator(targetFrames: 200)

        for _ in 1...200 {
            calibrator.feed(amplitudes: baseProfile)
        }

        let detector = PresenceDetector(
            baselineMean: calibrator.baselineMean,
            baselineStdDev: [Float](repeating: 1.0, count: 64),
            motionVarianceThreshold: 3.0,
            occupancyShiftThreshold: 0.15
        )

        // Feed 20 quiet baseline frames
        for _ in 0..<20 {
            let state = detector.process(amplitudes: baseProfile)
            #expect(state == .empty)
        }

        // Ingest high-variance burst (MOTION scenario: variance = 15.0^2 = 225)
        var motionTriggered = false
        var framesToTrigger = 0

        for frameIdx in 1...15 {
            let motionAmps = baseProfile.map { $0 + Float.random(in: -15.0...15.0) }
            let state = detector.process(amplitudes: motionAmps)
            if state == .motionActive {
                motionTriggered = true
                framesToTrigger = frameIdx
                break
            }
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Motion test must complete well within 5.0s timeout")
        #expect(motionTriggered, "Motion must be triggered by high-variance burst")
        #expect(framesToTrigger <= 15, "Motion must trigger within 150 ms (<= 15 frames)")

        // Verify return to baseline clears motion back to .empty
        for _ in 0..<35 {
            _ = detector.process(amplitudes: baseProfile)
        }
        #expect(detector.state == .empty, "State must clear to .empty after motion stops")
    }

    // MARK: - 3. V-P4-03: End-to-End Static Occupancy Detection

    /// Verifies 20% attenuation shift triggers PresenceState.occupiedStatic within 2.0s (30 frames).
    @Test func testLoopbackOccupancyDetection() {
        let startTime = CFAbsoluteTimeGetCurrent()
        let baseProfile = Self.makeBaseSubcarriers()
        let calibrator = AutoCalibrator(targetFrames: 200)

        for _ in 1...200 {
            calibrator.feed(amplitudes: baseProfile)
        }

        let detector = PresenceDetector(
            baselineMean: calibrator.baselineMean,
            baselineStdDev: [Float](repeating: 1.0, count: 64),
            motionVarianceThreshold: 3.0,
            occupancyShiftThreshold: 0.15
        )

        // Feed 20 empty baseline frames
        for _ in 0..<20 {
            _ = detector.process(amplitudes: baseProfile)
        }
        #expect(detector.state == .empty)

        // Ingest static occupant: 20% attenuation (0.80 * baseline)
        let occupiedAmps = baseProfile.map { $0 * 0.80 }
        var occupiedTriggered = false

        for _ in 0..<35 {
            let state = detector.process(amplitudes: occupiedAmps)
            if state == .occupiedStatic {
                occupiedTriggered = true
            }
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Occupancy test must complete well within 5.0s timeout")
        #expect(occupiedTriggered, "20% attenuation shift must trigger occupiedStatic")
        #expect(detector.currentOccupancyMetric > 0.15)
    }

    // MARK: - 4. V-P4-04: End-to-End Breathing Frequency Estimation

    /// Verifies that 18 RPM (0.30 Hz) respiration sine wave yields estimated 18.0 +/- 1.0 RPM with > 80% confidence.
    @Test func testLoopbackBreathingDetection() {
        let startTime = CFAbsoluteTimeGetCurrent()
        let fs: Float = 20.0
        let targetFreq: Float = 0.30 // 18.0 RPM = 0.30 Hz
        let nFrames = 300

        let detector = BreathingDetector(samplingRateHz: fs, topSubcarriersCount: 5)
        var lastEstimate: (bpm: Float, confidence: Float)? = nil

        for i in 0..<nFrames {
            let t = Float(i) / fs
            let sineVal = 30.0 + 2.5 * sinf(2.0 * Float.pi * targetFreq * t)
            let frameAmps = [Float](repeating: sineVal, count: 64)

            if let est = detector.process(amplitudes: frameAmps, rateHz: fs) {
                lastEstimate = est
            }
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Breathing test must complete well within 5.0s timeout")
        #expect(lastEstimate != nil, "Breathing detector must produce an estimate")

        if let estimate = lastEstimate {
            #expect(abs(estimate.bpm - 18.0) <= 1.0, "Estimated RPM must be 18.0 +/- 1.0, got \(estimate.bpm)")
            #expect(estimate.confidence >= 80.0, "Breathing confidence must be >= 80%, got \(estimate.confidence)%")
        }
    }

    // MARK: - 5. V-P4-08: End-to-End Node Status Telemetry Integrity

    /// Validates live NODE_STATUS packet ingestion through TransportManager and WireProtocolParser.
    @Test func testLoopbackTelemetry() {
        let startTime = CFAbsoluteTimeGetCurrent()
        let tm = TransportManager(initialMode: .both)
        var receivedTelemetry: NodeStatusTelemetry?

        tm.onNodeStatus = { telemetry in
            receivedTelemetry = telemetry
        }

        // Build raw 43-byte NODE_STATUS packet
        let rawTelemetry = Self.buildRawNodeStatusPacket(
            sequence: 42,
            timestampUs: 12_345_678_000,
            heapFree: 184320,
            uptimeMs: 12345,
            wifiRssi: -55,
            actualHz: 20,
            droppedFrames: 0,
            transportMode: .both,
            activeGatewayIP: 0x0104A8C0,
            targetMode: .autoGateway
        )

        // Ingest via TransportManager UDP path
        tm.ingestUDPData(rawTelemetry)

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Telemetry test must complete well within 5.0s timeout")
        #expect(receivedTelemetry != nil, "Telemetry must be delivered by TransportManager")

        if let st = receivedTelemetry {
            #expect(st.sequenceNumber == 42)
            #expect(st.heapFree == 184320)
            #expect(st.uptimeMs == 12345)
            #expect(st.wifiRssi == -55)
            #expect(st.actualHz == 20)
            #expect(st.droppedFrames == 0)
            #expect(st.transportMode == .both)
            #expect(st.activeGatewayIP == "192.168.4.1")
            #expect(st.targetMode == .autoGateway)
            #expect(st.isManualTarget == false)
        }
    }

    // MARK: - 6. V-P4-12: Command Dispatch & Target IP Switching

    /// Validates dispatching SET_TARGET_IP (static IP & 0.0.0.0 auto-revert) and SET_RATE.
    @Test func testTargetIPSwitching() async throws {
        let startTime = CFAbsoluteTimeGetCurrent()
        let dispatcher = CommandDispatcher()

        // Mock sender interceptor responding immediately with bit-accurate ACK
        dispatcher.customSendHandler = { rawPacket, _ in
            let seq = UInt32(rawPacket[4]) | (UInt32(rawPacket[5]) << 8) |
                      (UInt32(rawPacket[6]) << 16) | (UInt32(rawPacket[7]) << 24)
            let cid = rawPacket[8]
            let ack = CommandAck(sequenceNumber: seq, commandId: cid, statusCode: .success)
            dispatcher.handleAck(ack)
        }

        // 1. Dispatch SET_TARGET_IP to 192.168.1.100 (TV5)
        let ack1 = try await dispatcher.setTargetIP(ipString: "192.168.1.100", sequenceNumber: 103)
        #expect(ack1.sequenceNumber == 103)
        #expect(ack1.commandId == CommandID.setTargetIP.rawValue)
        #expect(ack1.statusCode == .success)

        // 2. Dispatch SET_TARGET_IP to 0.0.0.0 (TV6 Auto-Revert)
        let ack2 = try await dispatcher.setTargetIP(ipString: "0.0.0.0", sequenceNumber: 104)
        #expect(ack2.sequenceNumber == 104)
        #expect(ack2.commandId == CommandID.setTargetIP.rawValue)
        #expect(ack2.statusCode == .success)

        // 3. Dispatch SET_RATE to 100 Hz
        let ack3 = try await dispatcher.setRate(targetHz: 100, sequenceNumber: 105)
        #expect(ack3.sequenceNumber == 105)
        #expect(ack3.commandId == CommandID.setRate.rawValue)
        #expect(ack3.statusCode == .success)

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Command round-trip must complete well within 5.0s timeout")
    }
}
