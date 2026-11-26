//
//  CommandDispatcher.swift
//  CSIRadar
//
//  Command Packet Formulation, CRC-16 Calculation, COBS Encoding & Async ACK Correlation
//  Conforms strictly to WIRE_PROTOCOL.md Section 4 and 7.
//

import Foundation

public enum CommandDispatcherError: Error, Equatable, LocalizedError {
    case timeout(sequence: UInt32, commandId: UInt8)
    case transportNotAvailable
    case invalidIPAddress(String)
    case executionFailed(StatusCode)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .timeout(let seq, let cmdId):
            return "Command timed out (sequence: \(seq), commandId: 0x\(String(format: "%02X", cmdId)))"
        case .transportNotAvailable:
            return "No transport available for command dispatch"
        case .invalidIPAddress(let ip):
            return "Invalid IPv4 address format: \(ip)"
        case .executionFailed(let code):
            return "Command execution failed with status: \(code)"
        case .cancelled:
            return "Command dispatch was cancelled"
        }
    }
}

public final class CommandDispatcher: @unchecked Sendable {
    public weak var transportManager: TransportManager? {
        didSet {
            transportManager?.addAckHandler { [weak self] ack in
                self?.handleAck(ack)
            }
        }
    }

    /// Optional test interceptor to capture and mock outgoing commands.
    public var customSendHandler: ((_ rawPacket: Data, _ framedPacket: Data) async throws -> Void)?

    private var nextSequence: UInt32 = 101
    private var pendingTransactions = [UInt32: CheckedContinuation<CommandAck, Error>]()
    private var _timeoutSeconds: TimeInterval = 3.0
    public var timeoutSeconds: TimeInterval {
        get { lock.withLock { _timeoutSeconds } }
        set { lock.withLock { _timeoutSeconds = newValue } }
    }
    private let lock = NSLock()

    public init(transportManager: TransportManager? = nil) {
        self.transportManager = transportManager

        // Listen for ACKs delivered by transportManager without overwriting user closures
        transportManager?.addAckHandler { [weak self] ack in
            self?.handleAck(ack)
        }
    }

    // MARK: - High-Level Command API

    /// Formulates and dispatches SET_RATE (TV3). Range: 1 to 100 Hz.
    public func setRate(targetHz: UInt16, sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        var payload = Data()
        var hzLE = targetHz.littleEndian
        withUnsafeBytes(of: &hzLE) { payload.append(contentsOf: $0) }

        return try await dispatch(
            commandId: .setRate,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches SET_TRANSPORT (TV4). Mode: .usb, .udp, .both.
    public func setTransport(mode: TransportMode, sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        let payload = Data([mode.rawValue])

        return try await dispatch(
            commandId: .setTransport,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches SET_TARGET_IP (TV5 / TV6).
    /// Pass "0.0.0.0" to clear manual override and revert to dynamic auto-gateway.
    public func setTargetIP(ipString: String, sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        let octets = ipString.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else {
            throw CommandDispatcherError.invalidIPAddress(ipString)
        }

        let payload = Data([octets[0], octets[1], octets[2], octets[3]])

        return try await dispatch(
            commandId: .setTargetIP,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches PING_STATUS (TV7).
    public func requestNodeStatus(sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        return try await dispatch(
            commandId: .pingStatus,
            payload: Data(),
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches REBOOT (TV8) with mandatory 0xDEADBEEF security key.
    public func rebootNode(key: UInt32 = WireProtocolConstants.rebootKey, sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        var payload = Data()
        var keyLE = key.littleEndian
        withUnsafeBytes(of: &keyLE) { payload.append(contentsOf: $0) }

        return try await dispatch(
            commandId: .reboot,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches SET_WIFI (0x06).
    public func setWifi(ssid: String, pass: String, sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        let ssidBytes = Array(ssid.utf8.prefix(32))
        let passBytes = Array(pass.utf8.prefix(64))
        var payload = Data()
        payload.append(UInt8(ssidBytes.count))
        payload.append(contentsOf: ssidBytes)
        payload.append(UInt8(passBytes.count))
        payload.append(contentsOf: passBytes)

        return try await dispatch(
            commandId: .setWifi,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches SET_UDP_PORT (0x07).
    public func setUDPPort(port: UInt16, sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        var payload = Data()
        var portLE = port.littleEndian
        withUnsafeBytes(of: &portLE) { payload.append(contentsOf: $0) }

        return try await dispatch(
            commandId: .setUdpPort,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches SET_CSI_FILTERS (0x08).
    public func setCSIFilters(
        lltf: Bool,
        htltf: Bool,
        stbc: Bool,
        ltfMerge: Bool,
        sequenceNumber: UInt32? = nil
    ) async throws -> CommandAck {
        var mask: UInt8 = 0
        if lltf { mask |= (1 << 0) }
        if htltf { mask |= (1 << 1) }
        if stbc { mask |= (1 << 2) }
        if ltfMerge { mask |= (1 << 3) }
        let payload = Data([mask])

        return try await dispatch(
            commandId: .setCsiFilters,
            payload: payload,
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches GET_CONFIG (0x09) to retrieve persistent NVS configuration.
    public func getConfig(sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        return try await dispatch(
            commandId: .getConfig,
            payload: Data(),
            sequenceNumber: sequenceNumber
        )
    }

    /// Formulates and dispatches FACTORY_RESET (0x0A) to erase NVS and reboot.
    public func factoryReset(sequenceNumber: UInt32? = nil) async throws -> CommandAck {
        return try await dispatch(
            commandId: .factoryReset,
            payload: Data(),
            sequenceNumber: sequenceNumber
        )
    }

    // MARK: - Transaction Management & ACK Handling

    /// Resolves an in-flight transaction matching sequence number.
    public func handleAck(_ ack: CommandAck) {
        let continuation = lock.withLock {
            pendingTransactions.removeValue(forKey: ack.sequenceNumber)
        }

        continuation?.resume(returning: ack)
    }

    private func dispatch(
        commandId: CommandID,
        payload: Data,
        sequenceNumber: UInt32?
    ) async throws -> CommandAck {
        let seq = sequenceNumber ?? getNextSequence()
        let rawPacket = CommandDispatcher.buildCommand(
            sequence: seq,
            commandId: commandId,
            payload: payload
        )
        let framedPacket = COBSDecoder.frame(rawPacket)

        // Register transaction continuation with ACK timeout (default: 3.0s)
        return try await withCheckedThrowingContinuation { continuation in
            let timeoutSecs = self.lock.withLock { self._timeoutSeconds }
            let timeoutNanos = UInt64(timeoutSecs * 1_000_000_000)

            lock.withLock {
                pendingTransactions[seq] = continuation
            }

            // Schedule timeout task
            Task {
                try? await Task.sleep(nanoseconds: timeoutNanos)
                let cont = self.lock.withLock {
                    self.pendingTransactions.removeValue(forKey: seq)
                }
                cont?.resume(throwing: CommandDispatcherError.timeout(sequence: seq, commandId: commandId.rawValue))
            }

            // Transmit packet
            Task {
                do {
                    if let customHandler = self.customSendHandler {
                        try await customHandler(rawPacket, framedPacket)
                    } else if let tm = self.transportManager {
                        try await tm.sendCommand(rawPacket: rawPacket, framedPacket: framedPacket)
                    } else {
                        let cont = self.lock.withLock {
                            self.pendingTransactions.removeValue(forKey: seq)
                        }
                        cont?.resume(throwing: CommandDispatcherError.transportNotAvailable)
                    }
                } catch {
                    let cont = self.lock.withLock {
                        self.pendingTransactions.removeValue(forKey: seq)
                    }
                    cont?.resume(throwing: error)
                }
            }
        }
    }

    private func getNextSequence() -> UInt32 {
        lock.withLock {
            let seq = nextSequence
            nextSequence = (nextSequence == UInt32.max) ? 1 : (nextSequence + 1)
            return seq
        }
    }

    // MARK: - Static Command Packet Builder

    /// Builds a packed Little-Endian command packet conforming to WIRE_PROTOCOL.md Section 4.1.
    public static func buildCommand(
        sequence: UInt32,
        commandId: CommandID,
        payload: Data = Data()
    ) -> Data {
        var packet = Data()
        packet.reserveCapacity(13 + payload.count)

        // 0-1: Magic
        packet.append(WireProtocolConstants.magicByte0)
        packet.append(WireProtocolConstants.magicByte1)

        // 2: Packet Type (0x02)
        packet.append(PacketType.command.rawValue)

        // 3: Protocol Version (0x01)
        packet.append(WireProtocolConstants.version)

        // 4-7: Sequence Number (UInt32 LE)
        var seqLE = sequence.littleEndian
        withUnsafeBytes(of: &seqLE) { packet.append(contentsOf: $0) }

        // 8: Command ID
        packet.append(commandId.rawValue)

        // 9-10: Payload Length (UInt16 LE)
        var lenLE = UInt16(payload.count).littleEndian
        withUnsafeBytes(of: &lenLE) { packet.append(contentsOf: $0) }

        // 11 to 10+L: Payload
        packet.append(payload)

        // 11+L to 12+L: CRC-16/CCITT-FALSE
        let crc = WireProtocolParser.crc16(packet)
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { packet.append(contentsOf: $0) }

        return packet
    }
}
