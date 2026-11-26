//
//  COBSDecoder.swift
//  CSIRadar
//
//  Consistent Overhead Byte Stuffing (COBS) Streaming Decoder & Encoder
//  Conforms strictly to WIRE_PROTOCOL.md Section 2.3.1.
//

import Foundation

public final class COBSDecoder: @unchecked Sendable {
    private var _onFrameDecoded: ((Data) -> Void)?
    public var onFrameDecoded: ((Data) -> Void)? {
        get { lock.withLock { _onFrameDecoded } }
        set { lock.withLock { _onFrameDecoded = newValue } }
    }

    private var _onError: ((String) -> Void)?
    public var onError: ((String) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }

    private var buffer = Data()
    private let lock = NSRecursiveLock()
    private let maxBufferSize: Int

    public init(maxBufferSize: Int = 65536) {
        self.maxBufferSize = maxBufferSize
    }

    /// Feed incoming byte stream into the decoder. Delimited frames (bounded by 0x00) are extracted,
    /// decoded in-place, and emitted via onFrameDecoded callback and returned as an array.
    @discardableResult
    public func processBytes(_ rawData: Data) -> [Data] {
        let data = Data(rawData)
        lock.lock()

        buffer.append(data)
        var decodedFrames = [Data]()
        var errors = [String]()

        while let delimIndex = buffer.firstIndex(of: 0x00) {
            let start = buffer.startIndex
            if delimIndex > start {
                let frameSlice = Data(buffer[start..<delimIndex])
                if let decoded = COBSDecoder.decode(frameSlice) {
                    decodedFrames.append(decoded)
                } else {
                    errors.append("COBS decode failed for frame of size \(frameSlice.count)")
                }
            }
            // Remove processed slice and the delimiter 0x00
            buffer.removeSubrange(start...delimIndex)
        }

        if buffer.count > maxBufferSize {
            errors.append("COBS buffer exceeded maximum capacity (\(maxBufferSize) bytes), resetting")
            buffer.removeAll()
        }

        let frameHandler = _onFrameDecoded
        let errorHandler = _onError
        lock.unlock()

        for frame in decodedFrames {
            frameHandler?(frame)
        }
        for err in errors {
            errorHandler?(err)
        }

        return decodedFrames
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        buffer.removeAll()
    }

    // MARK: - Static COBS Core Algorithm

    /// In-place COBS decoder conforming to WIRE_PROTOCOL.md Section 2.3.1 and 8.2.
    /// Returns nil if zero encountered or if offset pointer exceeds slice boundary.
    public static func decode(_ rawData: Data) -> Data? {
        let data = Data(rawData)
        guard !data.isEmpty else { return nil }
        var decoded = Data()
        decoded.reserveCapacity(data.count)
        var readIndex = 0
        let count = data.count

        while readIndex < count {
            let code = data[readIndex]
            if code == 0 { return nil } // Zero inside encoded body is strictly invalid
            readIndex += 1

            let copyCount = Int(code) - 1
            if readIndex + copyCount > count { return nil } // Bounds violation

            if copyCount > 0 {
                decoded.append(data.subdata(in: readIndex..<(readIndex + copyCount)))
                readIndex += copyCount
            }

            if code < 0xFF && readIndex < count {
                decoded.append(0)
            }
        }
        return decoded
    }

    /// Standard COBS encoder conforming to WIRE_PROTOCOL.md Section 2.3.1 and 8.2.
    public static func encode(_ rawData: Data) -> Data {
        let data = Data(rawData)
        var dest = Data()
        dest.reserveCapacity(data.count + (data.count / 254) + 2)
        var readIndex = 0
        var codeIndex = 0
        dest.append(1) // Code placeholder
        var code: UInt8 = 1

        while readIndex < data.count {
            let b = data[readIndex]
            readIndex += 1

            if b == 0 {
                dest[codeIndex] = code
                code = 1
                codeIndex = dest.count
                dest.append(1)
            } else {
                dest.append(b)
                code += 1
                if code == 0xFF {
                    dest[codeIndex] = code
                    code = 1
                    codeIndex = dest.count
                    dest.append(1)
                }
            }
        }
        dest[codeIndex] = code
        return dest
    }

    /// Wraps raw payload in standard USB Serial wire framing: 0x00 + COBS(payload) + 0x00.
    public static func frame(_ rawData: Data) -> Data {
        let data = Data(rawData)
        var framed = Data([0x00])
        framed.append(encode(data))
        framed.append(0x00)
        return framed
    }

    /// Strips leading and trailing delimiters and decodes inner COBS content.
    public static func deframe(_ rawFramed: Data) -> Data? {
        let framed = Data(rawFramed)
        guard framed.count >= 3 else { return nil }
        guard framed.first == 0x00 && framed.last == 0x00 else { return nil }
        let inner = framed.subdata(in: 1..<(framed.count - 1))
        return decode(inner)
    }
}
