//
//  CSIFrameBuffer.swift
//  CSIRadar
//
//  Thread-safe Ring Buffer for CSI Raw Frames & Slicing Engine
//  Conforms to TASK-04 specifications.
//

import Foundation

/// Thread-safe ring buffer storing up to `capacity` CSI frames (default 1,000 frames,
/// representing 10s @ 100 Hz or 50s @ 20 Hz) with indexed time-series slicing.
public final class CSIFrameBuffer: @unchecked Sendable {
    public let capacity: Int

    private var buffer: [CSIRawFrame?]
    private var head: Int = 0 // points to the next write slot
    private var _count: Int = 0
    private let lock = NSLock()

    /// Initializes a frame buffer with the specified capacity (default: 1,000 frames).
    public init(capacity: Int = 1000) {
        precondition(capacity > 0, "Buffer capacity must be greater than 0")
        self.capacity = capacity
        self.buffer = [CSIRawFrame?](repeating: nil, count: capacity)
    }

    /// Number of frames currently held in the ring buffer.
    public var count: Int {
        lock.withLock { _count }
    }

    /// True if the buffer contains zero frames.
    public var isEmpty: Bool {
        lock.withLock { _count == 0 }
    }

    /// True if the buffer has reached maximum capacity.
    public var isFull: Bool {
        lock.withLock { _count == capacity }
    }

    /// Appends a new CSI frame to the circular buffer in an atomic, thread-safe manner.
    public func append(_ frame: CSIRawFrame) {
        lock.lock()
        buffer[head] = frame
        head = (head + 1) % capacity
        if _count < capacity {
            _count += 1
        }
        lock.unlock()
    }

    /// Appends multiple frames into the buffer.
    public func append(contentsOf frames: [CSIRawFrame]) {
        lock.lock()
        for frame in frames {
            buffer[head] = frame
            head = (head + 1) % capacity
            if _count < capacity {
                _count += 1
            }
        }
        lock.unlock()
    }

    /// Flushes all frames and resets indices.
    public func clear() {
        lock.lock()
        buffer = [CSIRawFrame?](repeating: nil, count: capacity)
        head = 0
        _count = 0
        lock.unlock()
    }

    /// Retrieves the most recently ingested frame, if available.
    public var latestFrame: CSIRawFrame? {
        lock.withLock {
            guard _count > 0 else { return nil }
            let latestIdx = (head - 1 + capacity) % capacity
            return buffer[latestIdx]
        }
    }

    /// Returns up to `n` most recent frames in chronological order (oldest to newest).
    public func frames(lastN n: Int) -> [CSIRawFrame] {
        lock.lock()
        defer { lock.unlock() }
        let fetchCount = min(max(0, n), _count)
        guard fetchCount > 0 else { return [] }

        var result = [CSIRawFrame]()
        result.reserveCapacity(fetchCount)
        let startIdx = (head - fetchCount + capacity) % capacity
        for i in 0..<fetchCount {
            let idx = (startIdx + i) % capacity
            if let frame = buffer[idx] {
                result.append(frame)
            }
        }
        return result
    }

    /// Returns all stored frames in chronological order (oldest to newest).
    public func allFrames() -> [CSIRawFrame] {
        return frames(lastN: capacity)
    }

    /// Returns frames within the sliding window of `seconds` relative to the latest frame.
    /// Safely handles Double.infinity, Double.nan, and non-positive durations.
    public func frames(lastSeconds seconds: Double) -> [CSIRawFrame] {
        lock.lock()
        defer { lock.unlock() }
        guard _count > 0, seconds.isFinite, seconds > 0 else { return [] }

        let latestIdx = (head - 1 + capacity) % capacity
        guard let latest = buffer[latestIdx] else { return [] }

        let windowUs: UInt64
        if seconds * 1_000_000.0 >= Double(UInt64.max) {
            windowUs = UInt64.max
        } else {
            windowUs = UInt64(seconds * 1_000_000.0)
        }

        // If timestamps are populated and non-zero, slice by microsecond timestamp
        if latest.timestampUs > 0 {
            let cutoffUs = latest.timestampUs > windowUs ? (latest.timestampUs - windowUs) : 0
            var result = [CSIRawFrame]()
            result.reserveCapacity(_count)

            for i in 0..<_count {
                let idx = (head - 1 - i + capacity) % capacity
                guard let frame = buffer[idx] else { break }
                if frame.timestampUs >= cutoffUs {
                    result.append(frame)
                } else {
                    break
                }
            }
            return result.reversed()
        } else {
            // Fallback: estimate count based on csiRateHz
            let rate = latest.csiRateHz > 0 ? Double(latest.csiRateHz) : 20.0
            let frameCountEstimate = ceil(seconds * rate)
            let estimatedCount: Int
            if frameCountEstimate >= Double(Int.max) {
                estimatedCount = _count
            } else {
                estimatedCount = min(_count, max(1, Int(frameCountEstimate)))
            }
            var result = [CSIRawFrame]()
            result.reserveCapacity(estimatedCount)
            let startIdx = (head - estimatedCount + capacity) % capacity
            for i in 0..<estimatedCount {
                let idx = (startIdx + i) % capacity
                if let frame = buffer[idx] {
                    result.append(frame)
                }
            }
            return result
        }
    }

    /// Slices amplitude values for a specific subcarrier over the most recent `n` frames.
    public func subcarrierAmplitudes(subcarrierIndex: Int, lastN n: Int) -> [Float] {
        let recent = frames(lastN: n)
        var result = [Float]()
        result.reserveCapacity(recent.count)
        for frame in recent {
            guard subcarrierIndex >= 0 && subcarrierIndex < frame.subcarriers.count else { continue }
            result.append(frame.subcarriers[subcarrierIndex].amplitude)
        }
        return result
    }

    /// Slices amplitude values for a specific subcarrier over the last `seconds`.
    public func subcarrierAmplitudes(subcarrierIndex: Int, lastSeconds seconds: Double) -> [Float] {
        let recent = frames(lastSeconds: seconds)
        var result = [Float]()
        result.reserveCapacity(recent.count)
        for frame in recent {
            guard subcarrierIndex >= 0 && subcarrierIndex < frame.subcarriers.count else { continue }
            result.append(frame.subcarriers[subcarrierIndex].amplitude)
        }
        return result
    }

    /// Slices all subcarrier amplitudes over the most recent `n` frames.
    /// Returns 2D array of dimensions [numSubcarriers][numFrames].
    public func allSubcarrierAmplitudes(lastN n: Int) -> [[Float]] {
        let recent = frames(lastN: n)
        guard let first = recent.first else { return [] }
        let kCount = first.subcarriers.count
        var matrix = [[Float]](repeating: [Float](), count: kCount)
        for k in 0..<kCount {
            matrix[k].reserveCapacity(recent.count)
        }
        for frame in recent {
            let limit = min(kCount, frame.subcarriers.count)
            for k in 0..<limit {
                matrix[k].append(frame.subcarriers[k].amplitude)
            }
        }
        return matrix
    }

    /// Slices all subcarrier amplitudes over the sliding window of `seconds`.
    /// Returns 2D array of dimensions [numSubcarriers][numFrames].
    public func allSubcarrierAmplitudes(lastSeconds seconds: Double) -> [[Float]] {
        let recent = frames(lastSeconds: seconds)
        guard let first = recent.first else { return [] }
        let kCount = first.subcarriers.count
        var matrix = [[Float]](repeating: [Float](), count: kCount)
        for k in 0..<kCount {
            matrix[k].reserveCapacity(recent.count)
        }
        for frame in recent {
            let limit = min(kCount, frame.subcarriers.count)
            for k in 0..<limit {
                matrix[k].append(frame.subcarriers[k].amplitude)
            }
        }
        return matrix
    }
}
