//
//  WireProtocolParser.swift
//  CSIRadar
//
//  Wire Protocol Binary Parser & CRC-16 Validation
//  Conforms strictly to WIRE_PROTOCOL.md Section 2, 3, 4, 5, and 7.
//

import Foundation

// MARK: - Protocol Constants & Enums

public enum WireProtocolConstants {
    public static let magicByte0: UInt8 = 0xC5
    public static let magicByte1: UInt8 = 0x11
    public static let magicU16: UInt16 = 0x11C5
    public static let version: UInt8 = 0x01
    public static let delimiter: UInt8 = 0x00
    public static let defaultUDPPort: UInt16 = 5005
    public static let rebootKey: UInt32 = 0xDEADBEEF
}

public enum PacketType: UInt8, CaseIterable, Equatable, Sendable {
    case csiData    = 0x01
    case command    = 0x02
    case nodeStatus = 0x03
    case commandAck = 0x04
    case logMsg     = 0x05
}

public enum TransportMode: UInt8, CaseIterable, Equatable, Sendable {
    case usb  = 0x01
    case udp  = 0x02
    case both = 0x03
}

public enum TargetMode: UInt8, CaseIterable, Equatable, Sendable {
    case autoGateway = 0x00
    case manual      = 0x01
}

public enum CommandID: UInt8, CaseIterable, Equatable, Sendable {
    case setRate        = 0x01
    case setTransport   = 0x02
    case setTargetIP    = 0x03
    case pingStatus     = 0x04
    case reboot         = 0x05
    case setWifi        = 0x06
    case setUdpPort     = 0x07
    case setCsiFilters  = 0x08
    case getConfig      = 0x09
    case factoryReset   = 0x0A
}

public enum LogLevel: UInt8, CaseIterable, Equatable, Sendable {
    case error = 0
    case warn  = 1
    case info  = 2
    case debug = 3

    public var title: String {
        switch self {
        case .error: return "ERR"
        case .warn: return "WARN"
        case .info: return "INFO"
        case .debug: return "DEBUG"
        }
    }
}

public enum LogSource: String, CaseIterable, Equatable, Sendable {
    case esp32   = "ESP32"
    case app     = "APP"
    case flasher = "FLASHER"
}

public struct DeviceLogEntry: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let uptimeMs: UInt32
    public let source: LogSource
    public let level: LogLevel
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        uptimeMs: UInt32 = 0,
        source: LogSource,
        level: LogLevel,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.uptimeMs = uptimeMs
        self.source = source
        self.level = level
        self.message = message
    }
}

public struct DeviceNVSConfig: Equatable, Sendable {
    public var wifiSSID: String
    public var wifiPass: String
    public var sampleRateHz: UInt16
    public var probeIP: String
    public var transportMode: TransportMode
    public var udpPort: UInt16
    public var csiLLTF: Bool
    public var csiHTLTF: Bool
    public var csiSTBCHTLTF2: Bool
    public var csiLTFMerge: Bool

    public init(
        wifiSSID: String = "iPhone-",
        wifiPass: String = "12345678",
        sampleRateHz: UInt16 = 20,
        probeIP: String = "0.0.0.0",
        transportMode: TransportMode = .usb,
        udpPort: UInt16 = 5555,
        csiLLTF: Bool = true,
        csiHTLTF: Bool = true,
        csiSTBCHTLTF2: Bool = true,
        csiLTFMerge: Bool = true
    ) {
        self.wifiSSID = wifiSSID
        self.wifiPass = wifiPass
        self.sampleRateHz = sampleRateHz
        self.probeIP = probeIP
        self.transportMode = transportMode
        self.udpPort = udpPort
        self.csiLLTF = csiLLTF
        self.csiHTLTF = csiHTLTF
        self.csiSTBCHTLTF2 = csiSTBCHTLTF2
        self.csiLTFMerge = csiLTFMerge
    }

    public static func parseFromPayload(_ data: Data) -> DeviceNVSConfig? {
        guard data.count >= 111 else { return nil }
        let ssidBytes = data.subdata(in: 0..<33)
        let passBytes = data.subdata(in: 33..<98)
        let ssid = String(cString: [UInt8](ssidBytes))
        let pass = String(cString: [UInt8](passBytes))

        let rate = UInt16(data[98]) | (UInt16(data[99]) << 8)
        let ipU32 = UInt32(data[100]) | (UInt32(data[101]) << 8) | (UInt32(data[102]) << 16) | (UInt32(data[103]) << 24)
        let b0 = UInt8(ipU32 & 0xFF)
        let b1 = UInt8((ipU32 >> 8) & 0xFF)
        let b2 = UInt8((ipU32 >> 16) & 0xFF)
        let b3 = UInt8((ipU32 >> 24) & 0xFF)
        let ipStr = "\(b0).\(b1).\(b2).\(b3)"

        let mode = TransportMode(rawValue: data[104]) ?? .usb
        let port = UInt16(data[105]) | (UInt16(data[106]) << 8)
        let lltf = data[107] != 0
        let htltf = data[108] != 0
        let stbc = data[109] != 0
        let merge = data[110] != 0

        return DeviceNVSConfig(
            wifiSSID: ssid,
            wifiPass: pass,
            sampleRateHz: rate,
            probeIP: ipStr,
            transportMode: mode,
            udpPort: port,
            csiLLTF: lltf,
            csiHTLTF: htltf,
            csiSTBCHTLTF2: stbc,
            csiLTFMerge: merge
        )
    }
}

public enum StatusCode: UInt8, CaseIterable, Equatable, Sendable {
    case success             = 0x00
    case errCRC              = 0x01
    case errUnknownCmd      = 0x02
    case errInvalidPayload  = 0x03
    case errNodeBusy        = 0x04
    case errExecFailed      = 0x05
}

// MARK: - Protocol Data Models

public struct CSISubcarrier: Equatable, Sendable {
    public let i: Int8
    public let q: Int8

    public init(i: Int8, q: Int8) {
        self.i = i
        self.q = q
    }

    public var amplitude: Float {
        let fI = Float(i)
        let fQ = Float(q)
        return sqrt(fI * fI + fQ * fQ)
    }

    public var phase: Float {
        return atan2(Float(q), Float(i))
    }
}

public struct CSIRawFrame: Equatable, Sendable {
    public let sequenceNumber: UInt32
    public var sequence: UInt32 { sequenceNumber }
    public let timestampUs: UInt64
    public let rssi: Int8
    public let channel: UInt8
    public let csiRateHz: UInt16
    public let numSubcarriers: UInt16
    public let subcarriers: [CSISubcarrier]
    public let iqData: [Int8]

    public init(
        sequenceNumber: UInt32,
        timestampUs: UInt64,
        rssi: Int8,
        channel: UInt8,
        csiRateHz: UInt16,
        numSubcarriers: UInt16,
        subcarriers: [CSISubcarrier],
        iqData: [Int8]
    ) {
        self.sequenceNumber = sequenceNumber
        self.timestampUs = timestampUs
        self.rssi = rssi
        self.channel = channel
        self.csiRateHz = csiRateHz
        self.numSubcarriers = numSubcarriers
        self.subcarriers = subcarriers
        self.iqData = iqData
    }

    public var amplitudes: [Float] {
        return SubcarrierFilter.computeAmplitudes(subcarriers: subcarriers)
    }

    public var phases: [Float] {
        return SubcarrierFilter.computePhases(subcarriers: subcarriers)
    }

    public var normalizedAmplitudes: [Float] {
        return SubcarrierFilter.normalizeL2Amplitudes(amplitudes)
    }

    public var sanitizedPhases: [Float] {
        return SubcarrierFilter.sanitizePhases(phases)
    }

    public var filteredFrame: CSIFilteredFrame {
        return CSIFilteredFrame(rawFrame: self)
    }
}

public typealias CSIDataFrame = CSIRawFrame

public struct NodeStatusTelemetry: Equatable, Sendable {
    public let sequenceNumber: UInt32
    public var sequence: UInt32 { sequenceNumber }
    public let timestampUs: UInt64
    public let heapFree: UInt32
    public let uptimeMs: UInt64
    public let wifiRssi: Int8
    public var wifiRSSI: Int8 { wifiRssi }
    public let actualHz: UInt16
    public let droppedFrames: UInt32
    public let transportMode: TransportMode
    public let activeGatewayIP: String
    public let targetMode: TargetMode
    public var isManualTarget: Bool { targetMode == .manual }

    public init(
        sequenceNumber: UInt32,
        timestampUs: UInt64,
        heapFree: UInt32,
        uptimeMs: UInt64,
        wifiRssi: Int8,
        actualHz: UInt16,
        droppedFrames: UInt32,
        transportMode: TransportMode,
        activeGatewayIP: String,
        targetMode: TargetMode
    ) {
        self.sequenceNumber = sequenceNumber
        self.timestampUs = timestampUs
        self.heapFree = heapFree
        self.uptimeMs = uptimeMs
        self.wifiRssi = wifiRssi
        self.actualHz = actualHz
        self.droppedFrames = droppedFrames
        self.transportMode = transportMode
        self.activeGatewayIP = activeGatewayIP
        self.targetMode = targetMode
    }
}

public struct CommandAck: Equatable, Sendable {
    public let sequenceNumber: UInt32
    public var sequence: UInt32 { sequenceNumber }
    public let commandId: UInt8
    public var command: CommandID? { CommandID(rawValue: commandId) }
    public let statusCode: StatusCode
    public var status: StatusCode { statusCode }
    public let responsePayload: Data
    public var responseData: Data { responsePayload }
    public var isSuccess: Bool { statusCode == .success }

    public init(
        sequenceNumber: UInt32,
        commandId: UInt8,
        statusCode: StatusCode,
        responsePayload: Data = Data()
    ) {
        self.sequenceNumber = sequenceNumber
        self.commandId = commandId
        self.statusCode = statusCode
        self.responsePayload = responsePayload
    }
}

public enum ParsedPacket: Equatable, Sendable {
    case csiData(CSIRawFrame)
    case nodeStatus(NodeStatusTelemetry)
    case commandAck(CommandAck)
    case logMsg(DeviceLogEntry)
}

public enum ParserError: Error, Equatable, LocalizedError {
    case packetTooShort(Int)
    case invalidMagic(UInt8, UInt8)
    case invalidVersion(UInt8)
    case crcMismatch(computed: UInt16, received: UInt16)
    case unknownPacketType(UInt8)
    case payloadTruncated(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .packetTooShort(let count):
            return "Packet too short: \(count) bytes"
        case .invalidMagic(let b0, let b1):
            return String(format: "Invalid magic: 0x%02X 0x%02X", b0, b1)
        case .invalidVersion(let v):
            return "Unsupported protocol version: \(v)"
        case .crcMismatch(let computed, let received):
            return String(format: "CRC mismatch: computed=0x%04X, received=0x%04X", computed, received)
        case .unknownPacketType(let t):
            return "Unknown packet type: \(t)"
        case .payloadTruncated(let expected, let actual):
            return "Payload truncated: expected \(expected) bytes, got \(actual)"
        }
    }
}

public protocol WireProtocolParserDelegate: AnyObject, Sendable {
    func parser(_ parser: WireProtocolParser, didParseCSIData frame: CSIRawFrame)
    func parser(_ parser: WireProtocolParser, didParseNodeStatus status: NodeStatusTelemetry)
    func parser(_ parser: WireProtocolParser, didParseCommandAck ack: CommandAck)
    func parser(_ parser: WireProtocolParser, didParseLogMsg entry: DeviceLogEntry)
    func parser(_ parser: WireProtocolParser, didEncounterError error: ParserError)
}

// MARK: - WireProtocolParser

public final class WireProtocolParser: @unchecked Sendable {
    private let lock = NSLock()

    private weak var _delegate: WireProtocolParserDelegate?
    public var delegate: WireProtocolParserDelegate? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    private var _onCSIData: ((CSIRawFrame) -> Void)?
    public var onCSIData: ((CSIRawFrame) -> Void)? {
        get { lock.withLock { _onCSIData } }
        set { lock.withLock { _onCSIData = newValue } }
    }

    private var _onNodeStatus: ((NodeStatusTelemetry) -> Void)?
    public var onNodeStatus: ((NodeStatusTelemetry) -> Void)? {
        get { lock.withLock { _onNodeStatus } }
        set { lock.withLock { _onNodeStatus = newValue } }
    }

    private var _onCommandAck: ((CommandAck) -> Void)?
    public var onCommandAck: ((CommandAck) -> Void)? {
        get { lock.withLock { _onCommandAck } }
        set { lock.withLock { _onCommandAck = newValue } }
    }

    private var _onLogMsg: ((DeviceLogEntry) -> Void)?
    public var onLogMsg: ((DeviceLogEntry) -> Void)? {
        get { lock.withLock { _onLogMsg } }
        set { lock.withLock { _onLogMsg = newValue } }
    }

    private var _onError: ((String) -> Void)?
    public var onError: ((String) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }

    private let cobsDecoder = COBSDecoder()

    // 256-entry table-driven CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF, check 0x29B1 on "123456789")
    public static let crcTable: [UInt16] = [
        0x0000, 0x1021, 0x2042, 0x3063, 0x4084, 0x50A5, 0x60C6, 0x70E7,
        0x8108, 0x9129, 0xA14A, 0xB16B, 0xC18C, 0xD1AD, 0xE1CE, 0xF1EF,
        0x1231, 0x0210, 0x3273, 0x2252, 0x52B5, 0x4294, 0x72F7, 0x62D6,
        0x9339, 0x8318, 0xB37B, 0xA35A, 0xD3BD, 0xC39C, 0xF3FF, 0xE3DE,
        0x2462, 0x3443, 0x0420, 0x1401, 0x64E6, 0x74C7, 0x44A4, 0x5485,
        0xA56A, 0xB54B, 0x8528, 0x9509, 0xE5EE, 0xF5CF, 0xC5AC, 0xD58D,
        0x3653, 0x2672, 0x1611, 0x0630, 0x76D7, 0x66F6, 0x5695, 0x46B4,
        0xB75B, 0xA77A, 0x9719, 0x8738, 0xF7DF, 0xE7FE, 0xD79D, 0xC7BC,
        0x48C4, 0x58E5, 0x6886, 0x78A7, 0x0840, 0x1861, 0x2802, 0x3823,
        0xC9CC, 0xD9ED, 0xE98E, 0xF9AF, 0x8948, 0x9969, 0xA90A, 0xB92B,
        0x5AF5, 0x4AD4, 0x7AB7, 0x6A96, 0x1A71, 0x0A50, 0x3A33, 0x2A12,
        0xDBFD, 0xCBDC, 0xFBBF, 0xEB9E, 0x9B79, 0x8B58, 0xBB3B, 0xAB1A,
        0x6CA6, 0x7C87, 0x4CE4, 0x5CC5, 0x2C22, 0x3C03, 0x0C60, 0x1C41,
        0xEDAE, 0xFD8F, 0xCDEC, 0xDDCD, 0xAD2A, 0xBD0B, 0x8D68, 0x9D49,
        0x7E97, 0x6EB6, 0x5ED5, 0x4EF4, 0x3E13, 0x2E32, 0x1E51, 0x0E70,
        0xFF9F, 0xEFBE, 0xDFDD, 0xCFFC, 0xBF1B, 0xAF3A, 0x9F59, 0x8F78,
        0x9188, 0x81A9, 0xB1CA, 0xA1EB, 0xD10C, 0xC12D, 0xF14E, 0xE16F,
        0x1080, 0x00A1, 0x30C2, 0x20E3, 0x5004, 0x4025, 0x7046, 0x6067,
        0x83B9, 0x9398, 0xA3FB, 0xB3DA, 0xC33D, 0xD31C, 0xE37F, 0xF35E,
        0x02B1, 0x1290, 0x22F3, 0x32D2, 0x4235, 0x5214, 0x6277, 0x7256,
        0xB5EA, 0xA5CB, 0x95A8, 0x8589, 0xF56E, 0xE54F, 0xD52C, 0xC50D,
        0x34E2, 0x24C3, 0x14A0, 0x0481, 0x7466, 0x6447, 0x5424, 0x4405,
        0xA7DB, 0xB7FA, 0x8799, 0x97B8, 0xE75F, 0xF77E, 0xC71D, 0xD73C,
        0x26D3, 0x36F2, 0x0691, 0x16B0, 0x6657, 0x7676, 0x4615, 0x5634,
        0xD94C, 0xC96D, 0xF90E, 0xE92F, 0x99C8, 0x89E9, 0xB98A, 0xA9AB,
        0x5844, 0x4865, 0x7806, 0x6827, 0x18C0, 0x08E1, 0x3882, 0x28A3,
        0xCB7D, 0xDB5C, 0xEB3F, 0xFB1E, 0x8BF9, 0x9BD8, 0xABBB, 0xBB9A,
        0x4A75, 0x5A54, 0x6A37, 0x7A16, 0x0AF1, 0x1AD0, 0x2AB3, 0x3A92,
        0xFD2E, 0xED0F, 0xDD6C, 0xCD4D, 0xBDAA, 0xAD8B, 0x9DE8, 0x8DC9,
        0x7C26, 0x6C07, 0x5C64, 0x4C45, 0x3CA2, 0x2C83, 0x1CE0, 0x0CC1,
        0xEF1F, 0xFF3E, 0xCF5D, 0xDF7C, 0xAF9B, 0xBFBA, 0x8FD9, 0x9FF8,
        0x6E17, 0x7E36, 0x4E55, 0x5E74, 0x2E93, 0x3EB2, 0x0ED1, 0x1EF0
    ]

    public init() {
        cobsDecoder.onFrameDecoded = { [weak self] rawFrame in
            self?.processRawPacket(rawFrame)
        }
        cobsDecoder.onError = { [weak self] err in
            let errHandler = self?.lock.withLock { self?._onError }
            errHandler?(err)
        }
    }

    /// Computes CRC-16/CCITT-FALSE over byte buffer using fast 256-entry table.
    public static func crc16(_ data: Data) -> UInt16 {
        return data.withUnsafeBytes { rawBuffer -> UInt16 in
            guard let ptr = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return 0xFFFF }
            var crc: UInt16 = 0xFFFF
            let count = rawBuffer.count
            for i in 0..<count {
                let byte = ptr[i]
                let tableIndex = Int(((crc >> 8) ^ UInt16(byte)) & 0xFF)
                crc = (crc << 8) ^ crcTable[tableIndex]
            }
            return crc
        }
    }

    /// Computes CRC-16/CCITT-FALSE over a UInt8 array.
    public static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            let tableIndex = Int(((crc >> 8) ^ UInt16(byte)) & 0xFF)
            crc = (crc << 8) ^ crcTable[tableIndex]
        }
        return crc
    }

    /// Ingests streamed bytes from serial CDC-ACM/UART into COBS decoder pipeline.
    public func ingestSerialBytes(_ chunk: Data) {
        cobsDecoder.processBytes(Data(chunk))
    }

    /// Ingests raw UDP datagram directly into parser.
    public func ingestUDPPacket(_ datagram: Data) {
        processRawPacket(Data(datagram))
    }

    /// Ingests and validates a raw un-encoded packet.
    public func processRawPacket(_ rawPacket: Data) {
        let packet = Data(rawPacket)
        do {
            let parsed = try WireProtocolParser.parsePacket(packet)
            let (csiHandler, nodeHandler, ackHandler, logHandler, del) = lock.withLock {
                (_onCSIData, _onNodeStatus, _onCommandAck, _onLogMsg, _delegate)
            }
            switch parsed {
            case .csiData(let frame):
                csiHandler?(frame)
                del?.parser(self, didParseCSIData: frame)
            case .nodeStatus(let status):
                nodeHandler?(status)
                del?.parser(self, didParseNodeStatus: status)
            case .commandAck(let ack):
                ackHandler?(ack)
                del?.parser(self, didParseCommandAck: ack)
            case .logMsg(let entry):
                logHandler?(entry)
                del?.parser(self, didParseLogMsg: entry)
            }
        } catch let err as ParserError {
            let (errHandler, del) = lock.withLock { (_onError, _delegate) }
            errHandler?(err.localizedDescription)
            del?.parser(self, didEncounterError: err)
        } catch {
            let errHandler = lock.withLock { _onError }
            errHandler?(error.localizedDescription)
        }
    }

    /// Core packet validator and unpacker. Handles arbitrary sub-slices via contiguous zero-indexed reindexing.
    public static func parsePacket(_ rawPacket: Data) throws -> ParsedPacket {
        let packet = Data(rawPacket)
        guard packet.count >= 6 else {
            throw ParserError.packetTooShort(packet.count)
        }

        // Validate Magic
        guard packet[0] == WireProtocolConstants.magicByte0 &&
              packet[1] == WireProtocolConstants.magicByte1 else {
            throw ParserError.invalidMagic(packet[0], packet[1])
        }

        // Validate Protocol Version
        guard packet[3] == WireProtocolConstants.version else {
            throw ParserError.invalidVersion(packet[3])
        }

        // Validate CRC-16 (Little-Endian at end of packet)
        let payloadLen = packet.count - 2
        let computedCRC = crc16(packet.subdata(in: 0..<payloadLen))
        let receivedCRC = UInt16(packet[payloadLen]) | (UInt16(packet[payloadLen + 1]) << 8)

        guard computedCRC == receivedCRC else {
            throw ParserError.crcMismatch(computed: computedCRC, received: receivedCRC)
        }

        // Demultiplex Packet Type
        guard let ptype = PacketType(rawValue: packet[2]) else {
            throw ParserError.unknownPacketType(packet[2])
        }

        switch ptype {
        case .csiData:
            return .csiData(try parseCSIData(packet))
        case .nodeStatus:
            return .nodeStatus(try parseNodeStatus(packet))
        case .commandAck:
            return .commandAck(try parseCommandAck(packet))
        case .logMsg:
            return .logMsg(try parseLogMsg(packet))
        case .command:
            throw ParserError.unknownPacketType(packet[2])
        }
    }

    // MARK: - Internal Packet Unpackers

    private static func parseLogMsg(_ rawPacket: Data) throws -> DeviceLogEntry {
        let packet = Data(rawPacket)
        // Minimum header: magic(2) + type(1) + ver(1) + seq(4) + level(1) + uptime(4) + msg_len(2) + crc(2) = 17 bytes
        guard packet.count >= 17 else {
            throw ParserError.packetTooShort(packet.count)
        }

        let levelRaw = packet[8]
        let level = LogLevel(rawValue: levelRaw) ?? .info
        let uptimeMs = UInt32(packet[9]) | (UInt32(packet[10]) << 8) | (UInt32(packet[11]) << 16) | (UInt32(packet[12]) << 24)
        let msgLen = Int(UInt16(packet[13]) | (UInt16(packet[14]) << 8))

        guard packet.count >= 15 + msgLen + 2 else {
            throw ParserError.payloadTruncated(expected: 15 + msgLen + 2, actual: packet.count)
        }

        let msgData = packet.subdata(in: 15..<(15 + msgLen))
        let msgString = String(decoding: msgData, as: UTF8.self)

        return DeviceLogEntry(
            timestamp: Date(),
            uptimeMs: uptimeMs,
            source: .esp32,
            level: level,
            message: msgString
        )
    }

    private static func parseCSIData(_ rawPacket: Data) throws -> CSIRawFrame {
        let packet = Data(rawPacket)
        guard packet.count >= 24 else {
            throw ParserError.payloadTruncated(expected: 24, actual: packet.count)
        }

        // Little-Endian unpacking
        let seq = UInt32(packet[4]) | (UInt32(packet[5]) << 8) |
                  (UInt32(packet[6]) << 16) | (UInt32(packet[7]) << 24)

        var ts: UInt64 = 0
        for i in 0..<8 {
            ts |= (UInt64(packet[8 + i]) << (i * 8))
        }

        let rssi = Int8(bitPattern: packet[16])
        let ch = packet[17]
        let rate = UInt16(packet[18]) | (UInt16(packet[19]) << 8)
        let numSubcarriers = UInt16(packet[20]) | (UInt16(packet[21]) << 8)

        let n = Int(numSubcarriers)
        let expectedTotalLength = 24 + 2 * n
        guard packet.count == expectedTotalLength else {
            throw ParserError.payloadTruncated(expected: expectedTotalLength, actual: packet.count)
        }

        var subcarriers = [CSISubcarrier]()
        subcarriers.reserveCapacity(n)
        var iqData = [Int8]()
        iqData.reserveCapacity(2 * n)

        for i in 0..<n {
            let rawI = Int8(bitPattern: packet[22 + 2 * i])
            let rawQ = Int8(bitPattern: packet[22 + 2 * i + 1])
            iqData.append(rawI)
            iqData.append(rawQ)
            subcarriers.append(CSISubcarrier(i: rawI, q: rawQ))
        }

        return CSIRawFrame(
            sequenceNumber: seq,
            timestampUs: ts,
            rssi: rssi,
            channel: ch,
            csiRateHz: rate,
            numSubcarriers: numSubcarriers,
            subcarriers: subcarriers,
            iqData: iqData
        )
    }

    private static func parseNodeStatus(_ rawPacket: Data) throws -> NodeStatusTelemetry {
        let packet = Data(rawPacket)
        guard packet.count == 43 else {
            throw ParserError.payloadTruncated(expected: 43, actual: packet.count)
        }

        let seq = UInt32(packet[4]) | (UInt32(packet[5]) << 8) |
                  (UInt32(packet[6]) << 16) | (UInt32(packet[7]) << 24)

        var ts: UInt64 = 0
        for i in 0..<8 {
            ts |= (UInt64(packet[8 + i]) << (i * 8))
        }

        let heap = UInt32(packet[16]) | (UInt32(packet[17]) << 8) |
                   (UInt32(packet[18]) << 16) | (UInt32(packet[19]) << 24)

        var uptime: UInt64 = 0
        for i in 0..<8 {
            uptime |= (UInt64(packet[20 + i]) << (i * 8))
        }

        let wifiRssi = Int8(bitPattern: packet[28])
        let actualHz = UInt16(packet[29]) | (UInt16(packet[30]) << 8)

        let drops = UInt32(packet[31]) | (UInt32(packet[32]) << 8) |
                    (UInt32(packet[33]) << 16) | (UInt32(packet[34]) << 24)

        let modeRaw = packet[35]
        let mode = TransportMode(rawValue: modeRaw) ?? .usb

        // IPv4 active_gateway_ip: byte 36 first octet, byte 39 last octet
        let ipString = "\(packet[36]).\(packet[37]).\(packet[38]).\(packet[39])"

        let targetMode = TargetMode(rawValue: packet[40]) ?? .autoGateway

        return NodeStatusTelemetry(
            sequenceNumber: seq,
            timestampUs: ts,
            heapFree: heap,
            uptimeMs: uptime,
            wifiRssi: wifiRssi,
            actualHz: actualHz,
            droppedFrames: drops,
            transportMode: mode,
            activeGatewayIP: ipString,
            targetMode: targetMode
        )
    }

    private static func parseCommandAck(_ rawPacket: Data) throws -> CommandAck {
        let packet = Data(rawPacket)
        guard packet.count >= 14 else {
            throw ParserError.payloadTruncated(expected: 14, actual: packet.count)
        }

        let seq = UInt32(packet[4]) | (UInt32(packet[5]) << 8) |
                  (UInt32(packet[6]) << 16) | (UInt32(packet[7]) << 24)

        let cmdId = packet[8]
        let statusRaw = packet[9]
        let status = StatusCode(rawValue: statusRaw) ?? .errExecFailed

        let respLen = UInt16(packet[10]) | (UInt16(packet[11]) << 8)
        let expectedTotalLength = 14 + Int(respLen)
        guard packet.count == expectedTotalLength else {
            throw ParserError.payloadTruncated(expected: expectedTotalLength, actual: packet.count)
        }

        let payload: Data
        if respLen > 0 {
            payload = packet.subdata(in: 12..<(12 + Int(respLen)))
        } else {
            payload = Data()
        }

        return CommandAck(
            sequenceNumber: seq,
            commandId: cmdId,
            statusCode: status,
            responsePayload: payload
        )
    }
}
