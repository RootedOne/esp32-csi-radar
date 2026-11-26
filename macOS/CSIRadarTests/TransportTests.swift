//
//  TransportTests.swift
//  CSIRadarTests
//
//  Comprehensive Unit Test Suite & Golden Vector Verification for Task 03
//  Conforms strictly to WIRE_PROTOCOL.md Section 7 and TASK-03.md.
//

import Foundation
import Testing
@testable import CSIRadar

@Suite("TransportTests")
struct TransportTests {

    // MARK: - Section 7 Golden Vector Hex Constants

    static let tv1RawHex = "c5110101e903000080f0fa0200000000c406140004000afb0cfc0bfa09fdf2e0"
    static let tv1CobsHex = "0007c5110101e903010580f0fa0201010104c4061402040b0afb0cfc0bfa09fdf2e000"

    static let tv2RawHex = "c5110101d007000000e1f50500000000d00114004000c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02000002fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec20115"
    static let tv2CobsHex = "0007c5110101d007010104e1f50501010104d00114024041c040c23ec43cc63ac838ca36cc34ce32d030d22ed42cd62ad828da26dc24de22e020e21ee41ce61ae818ea16ec14ee12f010f20ef40cf60af808fa06fc04fe02014102fe04fc06fa08f80af60cf40ef210f012ee14ec16ea18e81ae61ce41ee220e022de24dc26da28d82ad62cd42ed230d032ce34cc36ca38c83ac63cc43ec2011500"

    static let tv3RawHex = "c511020165000000010200320046d7"
    static let tv3CobsHex = "0006c511020165010103010202320346d700"

    static let tv4RawHex = "c511020166000000020100032ca2"
    static let tv4CobsHex = "0006c511020166010103020104032ca200"

    static let tv5RawHex = "c511020167000000030400c0a801640890"
    static let tv5CobsHex = "0006c511020167010103030407c0a80164089000"

    static let tv6RawHex = "c51102016800000003040000000000b1a3"
    static let tv6CobsHex = "0006c51102016801010303040101010103b1a300"

    static let tv7RawHex = "c5110201690000000400000fae"
    static let tv7CobsHex = "0006c5110201690101020401030fae00"

    static let tv8RawHex = "c51102016a000000050400efbeadde4c56"
    static let tv8CobsHex = "0006c51102016a010103050407efbeadde4c5600"

    static let tv9RawHex = "c511040165000000010000006985"
    static let tv9CobsHex = "0006c51104016501010201010103698500"

    static let tv10RawHex = "c51103012a000000b018dcdf0200000000d002003930000000000000c914000000000003c0a8040100a17e"
    static let tv10CobsHex = "0006c51103012a010106b018dcdf0201010103d002033930010101010103c914010101010603c0a8040103a17e00"

    // MARK: - Step 1: CRC-16 Verification

    @Test func testCRC16StandardCheck() {
        let asciiCheck = Data("123456789".utf8)
        let crc = WireProtocolParser.crc16(asciiCheck)
        #expect(crc == 0x29B1)
    }

    @Test func testCRC16AllGoldenVectors() {
        let vectors: [(String, UInt16, String)] = [
            (Self.tv1RawHex, 0xE0F2, "TV1"),
            (Self.tv2RawHex, 0x1501, "TV2"),
            (Self.tv3RawHex, 0xD746, "TV3"),
            (Self.tv4RawHex, 0xA22C, "TV4"),
            (Self.tv5RawHex, 0x9008, "TV5"),
            (Self.tv6RawHex, 0xA3B1, "TV6"),
            (Self.tv7RawHex, 0xAE0F, "TV7"),
            (Self.tv8RawHex, 0x564C, "TV8"),
            (Self.tv9RawHex, 0x8569, "TV9"),
            (Self.tv10RawHex, 0x7EA1, "TV10")
        ]

        for (rawHex, expectedCRC, name) in vectors {
            guard let rawData = Data(hexString: rawHex) else {
                Issue.record("Failed to decode hex for \(name)")
                continue
            }
            let payloadLen = rawData.count - 2
            let computedCRC = WireProtocolParser.crc16(rawData.subdata(in: 0..<payloadLen))
            let receivedCRC = UInt16(rawData[payloadLen]) | (UInt16(rawData[payloadLen + 1]) << 8)

            #expect(computedCRC == expectedCRC, "Computed CRC mismatch for \(name)")
            #expect(receivedCRC == expectedCRC, "Wire CRC mismatch for \(name)")
        }
    }

    // MARK: - Step 2: COBS Encoding & Decoding Golden Tests

    @Test func testCOBSEncodingGoldenVectors() {
        let pairs: [(String, String, String)] = [
            (Self.tv1RawHex, Self.tv1CobsHex, "TV1"),
            (Self.tv2RawHex, Self.tv2CobsHex, "TV2"),
            (Self.tv3RawHex, Self.tv3CobsHex, "TV3"),
            (Self.tv4RawHex, Self.tv4CobsHex, "TV4"),
            (Self.tv5RawHex, Self.tv5CobsHex, "TV5"),
            (Self.tv6RawHex, Self.tv6CobsHex, "TV6"),
            (Self.tv7RawHex, Self.tv7CobsHex, "TV7"),
            (Self.tv8RawHex, Self.tv8CobsHex, "TV8"),
            (Self.tv9RawHex, Self.tv9CobsHex, "TV9"),
            (Self.tv10RawHex, Self.tv10CobsHex, "TV10")
        ]

        for (rawHex, cobsHex, name) in pairs {
            let raw = Data(hexString: rawHex)!
            let framed = COBSDecoder.frame(raw)
            #expect(framed.hexEncodedString() == cobsHex, "COBS framing mismatch for \(name)")
        }
    }

    @Test func testCOBSDecodingGoldenVectors() {
        let pairs: [(String, String, String)] = [
            (Self.tv1CobsHex, Self.tv1RawHex, "TV1"),
            (Self.tv2CobsHex, Self.tv2RawHex, "TV2"),
            (Self.tv3CobsHex, Self.tv3RawHex, "TV3"),
            (Self.tv4CobsHex, Self.tv4RawHex, "TV4"),
            (Self.tv5CobsHex, Self.tv5RawHex, "TV5"),
            (Self.tv6CobsHex, Self.tv6RawHex, "TV6"),
            (Self.tv7CobsHex, Self.tv7RawHex, "TV7"),
            (Self.tv8CobsHex, Self.tv8RawHex, "TV8"),
            (Self.tv9CobsHex, Self.tv9RawHex, "TV9"),
            (Self.tv10CobsHex, Self.tv10RawHex, "TV10")
        ]

        for (cobsHex, rawHex, name) in pairs {
            let framed = Data(hexString: cobsHex)!
            let expectedRaw = Data(hexString: rawHex)!
            let decoded = COBSDecoder.deframe(framed)
            #expect(decoded == expectedRaw, "COBS deframing mismatch for \(name)")
        }
    }

    @Test func testCOBSStreamingAndFragmentation() {
        let decoder = COBSDecoder()
        var received = [Data]()
        decoder.onFrameDecoded = { received.append($0) }

        let fullStream = Data(hexString: Self.tv1CobsHex)! + Data(hexString: Self.tv2CobsHex)!

        // Slice into arbitrary fragmented chunks (1 byte, 7 bytes, 15 bytes, 3 bytes, etc.)
        let chunkSizes = [1, 7, 15, 3, 20, 11, 4, 18, 50, 100]
        var offset = 0
        var sizeIndex = 0

        while offset < fullStream.count {
            let size = min(chunkSizes[sizeIndex % chunkSizes.count], fullStream.count - offset)
            let chunk = fullStream.subdata(in: offset..<(offset + size))
            decoder.processBytes(chunk)
            offset += size
            sizeIndex += 1
        }

        #expect(received.count == 2, "Streaming decoder must yield exactly 2 frames")
        #expect(received[0] == Data(hexString: Self.tv1RawHex)!)
        #expect(received[1] == Data(hexString: Self.tv2RawHex)!)
    }

    @Test func testCOBSLeadingZeroFlushingAndCorruptedFrame() {
        let decoder = COBSDecoder()
        var received = [Data]()
        var errors = [String]()
        decoder.onFrameDecoded = { received.append($0) }
        decoder.onError = { errors.append($0) }

        // Multiple leading zeros, then valid TV3 frame, then a corrupted slice, then valid TV4 frame
        var stream = Data([0x00, 0x00, 0x00])
        stream.append(Data(hexString: Self.tv3CobsHex)!)
        // Corrupt frame: offset points beyond boundary
        stream.append(Data([0xFF, 0x01, 0x02, 0x00]))
        stream.append(Data(hexString: Self.tv4CobsHex)!)

        decoder.processBytes(stream)

        #expect(received.count == 2, "Decoder must recover both valid frames despite corruption")
        #expect(received[0] == Data(hexString: Self.tv3RawHex)!)
        #expect(received[1] == Data(hexString: Self.tv4RawHex)!)
        #expect(!errors.isEmpty, "Decoder must log error for corrupt slice")
    }

    // MARK: - Step 3: CSI Frame Parsing (TV2, N=64)

    @Test func testCSIDataFrameParsingTV2() throws {
        let tv2Raw = Data(hexString: Self.tv2RawHex)!
        let parsed = try WireProtocolParser.parsePacket(tv2Raw)

        guard case .csiData(let frame) = parsed else {
            Issue.record("Expected .csiData packet")
            return
        }

        #expect(frame.sequenceNumber == 2000)
        #expect(frame.sequence == 2000)
        #expect(frame.timestampUs == 100_000_000)
        #expect(frame.rssi == -48)
        #expect(frame.channel == 1)
        #expect(frame.csiRateHz == 20)
        #expect(frame.numSubcarriers == 64)
        #expect(frame.subcarriers.count == 64)
        #expect(frame.iqData.count == 128)

        // First subcarrier from TV2: raw I/Q = 0xC0 (-64), 0x40 (64)
        #expect(frame.subcarriers[0].i == -64)
        #expect(frame.subcarriers[0].q == 64)
        #expect(frame.amplitudes.count == 64)
        #expect(frame.phases.count == 64)
        let expectedAmp = sqrt(Float(-64 * -64 + 64 * 64))
        #expect(abs(frame.amplitudes[0] - expectedAmp) < 0.001)
    }

    // MARK: - Step 4: Node Status Telemetry Parsing (TV10)

    @Test func testNodeStatusParsingTV10() throws {
        let tv10Raw = Data(hexString: Self.tv10RawHex)!
        let parsed = try WireProtocolParser.parsePacket(tv10Raw)

        guard case .nodeStatus(let status) = parsed else {
            Issue.record("Expected .nodeStatus packet")
            return
        }

        #expect(status.sequenceNumber == 42)
        #expect(status.sequence == 42)
        #expect(status.timestampUs == 12_345_678_000)
        #expect(status.heapFree == 184320)
        #expect(status.uptimeMs == 12345)
        #expect(status.wifiRssi == -55)
        #expect(status.wifiRSSI == -55)
        #expect(status.actualHz == 20)
        #expect(status.droppedFrames == 0)
        #expect(status.transportMode == .both)
        #expect(status.activeGatewayIP == "192.168.4.1")
        #expect(status.targetMode == .autoGateway)
        #expect(!status.isManualTarget)
    }

    // MARK: - Step 5: Command ACK Parsing (TV9)

    @Test func testCommandAckParsingTV9() throws {
        let tv9Raw = Data(hexString: Self.tv9RawHex)!
        let parsed = try WireProtocolParser.parsePacket(tv9Raw)

        guard case .commandAck(let ack) = parsed else {
            Issue.record("Expected .commandAck packet")
            return
        }

        #expect(ack.sequenceNumber == 101)
        #expect(ack.sequence == 101)
        #expect(ack.commandId == 0x01)
        #expect(ack.command == .setRate)
        #expect(ack.statusCode == .success)
        #expect(ack.isSuccess)
        #expect(ack.responsePayload.isEmpty)
    }

    // MARK: - Step 6: Command Packet Builders (TV3 through TV8)

    @Test func testCommandEncodingTV3ThroughTV8() throws {
        // TV3: setRate(50 Hz, seq 101)
        var ratePayload = Data()
        var r50: UInt16 = 50
        withUnsafeBytes(of: &r50) { ratePayload.append(contentsOf: $0) }
        let tv3Built = CommandDispatcher.buildCommand(sequence: 101, commandId: .setRate, payload: ratePayload)
        #expect(tv3Built.hexEncodedString() == Self.tv3RawHex, "TV3 command encoding mismatch")

        // TV4: setTransport(.both, seq 102)
        let tv4Built = CommandDispatcher.buildCommand(sequence: 102, commandId: .setTransport, payload: Data([TransportMode.both.rawValue]))
        #expect(tv4Built.hexEncodedString() == Self.tv4RawHex, "TV4 command encoding mismatch")

        // TV5: setTargetIP("192.168.1.100", seq 103)
        let tv5Payload = Data([192, 168, 1, 100])
        let tv5Built = CommandDispatcher.buildCommand(sequence: 103, commandId: .setTargetIP, payload: tv5Payload)
        #expect(tv5Built.hexEncodedString() == Self.tv5RawHex, "TV5 command encoding mismatch")

        // TV6: setTargetIP("0.0.0.0", seq 104)
        let tv6Payload = Data([0, 0, 0, 0])
        let tv6Built = CommandDispatcher.buildCommand(sequence: 104, commandId: .setTargetIP, payload: tv6Payload)
        #expect(tv6Built.hexEncodedString() == Self.tv6RawHex, "TV6 command encoding mismatch")

        // TV7: requestNodeStatus(seq 105)
        let tv7Built = CommandDispatcher.buildCommand(sequence: 105, commandId: .pingStatus, payload: Data())
        #expect(tv7Built.hexEncodedString() == Self.tv7RawHex, "TV7 command encoding mismatch")

        // TV8: rebootNode(0xDEADBEEF, seq 106)
        var key: UInt32 = WireProtocolConstants.rebootKey
        var keyPayload = Data()
        withUnsafeBytes(of: &key) { keyPayload.append(contentsOf: $0) }
        let tv8Built = CommandDispatcher.buildCommand(sequence: 106, commandId: .reboot, payload: keyPayload)
        #expect(tv8Built.hexEncodedString() == Self.tv8RawHex, "TV8 command encoding mismatch")
    }

    // MARK: - Step 7: Hot-Switching & Deduplication

    @Test func testHotSwitchingAndDeduplication() {
        let manager = TransportManager(initialMode: .usb)
        var receivedFrames = [CSIRawFrame]()
        manager.onCSIFrame = { receivedFrames.append($0) }

        // Mode: .usb
        let tv2Cobs = Data(hexString: Self.tv2CobsHex)!
        let tv2Raw = Data(hexString: Self.tv2RawHex)!

        manager.ingestSerialData(tv2Cobs)
        #expect(receivedFrames.count == 1)

        // Hot-switch to .both
        manager.setTransportMode(.both)
        #expect(manager.mode == .both)

        // Ingest duplicate frame with same sequence (2000) over UDP
        manager.ingestUDPData(tv2Raw)
        #expect(receivedFrames.count == 1, "Duplicate frame must be discarded in .both mode")
        #expect(manager.metrics.duplicateFrames == 1)

        // Ingest new frame (seq 2001) over Serial and UDP concurrently
        var newFrameRaw = tv2Raw
        newFrameRaw[4] = 0xD1
        newFrameRaw[5] = 0x07
        let newCRC = WireProtocolParser.crc16(newFrameRaw.subdata(in: 0..<(newFrameRaw.count - 2)))
        newFrameRaw[newFrameRaw.count - 2] = UInt8(newCRC & 0xFF)
        newFrameRaw[newFrameRaw.count - 1] = UInt8((newCRC >> 8) & 0xFF)
        let newFrameCobs = COBSDecoder.frame(newFrameRaw)

        manager.ingestSerialData(newFrameCobs)
        manager.ingestUDPData(newFrameRaw)

        #expect(receivedFrames.count == 2, "Second unique frame must be received exactly once")
        #expect(manager.metrics.duplicateFrames == 2, "Second copy arriving via UDP must increment duplicates")

        // Hot-switch to .udp
        manager.setTransportMode(.udp)
        #expect(manager.mode == .udp)
    }

    // MARK: - Step 8: 100 Hz Ingestion Throughput Benchmark

    @Test func testThroughput100HzBenchmark() {
        let parser = WireProtocolParser()
        var parsedCount = 0
        parser.onCSIData = { _ in parsedCount += 1 }

        let frameData = Data(hexString: Self.tv2RawHex)!
        let iterations = 1000

        let startTime = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            parser.ingestUDPPacket(frameData)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime

        #expect(parsedCount == iterations, "All 1,000 frames must be parsed")
        #expect(elapsed < 10.0, "1,000 frames @ 100 Hz equivalent must process in < 10.0s (actual: \(elapsed)s)")
    }

    // MARK: - Review Target Aliases & Dedicated Verification Targets (V-P2-01 to V-P2-12)

    @Test func testUDPDatagramIngest() throws {
        let udp = UDPTransport()
        try udp.start(port: WireProtocolConstants.defaultUDPPort)
        #expect(udp.port == 5005)

        var receivedData: Data?
        udp.onDatagramReceived = { receivedData = $0 }

        // Inject raw TV2 binary datagram directly without COBS framing
        let tv2Raw = Data(hexString: Self.tv2RawHex)!
        udp.injectDatagramForTesting(tv2Raw)

        #expect(receivedData == tv2Raw)

        // Parse datagram and verify CRC-16
        let parsed = try WireProtocolParser.parsePacket(receivedData!)
        guard case .csiData(let frame) = parsed else {
            Issue.record("Expected .csiData packet")
            return
        }
        #expect(frame.sequenceNumber == 2000)
        #expect(frame.numSubcarriers == 64)

        udp.stop()
    }

    @Test func testCRC16GoldenVectors() {
        testCRC16StandardCheck()
        testCRC16AllGoldenVectors()
    }

    @Test func test100HzIngestion() {
        testThroughput100HzBenchmark()
    }

    @Test func testCommandDispatcherEncoding() throws {
        try testCommandEncodingTV3ThroughTV8()
    }

    @Test func testTargetIPCommand() async throws {
        // TV6 formatting check: setTargetIP("0.0.0.0") -> 0x00000000
        let tv6Payload = Data([0, 0, 0, 0])
        let tv6Built = CommandDispatcher.buildCommand(sequence: 104, commandId: .setTargetIP, payload: tv6Payload)
        #expect(tv6Built.hexEncodedString() == Self.tv6RawHex)

        // CommandDispatcher round-trip simulation with ACK
        let dispatcher = CommandDispatcher()
        dispatcher.customSendHandler = { rawPacket, _ in
            #expect(rawPacket.hexEncodedString() == Self.tv6RawHex)
            let ack = CommandAck(sequenceNumber: 104, commandId: CommandID.setTargetIP.rawValue, statusCode: .success)
            dispatcher.handleAck(ack)
        }

        let ack = try await dispatcher.setTargetIP(ipString: "0.0.0.0", sequenceNumber: 104)
        #expect(ack.isSuccess)
        #expect(ack.commandId == CommandID.setTargetIP.rawValue)
        #expect(ack.sequenceNumber == 104)
    }

    // MARK: - Auditor Fix Tests: Sub-Slice Ingestion & Thread Safety

    @Test func testSubSliceDataIngestion() throws {
        let rawTV2 = Data(hexString: Self.tv2RawHex)!
        // Wrap TV2 raw data inside a larger buffer with prefix and suffix padding
        let paddingPrefix = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
        let paddingSuffix = Data([0x11, 0x22, 0x33])
        let paddedRaw = paddingPrefix + rawTV2 + paddingSuffix

        let start = paddingPrefix.count
        let end = start + rawTV2.count
        let rawSlice = paddedRaw[start..<end]
        #expect(rawSlice.startIndex == 5)
        #expect(rawSlice.count == rawTV2.count)

        // 1. parsePacket with sub-slice
        let parsed = try WireProtocolParser.parsePacket(rawSlice)
        guard case .csiData(let frame) = parsed else {
            Issue.record("Expected .csiData from sliced packet")
            return
        }
        #expect(frame.sequenceNumber == 2000)
        #expect(frame.numSubcarriers == 64)

        // 2. Parser instance streaming & UDP ingestion with slice
        let parser = WireProtocolParser()
        var receivedFrame: CSIRawFrame?
        parser.onCSIData = { receivedFrame = $0 }
        parser.ingestUDPPacket(rawSlice)
        #expect(receivedFrame?.sequenceNumber == 2000)

        // 3. COBS encode with sub-slice
        let encodedFromSlice = COBSDecoder.encode(rawSlice)
        #expect(!encodedFromSlice.isEmpty)

        // 4. COBS deframe and decode with sub-slice
        let cobsTV2 = Data(hexString: Self.tv2CobsHex)!
        let paddedCobs = Data([0xFF, 0xFE, 0xFD]) + cobsTV2 + Data([0x00, 0x01])
        let cStart = 3
        let cEnd = cStart + cobsTV2.count
        let cobsSlice = paddedCobs[cStart..<cEnd]
        #expect(cobsSlice.startIndex == 3)

        let deframed = COBSDecoder.deframe(cobsSlice)
        #expect(deframed == rawTV2)

        // 5. Streaming COBSDecoder with sub-slice
        let decoder = COBSDecoder()
        var streamDecoded = [Data]()
        decoder.onFrameDecoded = { streamDecoded.append($0) }
        decoder.processBytes(cobsSlice)
        #expect(streamDecoded.count == 1)
        #expect(streamDecoded.first == rawTV2)

        // 6. TransportManager slice ingestion
        let tm = TransportManager(initialMode: .both)
        var tmFrame: CSIRawFrame?
        tm.onCSIFrame = { tmFrame = $0 }
        tm.ingestUDPData(rawSlice)
        #expect(tmFrame?.sequenceNumber == 2000)
    }

    @Test func testUDPTransportDoubleResumeProtection() async throws {
        let udp = UDPTransport()
        // Sending over loopback UDP triggers both contentProcessed completion and connection cancellation.
        // The safeResume guard guarantees exactly one continuation resume without double-resume crash.
        try await udp.send(datagram: Data([0xDE, 0xAD]), to: "127.0.0.1", port: 5005)
    }

    @Test func testSerialTransportReentrantCloseOnFrameDecoded() throws {
        let transport = SerialTransport()
        transport.isMockMode = true
        try transport.open(port: "mock")
        #expect(transport.isConnected)

        var reentered = false
        transport.onFrameDecoded = { _ in
            // Re-entrant call: close and reopen transport while in frame callback
            transport.close()
            #expect(!transport.isConnected)
            try? transport.open(port: "mock")
            #expect(transport.isConnected)
            reentered = true
        }

        let tv3Cobs = Data(hexString: Self.tv3CobsHex)!
        transport.injectBytesForTesting(tv3Cobs)

        #expect(reentered, "Re-entrant close/open must succeed without deadlock")
        transport.close()
    }
}

// MARK: - Step 9: CommandDispatcher Unit Tests

@Suite("CommandDispatcherTests")
struct CommandDispatcherTests {

    @Test func testCommandDispatcherAsyncRoundTrip() async throws {
        let dispatcher = CommandDispatcher()

        dispatcher.customSendHandler = { rawPacket, _ in
            let seq = UInt32(rawPacket[4]) | (UInt32(rawPacket[5]) << 8) |
                      (UInt32(rawPacket[6]) << 16) | (UInt32(rawPacket[7]) << 24)
            let cmdId = rawPacket[8]

            Task {
                await Task.yield()
                let ack = CommandAck(sequenceNumber: seq, commandId: cmdId, statusCode: .success)
                dispatcher.handleAck(ack)
            }
        }

        let ack = try await dispatcher.setRate(targetHz: 50, sequenceNumber: 101)
        #expect(ack.sequenceNumber == 101)
        #expect(ack.commandId == 0x01)
        #expect(ack.statusCode == .success)
    }

    @Test func testCommandDispatcherTimeout() async {
        let dispatcher = CommandDispatcher()
        dispatcher.timeoutSeconds = 0.5

        dispatcher.customSendHandler = { _, _ in
            // Deliberately omit ACK to test 500 ms timeout
        }

        do {
            _ = try await dispatcher.requestNodeStatus(sequenceNumber: 999)
            Issue.record("Command must throw timeout error")
        } catch let err as CommandDispatcherError {
            if case .timeout(let seq, let cmdId) = err {
                #expect(seq == 999)
                #expect(cmdId == CommandID.pingStatus.rawValue)
            } else {
                Issue.record("Unexpected error type: \(err)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func testCommandDispatcherAllCommands() async throws {
        let dispatcher = CommandDispatcher()

        dispatcher.customSendHandler = { rawPacket, _ in
            let seq = UInt32(rawPacket[4]) | (UInt32(rawPacket[5]) << 8) |
                      (UInt32(rawPacket[6]) << 16) | (UInt32(rawPacket[7]) << 24)
            let cmdId = rawPacket[8]

            Task {
                await Task.yield()
                let ack = CommandAck(sequenceNumber: seq, commandId: cmdId, statusCode: .success)
                dispatcher.handleAck(ack)
            }
        }

        let ackTransport = try await dispatcher.setTransport(mode: .both, sequenceNumber: 102)
        #expect(ackTransport.sequenceNumber == 102)
        #expect(ackTransport.commandId == CommandID.setTransport.rawValue)

        let ackIP = try await dispatcher.setTargetIP(ipString: "192.168.1.100", sequenceNumber: 103)
        #expect(ackIP.sequenceNumber == 103)
        #expect(ackIP.commandId == CommandID.setTargetIP.rawValue)

        let ackReboot = try await dispatcher.rebootNode(key: 0xDEADBEEF, sequenceNumber: 106)
        #expect(ackReboot.sequenceNumber == 106)
        #expect(ackReboot.commandId == CommandID.reboot.rawValue)
    }
}

// MARK: - Hex String Data Helper

private extension Data {
    init?(hexString: String) {
        let clean = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var data = Data(capacity: clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let nextIndex = clean.index(index, offsetBy: 2)
            guard let b = UInt8(clean[index..<nextIndex], radix: 16) else { return nil }
            data.append(b)
            index = nextIndex
        }
        self = data
    }

    func hexEncodedString() -> String {
        return map { String(format: "%02x", $0) }.joined()
    }
}
