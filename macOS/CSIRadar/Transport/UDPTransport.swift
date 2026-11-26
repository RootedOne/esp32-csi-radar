//
//  UDPTransport.swift
//  CSIRadar
//
//  Apple Network.framework UDP Socket Ingestion (Port 5005)
//  Bypasses COBS for direct atomic datagram processing.
//

import Foundation
import Network

public protocol UDPTransportDelegate: AnyObject, Sendable {
    func udpTransport(_ transport: UDPTransport, didReceiveDatagram data: Data)
    func udpTransport(_ transport: UDPTransport, didEncounterError error: Error)
}

public final class UDPTransport: @unchecked Sendable {
    private let lock = NSLock()

    private weak var _delegate: UDPTransportDelegate?
    public var delegate: UDPTransportDelegate? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    private var _onDatagramReceived: ((Data) -> Void)?
    public var onDatagramReceived: ((Data) -> Void)? {
        get { lock.withLock { _onDatagramReceived } }
        set { lock.withLock { _onDatagramReceived = newValue } }
    }

    private var _onError: ((Error) -> Void)?
    public var onError: ((Error) -> Void)? {
        get { lock.withLock { _onError } }
        set { lock.withLock { _onError = newValue } }
    }

    private var _onDatagramSentForTesting: ((Data, String, UInt16) -> Void)?
    public var onDatagramSentForTesting: ((Data, String, UInt16) -> Void)? {
        get { lock.withLock { _onDatagramSentForTesting } }
        set { lock.withLock { _onDatagramSentForTesting = newValue } }
    }

    private var _isListening: Bool = false
    public var isListening: Bool {
        lock.withLock { _isListening }
    }

    private var _port: UInt16 = WireProtocolConstants.defaultUDPPort
    public var port: UInt16 {
        lock.withLock { _port }
    }

    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "com.csiradar.udp.listener", qos: .userInteractive)

    public init() {}

    /// Binds an NWListener to the specified UDP port (default 5005).
    public func start(port: UInt16 = WireProtocolConstants.defaultUDPPort) throws {
        lock.lock()
        defer { lock.unlock() }

        if _isListening {
            stopUnlocked()
        }

        self._port = port
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "UDPTransport", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }

        let newListener = try NWListener(using: params, on: nwPort)

        newListener.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.lock.withLock {
                    self._isListening = true
                }
            case .failed(let error):
                let (errHandler, del) = self.lock.withLock { () -> (((Error) -> Void)?, UDPTransportDelegate?) in
                    self._isListening = false
                    return (self._onError, self._delegate)
                }
                errHandler?(error)
                del?.udpTransport(self, didEncounterError: error)
            case .cancelled:
                self.lock.withLock {
                    self._isListening = false
                }
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            guard let self = self else { return }
            self.setupConnection(connection)
        }

        newListener.start(queue: listenerQueue)
        self.listener = newListener
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopUnlocked()
    }

    private func stopUnlocked() {
        if let listener = listener {
            listener.cancel()
            self.listener = nil
        }
        _isListening = false
    }

    private func setupConnection(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self = self, let connection = connection else { return }
            if state == .ready {
                self.receiveMessage(on: connection)
            }
        }
        connection.start(queue: listenerQueue)
    }

    private func receiveMessage(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] content, _, _, error in
            guard let self = self else { return }
            if let data = content, !data.isEmpty {
                self.handleDatagram(data)
            }
            if let error = error {
                let (errHandler, del) = self.lock.withLock { (self._onError, self._delegate) }
                errHandler?(error)
                del?.udpTransport(self, didEncounterError: error)
                return
            }
            if let connection = connection {
                self.receiveMessage(on: connection)
            }
        }
    }

    /// Transmits raw datagram over UDP with double-resume protection.
    public func send(datagram: Data, to host: String, port: UInt16 = WireProtocolConstants.defaultUDPPort) async throws {
        let sentCallback = lock.withLock { _onDatagramSentForTesting }
        sentCallback?(datagram, host, port)

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "UDPTransport", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }

        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: .udp
        )

        return try await withCheckedThrowingContinuation { continuation in
            let resumeLock = NSLock()
            var hasResumed = false

            let safeResume: (Result<Void, Error>) -> Void = { result in
                resumeLock.lock()
                guard !hasResumed else {
                    resumeLock.unlock()
                    return
                }
                hasResumed = true
                resumeLock.unlock()

                switch result {
                case .success:
                    continuation.resume()
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: datagram, completion: .contentProcessed { error in
                        if let error = error {
                            safeResume(.failure(error))
                        } else {
                            safeResume(.success(()))
                        }
                        connection.cancel()
                    })
                case .failed(let error):
                    safeResume(.failure(error))
                    connection.cancel()
                case .cancelled:
                    safeResume(.failure(NSError(domain: "UDPTransport", code: -1, userInfo: [NSLocalizedDescriptionKey: "Connection cancelled"])))
                default:
                    break
                }
            }
            connection.start(queue: self.listenerQueue)
        }
    }

    // MARK: - Testing / Simulated Datagram Ingestion Interface

    /// Directly injects a raw UDP datagram for unit testing.
    public func injectDatagramForTesting(_ rawData: Data) {
        handleDatagram(Data(rawData))
    }

    private func handleDatagram(_ rawData: Data) {
        let data = Data(rawData)
        let (rxHandler, del) = lock.withLock { (_onDatagramReceived, _delegate) }
        rxHandler?(data)
        del?.udpTransport(self, didReceiveDatagram: data)
    }
}
