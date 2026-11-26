//
//  DashboardViewModelTests.swift
//  CSIRadarTests
//
//  Unit Test Suite for TASK-06: Dashboard View Model, Command Dispatch & Telemetry Binding
//

import Foundation
import Testing
@testable import CSIRadar

final class PacketCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var _packet = Data()

    var packet: Data {
        get { lock.withLock { _packet } }
        set { lock.withLock { _packet = newValue } }
    }
}

@Suite("DashboardViewModelTests")
@MainActor
struct DashboardViewModelTests {

    // Helper to produce a nonisolated mock send handler that immediately ACKs
    private nonisolated func makeMockSendHandler(
        dispatcher: CommandDispatcher,
        capture: PacketCapture
    ) -> @Sendable (Data, Data) async throws -> Void {
        return { @Sendable rawPacket, _ in
            capture.packet = rawPacket
            let seq = UInt32(rawPacket[4]) | (UInt32(rawPacket[5]) << 8) |
                      (UInt32(rawPacket[6]) << 16) | (UInt32(rawPacket[7]) << 24)
            let cmdId = rawPacket[8]
            let ack = CommandAck(sequenceNumber: seq, commandId: cmdId, statusCode: .success)
            dispatcher.handleAck(ack)
        }
    }

    // Helper to generate a dummy CSI Frame
    private func makeCSIFrame(seq: UInt32 = 1, rssi: Int8 = -50) -> CSIRawFrame {
        let dummySubs = (0..<64).map { _ in CSISubcarrier(i: 20, q: 10) }
        var iq = [Int8]()
        for s in dummySubs {
            iq.append(s.i)
            iq.append(s.q)
        }
        return CSIRawFrame(
            sequenceNumber: seq,
            timestampUs: 1_000_000,
            rssi: rssi,
            channel: 6,
            csiRateHz: 20,
            numSubcarriers: 64,
            subcarriers: dummySubs,
            iqData: iq
        )
    }

    // MARK: - 1. Initialization Defaults

    @Test func testViewModelInitialization() {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        #expect(vm.selectedRate == 20)
        #expect(vm.selectedTransport == .usb)
        #expect(vm.targetMode == .autoGateway)
        #expect(vm.activeGatewayIP == "192.168.4.1")
        #expect(vm.isPaused == false)
        #expect(vm.isConnected == false)
        #expect(vm.isCommandPending == false)
        #expect(vm.isCalibrated == false)
    }

    // MARK: - 2. Rate Switching Dispatch (TV3 / Acceptance Criteria 2)

    @Test func testRateDispatch() async throws {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        let capture = PacketCapture()
        let dispatcher = vm.commandDispatcher
        dispatcher.customSendHandler = makeMockSendHandler(dispatcher: dispatcher, capture: capture)

        try await vm.dispatchRate(100)

        #expect(vm.selectedRate == 100)
        #expect(vm.isCommandPending == false)
        let captured = capture.packet
        #expect(captured.count >= 13)
        #expect(captured[8] == CommandID.setRate.rawValue) // Command ID 0x01
        let rateHz = UInt16(captured[11]) | (UInt16(captured[12]) << 8)
        #expect(rateHz == 100)
    }

    // MARK: - 3. Transport Hot-Switching (TV4 / Acceptance Criteria 3)

    @Test func testTransportModeSwitching() async throws {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        let capture = PacketCapture()
        let dispatcher = vm.commandDispatcher
        dispatcher.customSendHandler = makeMockSendHandler(dispatcher: dispatcher, capture: capture)

        try await vm.dispatchTransport(.both)

        #expect(vm.selectedTransport == .both)
        #expect(vm.transportMode == .both)
        #expect(vm.transportManager.mode == .both)
        let captured = capture.packet
        #expect(captured[8] == CommandID.setTransport.rawValue) // Command ID 0x02
        #expect(captured[11] == TransportMode.both.rawValue) // Payload 0x03
    }

    // MARK: - 4. Target IP Override & Auto-Gateway Revert (TV5 / TV6 / Acceptance Criteria 4)

    @Test func testTargetIPAndAutoRevert() async throws {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        let capture = PacketCapture()
        let dispatcher = vm.commandDispatcher
        dispatcher.customSendHandler = makeMockSendHandler(dispatcher: dispatcher, capture: capture)

        // 1. Dispatch manual static target
        try await vm.dispatchTargetIP("172.20.10.1")
        #expect(vm.activeGatewayIP == "172.20.10.1")
        #expect(vm.targetMode == .manual)
        #expect(vm.isManualTarget == true)
        var captured = capture.packet
        #expect(captured[8] == CommandID.setTargetIP.rawValue)
        #expect(captured[11] == 172)
        #expect(captured[12] == 20)
        #expect(captured[13] == 10)
        #expect(captured[14] == 1)

        // 2. Revert to Auto-Gateway (0.0.0.0)
        try await vm.revertAutoGateway()
        #expect(vm.activeGatewayIP == "0.0.0.0")
        #expect(vm.targetMode == .autoGateway)
        #expect(vm.isManualTarget == false)
        #expect(vm.targetIPInput.isEmpty)
        captured = capture.packet
        #expect(captured[11] == 0)
        #expect(captured[12] == 0)
        #expect(captured[13] == 0)
        #expect(captured[14] == 0)
    }

    // MARK: - 5. Telemetry Live Metric Binding & Formatted Readouts (Acceptance Criteria 5 & Step 2)

    @Test func testNodeStatusTelemetryBinding() {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        // Simulate incoming NODE_STATUS packet with uptimeMs = 7,200,000 (2 hours)
        let status = NodeStatusTelemetry(
            sequenceNumber: 42,
            timestampUs: 5_000_000,
            heapFree: 188720,
            uptimeMs: 7_200_000,
            wifiRssi: -54,
            actualHz: 100,
            droppedFrames: 12,
            transportMode: .both,
            activeGatewayIP: "172.20.10.1",
            targetMode: .manual
        )

        vm.ingestNodeStatus(status)

        #expect(vm.wifiRssi == -54)
        #expect(vm.actualHz == 100)
        #expect(vm.droppedFrames == 12)
        #expect(vm.activeGatewayIP == "172.20.10.1")
        #expect(vm.targetMode == .manual)
        #expect(vm.transportMode == .both)
        #expect(vm.heapFree == 188720)
        #expect(vm.uptimeMs == 7_200_000)

        // Acceptance Criteria Step 2 check:
        // "Feed simulated NODE_STATUS with uptimeMs = 7200000 -> Verify display reads 02:00:00"
        #expect(vm.formattedUptime == "02:00:00")
        #expect(vm.formattedUptimeDDHHMMSS == "00:02:00:00")

        // Free heap in KB: 188720 / 1024 = 184.296875 -> 184.3 KB
        #expect(vm.formattedHeapFree == "184.3 KB")
    }

    // MARK: - 6. Auto-Calibration Triggering (Acceptance Criteria 6)

    @Test func testCalibrationTrigger() {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        // Pre-calibrate with manual values
        vm.radarSweepViewModel.calibrator.setManualBaseline(
            mean: [Float](repeating: 25.0, count: 64),
            stdDev: [Float](repeating: 1.5, count: 64)
        )
        #expect(vm.radarSweepViewModel.calibrator.isCalibrated == true)

        // Trigger Calibration
        vm.triggerCalibration()

        // Calibrator must be reset to zero
        #expect(vm.radarSweepViewModel.calibrator.isCalibrated == false)
        #expect(vm.radarSweepViewModel.calibrator.sampleCount == 0)
        #expect(vm.calibrationProgress == 0.0)
    }

    // MARK: - 7. Reboot Node Dispatch (Acceptance Criteria 7)

    @Test func testRebootDispatch() async throws {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        let capture = PacketCapture()
        let dispatcher = vm.commandDispatcher
        dispatcher.customSendHandler = makeMockSendHandler(dispatcher: dispatcher, capture: capture)

        try await vm.dispatchReboot()

        let captured = capture.packet
        #expect(captured[8] == CommandID.reboot.rawValue) // Command ID 0x05
        // Little endian key 0xDEADBEEF: EF BE AD DE
        let key = UInt32(captured[11]) | (UInt32(captured[12]) << 8) |
                  (UInt32(captured[13]) << 16) | (UInt32(captured[14]) << 24)
        #expect(key == WireProtocolConstants.rebootKey) // 0xDEADBEEF
    }

    // MARK: - 8. Ingestion & Pause Lifecycle

    @Test func testIngestionAndPause() {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        let frame1 = makeCSIFrame(seq: 1)
        vm.ingestFrame(frame1)
        #expect(vm.radarSweepViewModel.frameBuffer.count == 1)

        // Toggle pause
        vm.togglePause()
        #expect(vm.isPaused == true)

        // Ingest frame 2 while paused -> should be dropped
        let frame2 = makeCSIFrame(seq: 2)
        vm.ingestFrame(frame2)
        #expect(vm.radarSweepViewModel.frameBuffer.count == 1)

        // Unpause
        vm.togglePause()
        #expect(vm.isPaused == false)

        let frame3 = makeCSIFrame(seq: 3)
        vm.ingestFrame(frame3)
        #expect(vm.radarSweepViewModel.frameBuffer.count == 2)
    }

    // MARK: - 9. Mock Serial Connection Lifecycle

    @Test func testConnectionLifecycle() {
        let vm = DashboardViewModel(
            transportManager: TransportManager(),
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        #expect(vm.isConnected == false)

        vm.connectSerial(portPath: "mock")
        #expect(vm.isConnected == true)

        vm.disconnect()
        #expect(vm.isConnected == false)
    }

    // MARK: - 10. Sequence Continuity & Metric Reset Tests

    @Test func testSequenceGapTrackingIgnoresTelemetryAndAcks() {
        let transportManager = TransportManager()
        let vm = DashboardViewModel(
            transportManager: transportManager,
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        // 1. Initial CSI frame (seq: 100)
        let frame1 = makeCSIFrame(seq: 100)
        transportManager.ingestCSIFrameForTesting(frame1)
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 1)
        #expect(vm.packetLossPercentage == 0.0)

        // 2. Telemetry NODE_STATUS packet arrives with seq: 1 (independent sequence space!)
        let status = NodeStatusTelemetry(
            sequenceNumber: 1,
            timestampUs: 2_000_000,
            heapFree: 180000,
            uptimeMs: 10000,
            wifiRssi: -50,
            actualHz: 20,
            droppedFrames: 0,
            transportMode: .usb,
            activeGatewayIP: "192.168.4.1",
            targetMode: .autoGateway
        )
        transportManager.ingestNodeStatusForTesting(status)
        // Must NOT inflate sequence gaps
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 1)

        // 3. CommandAck arrives with seq: 101 (independent transaction ID space!)
        let ack = CommandAck(sequenceNumber: 101, commandId: 0x01, statusCode: .success)
        transportManager.ingestCommandAckForTesting(ack)
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 1)

        // 4. CSI frame with gap: seq 105 (expected 101, gap of 4)
        let frame2 = makeCSIFrame(seq: 105)
        transportManager.ingestCSIFrameForTesting(frame2)
        #expect(vm.droppedSequenceGaps == 4)
        #expect(vm.totalFramesReceived == 2)
        #expect(vm.packetLossPercentage > 50.0)

        // 5. Out-of-order or duplicate frame (seq 103) should not add false gaps
        let frameOld = makeCSIFrame(seq: 103)
        transportManager.ingestCSIFrameForTesting(frameOld)
        #expect(vm.droppedSequenceGaps == 4)

        // 6. Disconnecting cleanly resets metrics
        vm.disconnect()
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 0)
        #expect(vm.packetLossPercentage == 0.0)
    }

    @Test func testNodeRebootDetectionResetsMetrics() {
        let transportManager = TransportManager()
        let vm = DashboardViewModel(
            transportManager: transportManager,
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        // Simulate established state with uptime = 60,000 ms and some gaps
        let frame1 = makeCSIFrame(seq: 50)
        transportManager.ingestCSIFrameForTesting(frame1)
        let frame2 = makeCSIFrame(seq: 55)
        transportManager.ingestCSIFrameForTesting(frame2)
        #expect(vm.droppedSequenceGaps == 4)

        let initialStatus = NodeStatusTelemetry(
            sequenceNumber: 50,
            timestampUs: 60_000_000,
            heapFree: 180000,
            uptimeMs: 60_000,
            wifiRssi: -50,
            actualHz: 20,
            droppedFrames: 0,
            transportMode: .usb,
            activeGatewayIP: "192.168.4.1",
            targetMode: .autoGateway
        )
        transportManager.ingestNodeStatusForTesting(initialStatus)
        #expect(vm.uptimeMs == 60_000)
        #expect(vm.droppedSequenceGaps == 4)

        // Simulate reboot: uptime drops to 1,000 ms
        let rebootStatus = NodeStatusTelemetry(
            sequenceNumber: 1,
            timestampUs: 1_000_000,
            heapFree: 190000,
            uptimeMs: 1_000,
            wifiRssi: -50,
            actualHz: 20,
            droppedFrames: 0,
            transportMode: .usb,
            activeGatewayIP: "192.168.4.1",
            targetMode: .autoGateway
        )
        transportManager.ingestNodeStatusForTesting(rebootStatus)
        #expect(vm.uptimeMs == 1_000)
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 0)
        #expect(vm.packetLossPercentage == 0.0)
    }
}
