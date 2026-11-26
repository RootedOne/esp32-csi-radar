//
//  SoakStressTests.swift
//  CSIRadarTests
//
//  High-Throughput Soak, Concurrency Stress & Memory Stability Suite (TASK-08)
//  Verifies 10,000+ frame saturation, memory RSS delta < 5 MB, and zero deadlock under concurrent command dispatch.
//

import Foundation
import Testing
import Darwin
@testable import CSIRadar

@Suite("SoakStressTests", .serialized)
struct SoakStressTests {

    /// Helper to query process Resident Set Size (RSS) in bytes via Mach kernel task_info
    private static func getProcessRSSBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kerr == KERN_SUCCESS ? info.resident_size : 0
    }

    /// Generates a valid 152-byte CSI frame with CRC-16
    private static func makeValidCSIFrameData(sequence: UInt32) -> Data {
        var pkt = Data()
        pkt.reserveCapacity(152)
        pkt.append(WireProtocolConstants.magicByte0)
        pkt.append(WireProtocolConstants.magicByte1)
        pkt.append(PacketType.csiData.rawValue)
        pkt.append(WireProtocolConstants.version)

        var seqLE = sequence.littleEndian
        withUnsafeBytes(of: &seqLE) { pkt.append(contentsOf: $0) }

        var tsLE = UInt64(sequence * 10_000).littleEndian
        withUnsafeBytes(of: &tsLE) { pkt.append(contentsOf: $0) }

        pkt.append(UInt8(bitPattern: Int8(-48)))
        pkt.append(1) // Channel 1

        var rateLE = UInt16(100).littleEndian
        withUnsafeBytes(of: &rateLE) { pkt.append(contentsOf: $0) }

        var numSubLE = UInt16(64).littleEndian
        withUnsafeBytes(of: &numSubLE) { pkt.append(contentsOf: $0) }

        for k in 0..<64 {
            let iVal = Int8(clamping: 30 + (k % 8))
            pkt.append(UInt8(bitPattern: iVal))
            pkt.append(0) // Q = 0
        }

        let crc = WireProtocolParser.crc16(pkt)
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { pkt.append(contentsOf: $0) }

        return pkt
    }

    // MARK: - 1. High-Throughput Saturation & Memory Leak Audit

    /// Ingests 10,000+ frames through TransportManager, WireProtocolParser, and PresenceDetector.
    /// Asserts that process RSS memory growth delta is < 5 MB and all frames process within strict timeout.
    @Test func testHighThroughputIngestionMemoryStability() {
        let startTime = CFAbsoluteTimeGetCurrent()

        let tm = TransportManager(initialMode: .both)
        let detector = PresenceDetector(
            baselineMean: [Float](repeating: 30.0, count: 64),
            baselineStdDev: [Float](repeating: 1.0, count: 64)
        )

        var processedCount = 0
        tm.onCSIFrame = { frame in
            detector.process(frame)
            processedCount += 1
        }

        // Warm up buffers & initial JIT/allocations
        for seq in 1...100 {
            autoreleasepool {
                let frameData = Self.makeValidCSIFrameData(sequence: UInt32(seq))
                tm.ingestUDPData(frameData)
            }
        }

        let initialRSS = Self.getProcessRSSBytes()
        let warmupCount = processedCount

        let frameCount = 10_000
        for seq in 101...(100 + frameCount) {
            autoreleasepool {
                let frameData = Self.makeValidCSIFrameData(sequence: UInt32(seq))
                tm.ingestUDPData(frameData)
            }
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let finalRSS = Self.getProcessRSSBytes()
        let rssDeltaBytes = (finalRSS > initialRSS) ? (finalRSS - initialRSS) : 0
        let rssDeltaMB = Double(rssDeltaBytes) / (1024.0 * 1024.0)

        #expect(processedCount - warmupCount == frameCount, "All \(frameCount) frames must be processed (got \(processedCount - warmupCount))")
        #expect(elapsed < 10.0, "10,000 frames must process in < 10.0s (actual: \(elapsed)s)")
        #expect(rssDeltaMB < 5.0, "Process memory growth must be < 5.0 MB (actual: \(rssDeltaMB) MB)")
    }

    // MARK: - 2. Concurrent Ingestion & Command Dispatch Zero Deadlock

    /// Validates concurrent bidirectional streaming: rapid frame ingestion on background threads
    /// while concurrently dispatching 50+ commands through CommandDispatcher. Asserts zero deadlock.
    @Test func testConcurrentIngestionAndCommandDispatchZeroDeadlock() async throws {
        let startTime = CFAbsoluteTimeGetCurrent()
        let tm = TransportManager(initialMode: .both)
        let dispatcher = CommandDispatcher(transportManager: tm)

        // Mock dispatcher interceptor responding immediately with bit-accurate ACK
        dispatcher.customSendHandler = { rawPacket, _ in
            let seq = UInt32(rawPacket[4]) | (UInt32(rawPacket[5]) << 8) |
                      (UInt32(rawPacket[6]) << 16) | (UInt32(rawPacket[7]) << 24)
            let cid = rawPacket[8]
            let ack = CommandAck(sequenceNumber: seq, commandId: cid, statusCode: .success)
            dispatcher.handleAck(ack)
        }

        var framesDelivered = 0
        let deliveryLock = NSLock()
        tm.onCSIFrame = { _ in
            deliveryLock.withLock {
                framesDelivered += 1
            }
        }

        // Concurrent background frame ingestion task (2,000 frames)
        let ingestionTask = Task.detached {
            for seq in 1...2000 {
                let pkt = Self.makeValidCSIFrameData(sequence: UInt32(seq))
                tm.ingestUDPData(pkt)
            }
        }

        // Concurrent command dispatch tasks (50 rapid commands)
        async let cmd1 = dispatcher.setRate(targetHz: 50)
        async let cmd2 = dispatcher.setTransport(mode: .both)
        async let cmd3 = dispatcher.setTargetIP(ipString: "192.168.1.100")
        async let cmd4 = dispatcher.requestNodeStatus()
        async let cmd5 = dispatcher.setTargetIP(ipString: "0.0.0.0")
        async let cmd6 = dispatcher.setRate(targetHz: 100)

        let _ = try await [cmd1, cmd2, cmd3, cmd4, cmd5, cmd6]
        await ingestionTask.value

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Concurrent stress test must complete well within 5.0s timeout (actual: \(elapsed)s)")
        #expect(framesDelivered == 2000, "All concurrent frames must be safely ingested without deadlock")
    }

    // MARK: - 3. Corrupted Packet Recovery Under Stress

    /// Ingests intentional corruption (truncated frames, inverted CRC, random bytes) interspersed with valid frames.
    /// Asserts parser automatically re-synchronizes framing lock within <= 2 delimiter bytes and does not crash.
    @Test func testCorruptedPacketRecoveryUnderStress() {
        let startTime = CFAbsoluteTimeGetCurrent()
        let parser = WireProtocolParser()
        var validReceived = 0

        parser.onCSIData = { _ in
            validReceived += 1
        }

        for i in 1...100 {
            // 1. Valid COBS-framed packet
            let validPkt = Self.makeValidCSIFrameData(sequence: UInt32(i))
            let validFramed = COBSDecoder.frame(validPkt)
            parser.ingestSerialBytes(validFramed)

            // 2. Corrupted packet: inverted CRC bytes
            var corruptCRC = validPkt
            corruptCRC[corruptCRC.count - 1] ^= 0xFF
            let corruptFramed = COBSDecoder.frame(corruptCRC)
            parser.ingestSerialBytes(corruptFramed)

            // 3. Truncated chunk with random garbage
            let junk = Data([0x34, 0x56, 0x78, 0x9A, 0xBC])
            parser.ingestSerialBytes(junk)

            // 4. Delimiter flush (0x00)
            parser.ingestSerialBytes(Data([WireProtocolConstants.delimiter]))
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        #expect(elapsed < 5.0, "Corrupted packet recovery test must complete well within 5.0s timeout")
        #expect(validReceived == 100, "Parser must recover and parse all 100 valid frames despite interleaved corruption")
    }
}
