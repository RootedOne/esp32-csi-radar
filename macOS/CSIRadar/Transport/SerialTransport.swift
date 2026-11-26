//
//  SerialTransport.swift
//  CSIRadar
//
//  POSIX termios / FileHandle Serial Port Reader (921,600 baud, 8N1)
//  Feeds byte stream into COBSDecoder.
//

import Foundation
import Darwin

public protocol SerialTransportDelegate: AnyObject, Sendable {
    func serialTransport(_ transport: SerialTransport, didReceiveFrame data: Data)
    func serialTransport(_ transport: SerialTransport, didEncounterError error: Error)
}

public enum SerialTransportError: Error, Equatable, LocalizedError {
    case failedToOpenPort(String, Int32)
    case failedToConfigurePort(String, Int32)
    case notConnected
    case writeFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .failedToOpenPort(let port, let err):
            return "Failed to open serial port \(port): errno \(err)"
        case .failedToConfigurePort(let port, let err):
            return "Failed to configure serial port \(port): errno \(err)"
        case .notConnected:
            return "Serial transport is not connected"
        case .writeFailed(let err):
            return "Serial port write error: errno \(err)"
        }
    }
}

public final class SerialTransport: @unchecked Sendable {
    private let lock = NSRecursiveLock()

    private weak var _delegate: SerialTransportDelegate?
    public var delegate: SerialTransportDelegate? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    private var _onFrameDecoded: ((Data) -> Void)?
    public var onFrameDecoded: ((Data) -> Void)? {
        get { lock.withLock { _onFrameDecoded } }
        set { lock.withLock { _onFrameDecoded = newValue } }
    }

    private var _onError: ((Error) -> Void)?
    public var onError: ((Error) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }

    private var _onRawBytesSentForTesting: ((Data) -> Void)?
    public var onRawBytesSentForTesting: ((Data) -> Void)? {
        get { lock.withLock { _onRawBytesSentForTesting } }
        set { lock.withLock { _onRawBytesSentForTesting = newValue } }
    }

    private var _isConnected: Bool = false
    public var isConnected: Bool {
        lock.withLock { _isConnected }
    }

    private var _portPath: String?
    public var portPath: String? {
        lock.withLock { _portPath }
    }

    private var _isMockMode: Bool = false
    public var isMockMode: Bool {
        get { lock.withLock { _isMockMode } }
        set { lock.withLock { _isMockMode = newValue } }
    }

    private var fileDescriptor: Int32 = -1
    private var readSource: DispatchSourceRead?
    private let readQueue = DispatchQueue(label: "com.csiradar.serial.read", qos: .userInteractive)
    private var isReading = false
    private let cobsDecoder = COBSDecoder()

    // Telemetry, CRC, and sequence gap tracking
    private var totalFramesReceived: UInt64 = 0
    private var lastSequenceNumber: UInt32? = nil
    private var sequenceGaps: UInt64 = 0
    private var crcFailures: UInt64 = 0
    private var cobsErrors: UInt64 = 0

    public var stats: (frames: UInt64, sequenceGaps: UInt64, crcFailures: UInt64, cobsErrors: UInt64) {
        lock.withLock {
            (totalFramesReceived, sequenceGaps, crcFailures, cobsErrors)
        }
    }

    public init() {
        cobsDecoder.onFrameDecoded = { [weak self] frame in
            guard let self = self else { return }
            self.handleDecodedFrame(frame)
        }
        cobsDecoder.onError = { [weak self] errMsg in
            guard let self = self else { return }
            self.lock.lock()
            self.cobsErrors += 1
            let (gaps, crcs, cobs) = (self.sequenceGaps, self.crcFailures, self.cobsErrors)
            let (errHandler, del) = (self._onError, self._delegate)
            self.lock.unlock()

            print("[SerialTransport] COBS decode error #\(cobs): \(errMsg) (total sequence gaps: \(gaps), CRC errors: \(crcs))")
            let err = NSError(domain: "SerialTransport.COBS", code: -1, userInfo: [NSLocalizedDescriptionKey: errMsg])
            errHandler?(err)
            del?.serialTransport(self, didEncounterError: err)
        }
    }

    private func handleDecodedFrame(_ frame: Data) {
        lock.lock()
        totalFramesReceived += 1
        let count = frame.count

        // Validate CRC-16 and sequence continuity if minimum header present (magic: 2, type: 1, ver: 1, seq: 4 ... crc: 2)
        if count >= 6 && frame[0] == WireProtocolConstants.magicByte0 && frame[1] == WireProtocolConstants.magicByte1 {
            let payloadLen = count - 2
            let computedCRC = WireProtocolParser.crc16(frame.subdata(in: 0..<payloadLen))
            let receivedCRC = UInt16(frame[payloadLen]) | (UInt16(frame[payloadLen + 1]) << 8)

            if computedCRC != receivedCRC {
                crcFailures += 1
                print(String(format: "[SerialTransport] CRC-16 MISMATCH #%llu: computed 0x%04X != received 0x%04X (frames rx: %llu, seq gaps: %llu)",
                             crcFailures, computedCRC, receivedCRC, totalFramesReceived, sequenceGaps))
            } else if count >= 8 {
                let pType = frame[2]
                // Only track sequence continuity for streaming CSI frames (0x01)
                // NODE_STATUS (0x03) and COMMAND_ACK (0x04) use separate transaction/sequence spaces
                if pType == PacketType.csiData.rawValue {
                    let seq = UInt32(frame[4]) | (UInt32(frame[5]) << 8) | (UInt32(frame[6]) << 16) | (UInt32(frame[7]) << 24)
                    if let last = lastSequenceNumber {
                        let delta = seq &- last
                        if delta > 1 && delta <= 500 {
                            let gap = delta - 1
                            sequenceGaps += UInt64(gap)
                            let lossPct = Double(sequenceGaps) / Double(totalFramesReceived + sequenceGaps) * 100.0
                            print(String(format: "[SerialTransport] CSI SEQUENCE GAP: %u -> %u (gap: +%u, total gaps: %llu, loss: %.1f%%, CRC errors: %llu)",
                                         last, seq, gap, sequenceGaps, lossPct, crcFailures))
                        }
                    }
                    lastSequenceNumber = seq
                }
            }
        }

        if totalFramesReceived % 100 == 0 {
            let lossPct = (totalFramesReceived + sequenceGaps > 0)
                ? (Double(sequenceGaps) / Double(totalFramesReceived + sequenceGaps) * 100.0)
                : 0.0
            print(String(format: "[SerialTransport] Telemetry Health: %llu frames rx | %llu seq gaps (%.2f%% loss) | %llu CRC errors | %llu COBS errors",
                         totalFramesReceived, sequenceGaps, lossPct, crcFailures, cobsErrors))
        }

        let (handler, del) = (self._onFrameDecoded, self._delegate)
        lock.unlock()

        handler?(frame)
        del?.serialTransport(self, didReceiveFrame: frame)
    }

    // MARK: - Port Auto-Discovery

    /// Discovers connected USB serial modem devices in `/dev`.
    /// Prefers `/dev/cu.usbmodem*` (native USB-Serial-JTAG / CDC-ACM) then `/dev/cu.usbserial*` (UART bridges).
    public static func discoverPort() -> String? {
        let devPath = "/dev"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: devPath) else {
            return nil
        }
        let usbmodems = entries.filter { $0.hasPrefix("cu.usbmodem") }.sorted()
        if let first = usbmodems.first {
            return "\(devPath)/\(first)"
        }
        let usbserials = entries.filter { $0.hasPrefix("cu.usbserial") }.sorted()
        if let first = usbserials.first {
            return "\(devPath)/\(first)"
        }
        return nil
    }

    /// Opens the specified POSIX serial port at 921,600 baud, 8N1.
    /// If port is nil, auto-discovers `/dev/cu.usbmodem*` or `/dev/cu.usbserial*`.
    /// If port is "mock" or isMockMode is true, operates in simulated mode.
    public func open(port: String? = nil, baudRate: Int = 921600) throws {
        lock.lock()
        defer { lock.unlock() }

        if _isConnected {
            closeUnlocked()
        }

        totalFramesReceived = 0
        lastSequenceNumber = nil
        sequenceGaps = 0
        crcFailures = 0
        cobsErrors = 0

        let targetPort = port ?? Self.discoverPort() ?? "/dev/cu.usbmodem11401"

        if _isMockMode || targetPort == "mock" {
            print("[SerialTransport] Operating in mock mode on virtual port '\(targetPort)'")
            _isConnected = true
            _portPath = targetPort
            return
        }

        print("[SerialTransport] Opening serial port \(targetPort) at \(baudRate) baud...")
        let fd = Darwin.open(targetPort, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else {
            let errCode = errno
            print("[SerialTransport] Failed to open \(targetPort): errno \(errCode) (\(String(cString: strerror(errCode))))")
            throw SerialTransportError.failedToOpenPort(targetPort, errCode)
        }

        var options = termios()
        if tcgetattr(fd, &options) != 0 {
            let errCode = errno
            print("[SerialTransport] tcgetattr failed on \(targetPort): errno \(errCode)")
            Darwin.close(fd)
            throw SerialTransportError.failedToConfigurePort(targetPort, errCode)
        }

        // Configure raw mode, 8N1, baud rate
        cfmakeraw(&options)
        let speed = speed_t(baudRate)
        cfsetspeed(&options, speed)

        options.c_cflag |= tcflag_t(CS8 | CLOCAL | CREAD)
        options.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CSIZE)
        #if os(macOS)
        options.c_cflag &= ~tcflag_t(CRTSCTS)
        #endif

        withUnsafeMutablePointer(to: &options.c_cc) { ptr in
            ptr.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                cc[Int(VMIN)] = 1
                cc[Int(VTIME)] = 0
            }
        }

        if tcsetattr(fd, TCSANOW, &options) != 0 {
            let errCode = errno
            print("[SerialTransport] tcsetattr failed on \(targetPort): errno \(errCode)")
            Darwin.close(fd)
            throw SerialTransportError.failedToConfigurePort(targetPort, errCode)
        }

        #if os(macOS)
        // Set macOS custom baud rate via IOSSIOSPEED ioctl (0x80085402 on 64-bit Darwin)
        var customSpeed: speed_t = speed_t(baudRate)
        let IOSSIOSPEED: UInt = 0x80085402
        if ioctl(fd, IOSSIOSPEED, &customSpeed) != 0 {
            let errCode = errno
            print("[SerialTransport] Warning: IOSSIOSPEED ioctl returned errno \(errCode) (non-fatal)")
        }

        // Assert DTR and RTS so ESP32-C6 native USB-Serial-JTAG begins transmission
        var modemStatus: Int32 = Int32(TIOCM_DTR | TIOCM_RTS)
        if ioctl(fd, TIOCMBIS, &modemStatus) != 0 {
            let errCode = errno
            print("[SerialTransport] Warning: TIOCMBIS (DTR/RTS) ioctl returned errno \(errCode)")
        } else {
            print("[SerialTransport] DTR/RTS asserted successfully on \(targetPort)")
        }
        #endif

        fileDescriptor = fd
        _isConnected = true
        _portPath = targetPort
        print("[SerialTransport] Successfully connected to \(targetPort) (fd: \(fd))")
        startReadingUnlocked()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeUnlocked()
    }

    private func closeUnlocked() {
        isReading = false
        if let source = readSource {
            source.cancel()
            readSource = nil
            // Note: Darwin.close(fd) executes in source.setCancelHandler
            fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            print("[SerialTransport] Closing file descriptor \(fileDescriptor) for \(_portPath ?? "port")")
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
        _isConnected = false
        _portPath = nil
        totalFramesReceived = 0
        sequenceGaps = 0
        lastSequenceNumber = nil
        crcFailures = 0
        cobsErrors = 0
        cobsDecoder.reset()
    }

    public func write(_ rawData: Data) throws {
        let data = Data(rawData)
        let (fd, connected, rawCallback) = lock.withLock {
            (fileDescriptor, _isConnected, _onRawBytesSentForTesting)
        }

        guard connected else {
            print("[SerialTransport] Write failed: transport not connected")
            throw SerialTransportError.notConnected
        }

        rawCallback?(data)

        if fd >= 0 {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var bytesWritten = 0
                let totalBytes = rawBuffer.count
                while bytesWritten < totalBytes {
                    let n = Darwin.write(fd, base.advanced(by: bytesWritten), totalBytes - bytesWritten)
                    if n < 0 {
                        let err = errno
                        if err == EAGAIN || err == EWOULDBLOCK {
                            usleep(1000)
                            continue
                        }
                        print("[SerialTransport] Write error: errno \(err) (\(String(cString: strerror(err))))")
                        throw SerialTransportError.writeFailed(err)
                    }
                    bytesWritten += n
                }
            }
        }
    }

    private func startReadingUnlocked() {
        guard fileDescriptor >= 0 else { return }
        isReading = true
        let fd = fileDescriptor

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        source.setEventHandler { [weak self] in
            guard let self = self else { return }
            var buffer = [UInt8](repeating: 0, count: 16384)
            // Ensure the read loop drains all available bytes in a while loop using 16 KB read buffer
            while true {
                let bytesRead = Darwin.read(fd, &buffer, buffer.count)
                if bytesRead > 0 {
                    let chunk = Data(buffer[0..<bytesRead])
                    self.cobsDecoder.processBytes(chunk)
                } else if bytesRead < 0 {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK {
                        // All available bytes drained from kernel FIFO
                        break
                    }
                    print("[SerialTransport] Read error: errno \(err) (\(String(cString: strerror(err))))")
                    let (errCallback, pPath) = self.lock.withLock {
                        (self._onError, self._portPath)
                    }
                    let error = SerialTransportError.failedToOpenPort(pPath ?? "", err)
                    errCallback?(error)
                    self.close()
                    break
                } else {
                    // bytesRead == 0: EOF / port disconnected
                    print("[SerialTransport] Read EOF (0 bytes returned) - closing connection")
                    self.close()
                    break
                }
            }
        }

        source.setCancelHandler {
            print("[SerialTransport] Read source cancelled, closing file descriptor \(fd)")
            Darwin.close(fd)
        }

        self.readSource = source
        source.resume()
    }

    // MARK: - Testing / Mock Injection Interface

    /// Resets serial decoder and packet statistics.
    public func resetStats() {
        lock.withLock {
            totalFramesReceived = 0
            sequenceGaps = 0
            lastSequenceNumber = nil
            crcFailures = 0
            cobsErrors = 0
        }
        cobsDecoder.reset()
    }

    /// Clean test injection interface feeding raw byte streams (COBS-framed) into the decoder.
    public func injectBytesForTesting(_ rawData: Data) {
        cobsDecoder.processBytes(Data(rawData))
    }
}
