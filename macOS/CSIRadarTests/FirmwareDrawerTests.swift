//
//  FirmwareDrawerTests.swift
//  CSIRadarTests
//
//  Tests for Firmware Configuration, NVS Wire Commands, Binary Log Streaming,
//  Sequence Gap Isolation, and LogStore filtering.
//

import Foundation
import Testing
@testable import CSIRadar

@Suite("FirmwareDrawerTests")
struct FirmwareDrawerTests {

    // MARK: - 1. WireProtocol 0x05 LOG_MSG Binary Parsing & CRC-16

    @Test func testLogMsgParsingAndCRC() throws {
        var raw = Data()
        // Header (15 bytes)
        raw.append(contentsOf: [0xC5, 0x11]) // Magic
        raw.append(0x05)                     // PacketType.logMsg
        raw.append(0x01)                     // Version
        raw.append(contentsOf: [0x2A, 0x00, 0x00, 0x00]) // Seq: 42
        raw.append(LogLevel.warn.rawValue)                // Level: WARN (1)
        raw.append(contentsOf: [0x40, 0xE2, 0x01, 0x00]) // UptimeMs: 123456
        let msg = "Wi-Fi link warning"
        let msgBytes = Array(msg.utf8)
        let msgLen = UInt16(msgBytes.count)
        raw.append(UInt8(msgLen & 0xFF))
        raw.append(UInt8((msgLen >> 8) & 0xFF))
        raw.append(contentsOf: msgBytes)

        // CRC-16 calculation over header + payload
        let crc = WireProtocolParser.crc16(raw)
        raw.append(UInt8(crc & 0xFF))
        raw.append(UInt8((crc >> 8) & 0xFF))

        // Parse raw packet directly
        let parsed = try WireProtocolParser.parsePacket(raw)
        guard case .logMsg(let entry) = parsed else {
            Issue.record("Expected .logMsg parsed packet")
            return
        }

        #expect(entry.level == .warn)
        #expect(entry.uptimeMs == 123456)
        #expect(entry.message == msg)
        #expect(entry.source == .esp32)

        // Verify streaming parser callback via COBS framing
        let framedStream = COBSDecoder.frame(raw)

        let parser = WireProtocolParser()
        var receivedEntry: DeviceLogEntry?
        parser.onLogMsg = { entry in
            receivedEntry = entry
        }

        parser.ingestSerialBytes(framedStream)
        #expect(receivedEntry != nil)
        #expect(receivedEntry?.message == msg)
        #expect(receivedEntry?.level == .warn)
    }

    // MARK: - 2. New Command Encodings in CommandDispatcher

    @Test func testNewCommandEncodings() async throws {
        let dispatcher = CommandDispatcher()
        var lastSentPacket: Data?

        dispatcher.customSendHandler = { rawPacket, _ in
            lastSentPacket = rawPacket
            let seq = UInt32(rawPacket[4]) | (UInt32(rawPacket[5]) << 8) |
                      (UInt32(rawPacket[6]) << 16) | (UInt32(rawPacket[7]) << 24)
            let cmdId = rawPacket[8]
            Task {
                await Task.yield()
                let ack = CommandAck(sequenceNumber: seq, commandId: cmdId, statusCode: .success)
                dispatcher.handleAck(ack)
            }
        }

        // CMD_SET_WIFI (0x06)
        _ = try await dispatcher.setWifi(ssid: "MyNet", pass: "Secret123", sequenceNumber: 10)
        #expect(lastSentPacket != nil)
        if let pkt = lastSentPacket {
            #expect(pkt[8] == CommandID.setWifi.rawValue)
            let payloadLen = Int(UInt16(pkt[9]) | (UInt16(pkt[10]) << 8))
            #expect(payloadLen == 1 + 5 + 1 + 9) // 16 bytes
            #expect(pkt[11] == 5) // ssidLen
            let ssidStr = String(decoding: pkt.subdata(in: 12..<17), as: UTF8.self)
            #expect(ssidStr == "MyNet")
            #expect(pkt[17] == 9) // passLen
            let passStr = String(decoding: pkt.subdata(in: 18..<27), as: UTF8.self)
            #expect(passStr == "Secret123")
        }

        // CMD_SET_UDP_PORT (0x07)
        _ = try await dispatcher.setUDPPort(port: 5555, sequenceNumber: 11)
        if let pkt = lastSentPacket {
            #expect(pkt[8] == CommandID.setUdpPort.rawValue)
            let port = UInt16(pkt[11]) | (UInt16(pkt[12]) << 8)
            #expect(port == 5555)
        }

        // CMD_SET_CSI_FILTERS (0x08)
        _ = try await dispatcher.setCSIFilters(lltf: true, htltf: true, stbc: false, ltfMerge: true, sequenceNumber: 12)
        if let pkt = lastSentPacket {
            #expect(pkt[8] == CommandID.setCsiFilters.rawValue)
            // bit0=lltf(1), bit1=htltf(1), bit2=stbc(0), bit3=ltf_merge(1) => 1 | 2 | 8 = 11 (0x0B)
            #expect(pkt[11] == 0x0B)
        }

        // CMD_GET_CONFIG (0x09)
        _ = try await dispatcher.getConfig(sequenceNumber: 13)
        if let pkt = lastSentPacket {
            #expect(pkt[8] == CommandID.getConfig.rawValue)
            let payloadLen = Int(UInt16(pkt[9]) | (UInt16(pkt[10]) << 8))
            #expect(payloadLen == 0)
        }

        // CMD_FACTORY_RESET (0x0A)
        _ = try await dispatcher.factoryReset(sequenceNumber: 14)
        if let pkt = lastSentPacket {
            #expect(pkt[8] == CommandID.factoryReset.rawValue)
            let payloadLen = Int(UInt16(pkt[9]) | (UInt16(pkt[10]) << 8))
            #expect(payloadLen == 0)
        }
    }

    // MARK: - 3. DeviceNVSConfig Payload Deserialization

    @Test func testDeviceNVSConfigPayloadParsing() {
        var payload = Data(count: 111)

        // wifi_ssid (33 bytes) -> "Office-AP"
        let ssidBytes = Array("Office-AP".utf8)
        for i in 0..<ssidBytes.count { payload[i] = ssidBytes[i] }

        // wifi_pass (65 bytes) -> "Pass12345"
        let passBytes = Array("Pass12345".utf8)
        for i in 0..<passBytes.count { payload[33 + i] = passBytes[i] }

        // sampleRateHz (2 bytes LE) -> 40
        payload[98] = 40
        payload[99] = 0

        // probeIP (4 bytes) -> 192.168.1.50
        payload[100] = 192
        payload[101] = 168
        payload[102] = 1
        payload[103] = 50

        // transportMode (1 byte) -> UDP (2)
        payload[104] = 2

        // udpPort (2 bytes LE) -> 5000 (0x1388)
        payload[105] = 0x88
        payload[106] = 0x13

        // CSI Filters
        payload[107] = 1 // lltf
        payload[108] = 0 // htltf
        payload[109] = 1 // stbc
        payload[110] = 0 // merge

        let cfg = DeviceNVSConfig.parseFromPayload(payload)
        #expect(cfg != nil)
        #expect(cfg?.wifiSSID == "Office-AP")
        #expect(cfg?.wifiPass == "Pass12345")
        #expect(cfg?.sampleRateHz == 40)
        #expect(cfg?.probeIP == "192.168.1.50")
        #expect(cfg?.transportMode == .udp)
        #expect(cfg?.udpPort == 5000)
        #expect(cfg?.csiLLTF == true)
        #expect(cfg?.csiHTLTF == false)
        #expect(cfg?.csiSTBCHTLTF2 == true)
        #expect(cfg?.csiLTFMerge == false)
    }

    // MARK: - 4. Sequence Gap Isolation for LOG_MSG

    @Test @MainActor func testLogMsgDoesNotAffectSequenceGapTracking() {
        let transportManager = TransportManager()
        let vm = DashboardViewModel(
            transportManager: transportManager,
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        // 1. Initial CSI frame
        let frame1 = makeCSIFrame(seq: 100)
        transportManager.ingestCSIFrameForTesting(frame1)
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 1)
        #expect(vm.packetLossPercentage == 0.0)

        // 2. High stream of LOG_MSG packets with non-contiguous sequence numbers
        let logEntry1 = DeviceLogEntry(uptimeMs: 1000, source: .esp32, level: .info, message: "Booting")
        let logEntry2 = DeviceLogEntry(uptimeMs: 1050, source: .esp32, level: .debug, message: "Wi-Fi connecting")
        let logEntry3 = DeviceLogEntry(uptimeMs: 2000, source: .esp32, level: .info, message: "Wi-Fi connected")

        transportManager.ingestLogMsgForTesting(logEntry1)
        transportManager.ingestLogMsgForTesting(logEntry2)
        transportManager.ingestLogMsgForTesting(logEntry3)

        // Gaps and frame count must be completely untouched
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 1)
        #expect(vm.packetLossPercentage == 0.0)

        // 3. Next sequential CSI frame arrives
        let frame2 = makeCSIFrame(seq: 101)
        transportManager.ingestCSIFrameForTesting(frame2)
        #expect(vm.droppedSequenceGaps == 0)
        #expect(vm.totalFramesReceived == 2)
        #expect(vm.packetLossPercentage == 0.0)
    }

    // MARK: - 5. LogStore Ring Buffer & Filtering

    @Test @MainActor func testLogStoreBufferingAndFiltering() {
        let store = LogStore.shared
        store.clear()
        #expect(store.entries.isEmpty)

        store.log(.app, level: .info, message: "System booted")
        store.log(.flasher, level: .error, message: "Flash failed: permission denied")
        store.log(.esp32, level: .warn, message: "Wi-Fi RSSI weak")
        store.log(.app, level: .debug, message: "Frame parsed cleanly")

        #expect(store.entries.count == 4)

        // Level Filter
        store.filterLevel = .error
        #expect(store.filteredEntries.count == 1)
        #expect(store.filteredEntries.first?.message.contains("Flash failed") == true)

        store.filterLevel = .all

        // Source Filter
        store.filterSource = .flasher
        #expect(store.filteredEntries.count == 1)
        #expect(store.filteredEntries.first?.source == .flasher)

        store.filterSource = .all

        // Search Query Filter
        store.searchText = "RSSI"
        #expect(store.filteredEntries.count == 1)
        #expect(store.filteredEntries.first?.message == "Wi-Fi RSSI weak")

        store.searchText = ""

        // Formatted Text Export
        let text = store.exportLogsText()
        #expect(text.contains("System booted"))
        #expect(text.contains("[FLASHER]"))
        #expect(text.contains("[WARN]"))

        store.clear()
        #expect(store.entries.isEmpty)
    }

    // MARK: - 6. Draft Credentials Preservation

    @Test @MainActor func testDraftCredentialsPreservationDuringTelemetryAndFetch() {
        let transportManager = TransportManager()
        let vm = DashboardViewModel(
            transportManager: transportManager,
            radarSweepViewModel: RadarSweepViewModel(startTimer: false)
        )

        // 1. Initial state: opening drawer initializes credentials
        vm.activeNVSConfig.wifiSSID = "InitialSSID"
        vm.activeNVSConfig.wifiPass = "InitialPass"
        #expect(vm.hasPopulatedCredentialsOnInitialOpen == false)

        vm.isDrawerOpen = true
        #expect(vm.hasPopulatedCredentialsOnInitialOpen == true)
        #expect(vm.draftWifiSSID == "InitialSSID")
        #expect(vm.draftWifiPass == "InitialPass")

        // 2. User edits draft credentials in the UI
        vm.draftWifiSSID = "UserEditedSSID"
        vm.draftWifiPass = "UserEditedPass"

        // 3. Background telemetry arrives (NODE_STATUS)
        let status = NodeStatusTelemetry(
            sequenceNumber: 1,
            timestampUs: 100_000,
            heapFree: 250000,
            uptimeMs: 5000,
            wifiRssi: -50,
            actualHz: 20,
            droppedFrames: 0,
            transportMode: .usb,
            activeGatewayIP: "192.168.1.1",
            targetMode: .autoGateway
        )
        transportManager.ingestNodeStatusForTesting(status)

        // Draft credentials MUST NOT be overwritten
        #expect(vm.draftWifiSSID == "UserEditedSSID")
        #expect(vm.draftWifiPass == "UserEditedPass")

        // 4. Background config sync without explicit credential request
        vm.activeNVSConfig.wifiSSID = "NodeUpdatedSSID"
        vm.activeNVSConfig.wifiPass = "NodeUpdatedPass"
        vm.syncDraftConfigFromActive(populateCredentials: false)

        // Draft credentials STILL preserved
        #expect(vm.draftWifiSSID == "UserEditedSSID")
        #expect(vm.draftWifiPass == "UserEditedPass")

        // 5. Explicit "Read from Node" sync
        vm.syncDraftConfigFromActive(populateCredentials: true)
        #expect(vm.draftWifiSSID == "NodeUpdatedSSID")
        #expect(vm.draftWifiPass == "NodeUpdatedPass")
    }

    // MARK: - Helper

    private func makeCSIFrame(seq: UInt32) -> CSIRawFrame {
        let sc = (0..<56).map { _ in CSISubcarrier(i: 10, q: -10) }
        var iq = [Int8]()
        for s in sc { iq.append(s.i); iq.append(s.q) }
        return CSIRawFrame(
            sequenceNumber: seq,
            timestampUs: UInt64(seq) * 50_000,
            rssi: -55,
            channel: 6,
            csiRateHz: 20,
            numSubcarriers: 56,
            subcarriers: sc,
            iqData: iq
        )
    }
}
