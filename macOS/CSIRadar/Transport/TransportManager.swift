//
//  TransportManager.swift
//  CSIRadar
//
//  Unified Hot-Switch Transport Controller & Deduplication Engine
//  Supports .usb, .udp, .both with zero-drop switching and sequence history caching.
//

import Foundation

public protocol TransportDelegate: AnyObject, Sendable {
    func transportManager(_ manager: TransportManager, didReceiveCSIFrame frame: CSIRawFrame)
    func transportManager(_ manager: TransportManager, didReceiveNodeStatus status: NodeStatusTelemetry)
    func transportManager(_ manager: TransportManager, didReceiveCommandAck ack: CommandAck)
    func transportManager(_ manager: TransportManager, didEncounterError error: Error)
}

public extension TransportDelegate {
    func transportManager(_ manager: TransportManager, didReceiveCSIFrame frame: CSIRawFrame) {}
    func transportManager(_ manager: TransportManager, didReceiveNodeStatus status: NodeStatusTelemetry) {}
    func transportManager(_ manager: TransportManager, didReceiveCommandAck ack: CommandAck) {}
    func transportManager(_ manager: TransportManager, didEncounterError error: Error) {}
}

public struct TransportMetrics: Equatable, Sendable {
    public var totalFramesReceived: UInt64 = 0
    public var duplicateFrames: UInt64 = 0
    public var droppedSequenceGaps: UInt64 = 0
    public var crcErrors: UInt64 = 0
    public var lastSequenceNumber: UInt32? = nil

    public var packetLossPercentage: Double {
        let totalExpected = totalFramesReceived + droppedSequenceGaps
        guard totalExpected > 0 else { return 0.0 }
        return (Double(droppedSequenceGaps) / Double(totalExpected)) * 100.0
    }
}

public final class TransportManager: @unchecked Sendable {
    private let lock = NSLock()
    private let parserLock = NSLock()

    private weak var _delegate: TransportDelegate?
    public var delegate: TransportDelegate? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    private var _onCSIFrame: ((CSIRawFrame) -> Void)?
    public var onCSIFrame: ((CSIRawFrame) -> Void)? {
        get { lock.withLock { _onCSIFrame } }
        set { lock.withLock { _onCSIFrame = newValue } }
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

    private var ackHandlers = [@Sendable (CommandAck) -> Void]()

    public func addAckHandler(_ handler: @escaping @Sendable (CommandAck) -> Void) {
        lock.withLock {
            ackHandlers.append(handler)
        }
    }

    private var _onError: ((Error) -> Void)?
    public var onError: ((Error) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }

    private var _onTransportModeChanged: ((TransportMode) -> Void)?
    public var onTransportModeChanged: ((TransportMode) -> Void)? {
        get { lock.withLock { _onTransportModeChanged } }
        set { lock.withLock { _onTransportModeChanged = newValue } }
    }

    public private(set) var mode: TransportMode
    public let serialTransport: SerialTransport
    public let udpTransport: UDPTransport
    public let parser: WireProtocolParser

    public var discoveredSerialPort: String? {
        SerialTransport.discoverPort()
    }

    public func connectSerial(port: String? = nil, baudRate: Int = 921600) throws {
        try serialTransport.open(port: port, baudRate: baudRate)
    }

    private var _activeGatewayIP: String = "192.168.4.1"
    public var activeGatewayIP: String {
        get { lock.withLock { _activeGatewayIP } }
        set { lock.withLock { _activeGatewayIP = newValue } }
    }

    // Deduplication sequence caches for .both concurrent mode (isolated by packet type)
    private var recentCSISequences = Set<UInt32>()
    private var csiSequenceRing = [UInt32]()

    private var recentNodeStatusSequences = Set<UInt32>()
    private var nodeStatusSequenceRing = [UInt32]()

    private var recentAckSequences = Set<UInt32>()
    private var ackSequenceRing = [UInt32]()

    private let maxCacheSize = 2048

    // Internal metrics & thread synchronization
    private var internalMetrics = TransportMetrics()

    public var metrics: TransportMetrics {
        lock.withLock { internalMetrics }
    }

    /// Resets all sequence continuity, drop metrics, and deduplication caches cleanly.
    public func resetMetrics() {
        lock.withLock {
            internalMetrics = TransportMetrics()
            recentCSISequences.removeAll()
            csiSequenceRing.removeAll()
            recentNodeStatusSequences.removeAll()
            nodeStatusSequenceRing.removeAll()
            recentAckSequences.removeAll()
            ackSequenceRing.removeAll()
        }
        serialTransport.resetStats()
    }

    public init(
        initialMode: TransportMode = .usb,
        serialTransport: SerialTransport = SerialTransport(),
        udpTransport: UDPTransport = UDPTransport(),
        parser: WireProtocolParser = WireProtocolParser()
    ) {
        self.mode = initialMode
        self.serialTransport = serialTransport
        self.udpTransport = udpTransport
        self.parser = parser

        setupPipelines()
    }

    private func setupPipelines() {
        // Wire up Serial frame reception (COBS decoded by SerialTransport)
        serialTransport.onFrameDecoded = { [weak self] rawPacket in
            guard let self = self else { return }
            let activeMode = self.lock.withLock { self.mode }

            if activeMode == .usb || activeMode == .both {
                self.parsePacketSafely(rawPacket)
            }
        }

        serialTransport.onError = { [weak self] error in
            guard let self = self else { return }
            let (errHandler, del) = self.lock.withLock { (self._onError, self._delegate) }
            errHandler?(error)
            del?.transportManager(self, didEncounterError: error)
        }

        // Wire up UDP datagram reception (Direct datagrams)
        udpTransport.onDatagramReceived = { [weak self] datagram in
            guard let self = self else { return }
            let activeMode = self.lock.withLock { self.mode }

            if activeMode == .udp || activeMode == .both {
                self.parsePacketSafely(datagram)
            }
        }

        udpTransport.onError = { [weak self] error in
            guard let self = self else { return }
            let (errHandler, del) = self.lock.withLock { (self._onError, self._delegate) }
            errHandler?(error)
            del?.transportManager(self, didEncounterError: error)
        }

        // Wire up WireProtocolParser outputs
        parser.onCSIData = { [weak self] frame in
            self?.handleReceivedCSIFrame(frame)
        }

        parser.onNodeStatus = { [weak self] status in
            self?.handleReceivedNodeStatus(status)
        }

        parser.onCommandAck = { [weak self] ack in
            self?.handleReceivedCommandAck(ack)
        }

        parser.onLogMsg = { [weak self] logEntry in
            self?.handleReceivedLogMsg(logEntry)
        }

        parser.onError = { [weak self] errMsg in
            guard let self = self else { return }
            self.lock.withLock {
                self.internalMetrics.crcErrors += 1
            }

            let (errHandler, del) = self.lock.withLock { (self._onError, self._delegate) }
            let err = NSError(domain: "TransportManager.Parser", code: -1, userInfo: [NSLocalizedDescriptionKey: errMsg])
            errHandler?(err)
            del?.transportManager(self, didEncounterError: err)
        }
    }

    private func parsePacketSafely(_ packet: Data) {
        parserLock.withLock {
            parser.processRawPacket(Data(packet))
        }
    }

    // MARK: - Zero-Drop Hot-Switching

    /// Hot-switch between .usb, .udp, and .both seamlessly without dropping state.
    public func switchTransport(to newMode: TransportMode) {
        let (changed, modeChangedHandler) = lock.withLock { () -> (Bool, ((TransportMode) -> Void)?) in
            guard mode != newMode else { return (false, nil) }
            mode = newMode
            return (true, _onTransportModeChanged)
        }

        guard changed else { return }

        switch newMode {
        case .usb:
            udpTransport.stop()
        case .udp:
            try? udpTransport.start()
        case .both:
            try? udpTransport.start()
        }

        modeChangedHandler?(newMode)
    }

    public func setTransportMode(_ newMode: TransportMode) {
        switchTransport(to: newMode)
    }

    // MARK: - Frame Delivery & Deduplication

    private func handleReceivedCSIFrame(_ frame: CSIRawFrame) {
        let shouldDeliver = lock.withLock { () -> Bool in
            // Deduplication in .both mode
            if mode == .both && recentCSISequences.contains(frame.sequenceNumber) {
                internalMetrics.duplicateFrames += 1
                return false
            }

            recordCSISequenceUnlocked(frame.sequenceNumber)
            updateCSISequenceContinuityUnlocked(frame.sequenceNumber)
            return true
        }

        guard shouldDeliver else { return }

        let (handler, del) = lock.withLock { (_onCSIFrame, _delegate) }
        handler?(frame)
        del?.transportManager(self, didReceiveCSIFrame: frame)
    }

    private func updateCSISequenceContinuityUnlocked(_ currentSeq: UInt32) {
        guard let last = internalMetrics.lastSequenceNumber else {
            // Initial startup sync: initialize on first received CSI_DATA frame without counting a gap
            internalMetrics.lastSequenceNumber = currentSeq
            internalMetrics.totalFramesReceived = 1
            return
        }

        internalMetrics.totalFramesReceived += 1

        // 32-bit wrapping subtraction delta
        let delta = currentSeq &- last

        if delta == 0 {
            // Exact same sequence: duplicate frame
            internalMetrics.duplicateFrames += 1
            return
        }

        // Support uint16 wrap-around if sequence numbers fit within uint16 range
        if last <= 0xFFFF && currentSeq < 100 {
            let delta16 = UInt16(truncatingIfNeeded: currentSeq) &- UInt16(truncatingIfNeeded: last)
            if delta16 > 0 && delta16 <= 1000 {
                if delta16 > 1 {
                    let gap = delta16 - 1
                    internalMetrics.droppedSequenceGaps += UInt64(gap)
                }
                internalMetrics.lastSequenceNumber = currentSeq
                return
            }
        }

        // Forward delta
        if delta < 0x8000_0000 {
            // Forward jump: delta == 1 is consecutive; delta > 1 is a sequence gap
            if delta > 1 {
                // If jump is within plausible drop range (<= 500 frames, ~25s at 20 Hz), count gap;
                // if it's a massive forward jump (> 500), re-sync baseline without inflating gaps
                if delta <= 500 {
                    let gap = delta - 1
                    internalMetrics.droppedSequenceGaps += UInt64(gap)
                }
            }
            internalMetrics.lastSequenceNumber = currentSeq
        } else {
            // delta >= 0x8000_0000 indicates negative / out-of-order jump (currentSeq < last)
            // Ignore out-of-order packets: do NOT count a gap, do NOT regress lastSequenceNumber
        }
    }

    private func handleReceivedNodeStatus(_ status: NodeStatusTelemetry) {
        let shouldDeliver = lock.withLock { () -> Bool in
            if mode == .both && recentNodeStatusSequences.contains(status.sequenceNumber) {
                return false
            }
            recordNodeStatusSequenceUnlocked(status.sequenceNumber)
            _activeGatewayIP = status.activeGatewayIP
            return true
        }

        guard shouldDeliver else { return }

        let (handler, del) = lock.withLock { (_onNodeStatus, _delegate) }
        handler?(status)
        del?.transportManager(self, didReceiveNodeStatus: status)
    }

    private func handleReceivedCommandAck(_ ack: CommandAck) {
        let shouldDeliver = lock.withLock { () -> Bool in
            if mode == .both && recentAckSequences.contains(ack.sequenceNumber) {
                return false
            }
            recordAckSequenceUnlocked(ack.sequenceNumber)
            return true
        }

        guard shouldDeliver else { return }

        let (handler, del, extraHandlers) = lock.withLock { (_onCommandAck, _delegate, ackHandlers) }
        handler?(ack)
        for extra in extraHandlers {
            extra(ack)
        }
        del?.transportManager(self, didReceiveCommandAck: ack)
    }

    private func handleReceivedLogMsg(_ entry: DeviceLogEntry) {
        Task { @MainActor in
            LogStore.shared.appendEntry(entry)
        }
        let handler = lock.withLock { _onLogMsg }
        handler?(entry)
    }

    private func recordCSISequenceUnlocked(_ seq: UInt32) {
        recentCSISequences.insert(seq)
        csiSequenceRing.append(seq)
        if csiSequenceRing.count > maxCacheSize {
            let evicted = csiSequenceRing.removeFirst()
            recentCSISequences.remove(evicted)
        }
    }

    private func recordNodeStatusSequenceUnlocked(_ seq: UInt32) {
        recentNodeStatusSequences.insert(seq)
        nodeStatusSequenceRing.append(seq)
        if nodeStatusSequenceRing.count > maxCacheSize {
            let evicted = nodeStatusSequenceRing.removeFirst()
            recentNodeStatusSequences.remove(evicted)
        }
    }

    private func recordAckSequenceUnlocked(_ seq: UInt32) {
        recentAckSequences.insert(seq)
        ackSequenceRing.append(seq)
        if ackSequenceRing.count > maxCacheSize {
            let evicted = ackSequenceRing.removeFirst()
            recentAckSequences.remove(evicted)
        }
    }

    // MARK: - Outgoing Command Transmission

    /// Dispatches command packet across currently active transport channels.
    public func sendCommand(
        rawPacket: Data,
        framedPacket: Data,
        host: String? = nil,
        port: UInt16 = WireProtocolConstants.defaultUDPPort
    ) async throws {
        let (activeMode, targetHost) = lock.withLock {
            (mode, host ?? _activeGatewayIP)
        }

        switch activeMode {
        case .usb:
            try serialTransport.write(framedPacket)
        case .udp:
            try await udpTransport.send(datagram: rawPacket, to: targetHost, port: port)
        case .both:
            try serialTransport.write(framedPacket)
            try await udpTransport.send(datagram: rawPacket, to: targetHost, port: port)
        }
    }

    // MARK: - Testing / Simulation Helpers

    public func ingestSerialData(_ data: Data) {
        serialTransport.injectBytesForTesting(Data(data))
    }

    public func ingestUDPData(_ data: Data) {
        udpTransport.injectDatagramForTesting(Data(data))
    }

    public func ingestCSIFrameForTesting(_ frame: CSIRawFrame) {
        handleReceivedCSIFrame(frame)
    }

    public func ingestNodeStatusForTesting(_ status: NodeStatusTelemetry) {
        handleReceivedNodeStatus(status)
    }

    public func ingestCommandAckForTesting(_ ack: CommandAck) {
        handleReceivedCommandAck(ack)
    }

    public func ingestLogMsgForTesting(_ entry: DeviceLogEntry) {
        handleReceivedLogMsg(entry)
    }
}
