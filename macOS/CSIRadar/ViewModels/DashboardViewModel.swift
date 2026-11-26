//
//  DashboardViewModel.swift
//  CSIRadar
//
//  Central Dashboard View Model, Command Dispatcher & Telemetry Coordinator
//  Conforms strictly to TASK-06 specifications.
//

import Foundation
import SwiftUI
import Combine

public typealias TransportManagerDelegate = TransportDelegate

@MainActor
public final class DashboardViewModel: ObservableObject {

    // MARK: - Injected Dependencies

    public let transportManager: TransportManager
    public let commandDispatcher: CommandDispatcher
    public var radarSweepViewModel: RadarSweepViewModel

    // MARK: - Advanced DSP Pipeline Controls (Tier 1)

    @Published public var isPhaseFusionEnabled: Bool = true {
        didSet {
            radarSweepViewModel.isPhaseFusionEnabled = isPhaseFusionEnabled
        }
    }

    @Published public var isPCADenoisingEnabled: Bool = true {
        didSet {
            radarSweepViewModel.isPCADenoisingEnabled = isPCADenoisingEnabled
        }
    }

    @Published public var isAdaptiveBaselineEnabled: Bool = true {
        didSet {
            radarSweepViewModel.isAdaptiveBaselineEnabled = isAdaptiveBaselineEnabled
        }
    }

    // MARK: - Published Live Telemetry (NodeStatusTelemetry)

    @Published public var wifiRssi: Int8 = -60
    @Published public var actualHz: UInt16 = 20
    @Published public var droppedFrames: UInt32 = 0
    @Published public var activeGatewayIP: String = "192.168.4.1"
    @Published public var targetMode: TargetMode = .autoGateway
    @Published public var heapFree: UInt32 = 188720
    @Published public var uptimeMs: UInt64 = 0
    @Published public var transportMode: TransportMode = .usb

    // MARK: - Published Control & Interaction State

    @Published public var selectedRate: Int = 20
    @Published public var selectedTransport: TransportMode = .usb
    @Published public var targetIPInput: String = ""
    @Published public var sensitivity: Double = 1.0
    @Published public var sensitivityPreset: String = "Normal"
    @Published public var showRebootAlert: Bool = false
    @Published public var isConnected: Bool = false
    @Published public var connectedPort: String? = nil
    @Published public var isPaused: Bool = false
    @Published public var isCommandPending: Bool = false
    @Published public var pendingCommandDescription: String? = nil
    @Published public var lastErrorMessage: String? = nil
    @Published public var lastAck: CommandAck? = nil

    // MARK: - Drawer & Persistent NVS Config State

    @Published public var activeNVSConfig: DeviceNVSConfig = DeviceNVSConfig()
    @Published public var isDrawerOpen: Bool = false {
        didSet {
            if isDrawerOpen {
                populateCredentialsOnInitialOpenIfNeeded()
            }
        }
    }
    @Published public var drawerTab: Int = 0 // 0: Firmware Config, 1: Live Logs
    @Published public var isFlasherRunning: Bool = false

    // MARK: - Draft Drawer Config State

    @Published public var draftWifiSSID: String = "iPhone-"
    @Published public var draftWifiPass: String = "12345678"
    @Published public var showDraftPassword: Bool = false
    @Published public var draftSampleRateHz: Double = 20
    @Published public var draftProbeIP: String = "0.0.0.0"
    @Published public var draftTransportMode: TransportMode = .usb
    @Published public var draftUDPPort: String = "5555"
    @Published public var draftCsiLLTF: Bool = true
    @Published public var draftCsiHTLTF: Bool = true
    @Published public var draftCsiSTBCHTLTF2: Bool = true
    @Published public var draftCsiLTFMerge: Bool = true
    @Published public var showFactoryResetAlert: Bool = false

    public private(set) var hasPopulatedCredentialsOnInitialOpen: Bool = false

    /// Populates SSID and password drafts from active NVS config ONLY on initial open.
    public func populateCredentialsOnInitialOpenIfNeeded() {
        guard !hasPopulatedCredentialsOnInitialOpen else { return }
        hasPopulatedCredentialsOnInitialOpen = true
        draftWifiSSID = activeNVSConfig.wifiSSID
        draftWifiPass = activeNVSConfig.wifiPass
    }

    /// Synchronizes drawer draft controls with active NVS config.
    /// By default, does NOT overwrite draft SSID & Password unless `populateCredentials` is explicitly true (e.g. Read from Node).
    public func syncDraftConfigFromActive(populateCredentials: Bool = false) {
        if populateCredentials {
            draftWifiSSID = activeNVSConfig.wifiSSID
            draftWifiPass = activeNVSConfig.wifiPass
        }
        draftSampleRateHz = Double(activeNVSConfig.sampleRateHz)
        draftProbeIP = activeNVSConfig.probeIP
        draftTransportMode = activeNVSConfig.transportMode
        draftUDPPort = String(activeNVSConfig.udpPort)
        draftCsiLLTF = activeNVSConfig.csiLLTF
        draftCsiHTLTF = activeNVSConfig.csiHTLTF
        draftCsiSTBCHTLTF2 = activeNVSConfig.csiSTBCHTLTF2
        draftCsiLTFMerge = activeNVSConfig.csiLTFMerge
    }

    private var errorClearTask: Task<Void, Never>? = nil

    /// Sets an error message and automatically schedules auto-clear after 5 seconds.
    public func setErrorMessage(_ message: String?) {
        errorClearTask?.cancel()
        errorClearTask = nil
        lastErrorMessage = message
        if message != nil {
            errorClearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000) // 5 seconds
                guard !Task.isCancelled else { return }
                if self?.lastErrorMessage == message {
                    self?.lastErrorMessage = nil
                }
            }
        }
    }

    /// Clears any active error message immediately.
    public func clearError() {
        errorClearTask?.cancel()
        errorClearTask = nil
        lastErrorMessage = nil
    }

    // MARK: - Computed Properties

    public var isManualTarget: Bool {
        targetMode == .manual
    }

    /// Formatted uptime string.
    /// Returns "HH:MM:SS" when days == 0 (e.g. "02:00:00" for 7,200,000 ms),
    /// or "DD:HH:MM:SS" when days > 0.
    public var formattedUptime: String {
        let totalSeconds = Int(uptimeMs / 1000)
        let days = totalSeconds / 86400
        let hours = (totalSeconds % 86400) / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if days > 0 {
            return String(format: "%02d:%02d:%02d:%02d", days, hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
    }

    /// Strict DD:HH:MM:SS formatted uptime.
    public var formattedUptimeDDHHMMSS: String {
        let totalSeconds = Int(uptimeMs / 1000)
        let days = totalSeconds / 86400
        let hours = (totalSeconds % 86400) / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d:%02d:%02d", days, hours, minutes, seconds)
    }

    public var formattedHeapFree: String {
        String(format: "%.1f KB", Double(heapFree) / 1024.0)
    }

    @Published public var packetLossPercentage: Double = 0.0
    @Published public var droppedSequenceGaps: UInt64 = 0
    @Published public var totalFramesReceived: UInt64 = 0

    /// Synchronizes published metrics with the underlying transport metrics.
    public func syncMetricsFromTransport() {
        let metrics = transportManager.metrics
        self.packetLossPercentage = metrics.packetLossPercentage
        self.droppedSequenceGaps = metrics.droppedSequenceGaps
        self.totalFramesReceived = metrics.totalFramesReceived
    }

    /// Resets published transport metrics to zero.
    public func resetPublishedMetrics() {
        self.packetLossPercentage = 0.0
        self.droppedSequenceGaps = 0
        self.totalFramesReceived = 0
    }

    public var isCalibrated: Bool {
        radarSweepViewModel.isCalibrated
    }

    public var calibrationProgress: Float {
        radarSweepViewModel.calibrationProgress
    }

    // MARK: - Initialization

    public init(
        transportManager: TransportManager = TransportManager(),
        commandDispatcher: CommandDispatcher? = nil,
        radarSweepViewModel: RadarSweepViewModel? = nil
    ) {
        self.transportManager = transportManager
        self.commandDispatcher = commandDispatcher ?? CommandDispatcher(transportManager: transportManager)
        let rsvm = radarSweepViewModel ?? RadarSweepViewModel()
        self.radarSweepViewModel = rsvm

        if self.commandDispatcher.transportManager == nil {
            self.commandDispatcher.transportManager = transportManager
        }

        self.transportMode = transportManager.mode
        self.selectedTransport = transportManager.mode
        self.activeGatewayIP = transportManager.activeGatewayIP

        transportManager.delegate = self
    }

    // MARK: - Telemetry & Frame Ingestion

    public func handleCSIFrame(_ frame: CSIRawFrame) {
        guard !isPaused else { return }
        radarSweepViewModel.ingestFrame(frame)
        syncMetricsFromTransport()
    }

    public func handleNodeStatus(_ status: NodeStatusTelemetry) {
        // Detect node reboot if uptime rolled back
        if status.uptimeMs < self.uptimeMs && self.uptimeMs > 5000 {
            print("[DashboardViewModel] Detected node reboot (uptime reset from \(self.uptimeMs) to \(status.uptimeMs) ms). Resetting metrics.")
            transportManager.resetMetrics()
            resetPublishedMetrics()
        }

        self.wifiRssi = status.wifiRssi
        self.actualHz = status.actualHz
        if status.actualHz > 0 {
            radarSweepViewModel.uniformResampler.setTargetRate(rateHz: Double(status.actualHz))
            radarSweepViewModel.presenceDetector.sampleRateHz = Float(status.actualHz)
        }
        self.droppedFrames = status.droppedFrames
        self.activeGatewayIP = status.activeGatewayIP
        self.targetMode = status.targetMode
        self.heapFree = status.heapFree
        self.uptimeMs = status.uptimeMs
        self.transportMode = status.transportMode
        self.selectedTransport = status.transportMode
        syncMetricsFromTransport()
    }

    public func handleCommandAck(_ ack: CommandAck) {
        self.lastAck = ack
        self.isCommandPending = false
        self.pendingCommandDescription = nil
        if ack.isSuccess {
            self.clearError()
        }
        self.commandDispatcher.handleAck(ack)
    }

    public func handleError(_ error: Error) {
        setErrorMessage(error.localizedDescription)
    }

    public func ingestFrame(_ frame: CSIRawFrame) {
        handleCSIFrame(frame)
    }

    public func ingestNodeStatus(_ status: NodeStatusTelemetry) {
        handleNodeStatus(status)
    }

    // MARK: - Command Dispatch API

    /// Dispatches SET_RATE (1 to 100 Hz) to the node.
    public func dispatchRate(_ hz: UInt16) async throws {
        isCommandPending = true
        pendingCommandDescription = "Setting rate to \(hz) Hz..."
        selectedRate = Int(hz)
        radarSweepViewModel.uniformResampler.setTargetRate(rateHz: Double(hz))
        radarSweepViewModel.presenceDetector.sampleRateHz = Float(hz)

        do {
            let dispatcher = self.commandDispatcher
            let ack = try await Task.detached {
                try await dispatcher.setRate(targetHz: hz)
            }.value

            isCommandPending = false
            pendingCommandDescription = nil
            lastAck = ack
            clearError()
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    /// Dispatches SET_TRANSPORT (.usb, .udp, .both) to the node.
    public func dispatchTransport(_ mode: TransportMode) async throws {
        isCommandPending = true
        pendingCommandDescription = "Switching transport to \(mode)..."
        selectedTransport = mode

        do {
            let dispatcher = self.commandDispatcher
            let ack = try await Task.detached {
                try await dispatcher.setTransport(mode: mode)
            }.value

            transportManager.switchTransport(to: mode)
            transportMode = mode
            isCommandPending = false
            pendingCommandDescription = nil
            lastAck = ack
            clearError()
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    /// Dispatches SET_TARGET_IP to the node.
    public func dispatchTargetIP(_ ipString: String) async throws {
        let trimmed = ipString.trimmingCharacters(in: .whitespacesAndNewlines)
        isCommandPending = true
        pendingCommandDescription = "Setting target IP to \(trimmed)..."

        do {
            let dispatcher = self.commandDispatcher
            let ack = try await Task.detached {
                try await dispatcher.setTargetIP(ipString: trimmed)
            }.value

            activeGatewayIP = trimmed
            targetMode = (trimmed == "0.0.0.0") ? .autoGateway : .manual
            isCommandPending = false
            pendingCommandDescription = nil
            lastAck = ack
            clearError()
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    /// Reverts probe destination to dynamic DHCP auto-gateway (0.0.0.0).
    public func revertAutoGateway() async throws {
        try await dispatchTargetIP("0.0.0.0")
        targetIPInput = ""
        targetMode = .autoGateway
    }

    /// Starts a 200-frame baseline calibration in the radar sweep model.
    public func triggerCalibration() {
        radarSweepViewModel.reZeroBaseline()
    }

    /// Re-zeros the RF baseline and presence detector state to clear drift.
    public func reZeroBaseline() {
        radarSweepViewModel.reZeroBaseline()
    }

    /// Sets the detection sensitivity multiplier (0.25x to 3.0x).
    public func setSensitivity(_ value: Double) {
        let clamped = max(0.25, min(3.0, value))
        self.sensitivity = clamped
        self.radarSweepViewModel.presenceDetector.sensitivity = Float(clamped)
        if clamped <= 0.75 {
            self.sensitivityPreset = "Low (0.5x)"
        } else if clamped >= 1.5 {
            self.sensitivityPreset = "High (2.0x)"
        } else {
            self.sensitivityPreset = "Normal (1.0x)"
        }
    }

    /// Dispatches REBOOT command with 0xDEADBEEF confirmation key.
    public func dispatchReboot() async throws {
        isCommandPending = true
        pendingCommandDescription = "Rebooting node..."

        do {
            let dispatcher = self.commandDispatcher
            let ack = try await Task.detached {
                try await dispatcher.rebootNode(key: WireProtocolConstants.rebootKey)
            }.value

            transportManager.resetMetrics()
            resetPublishedMetrics()

            isCommandPending = false
            pendingCommandDescription = nil
            lastAck = ack
            clearError()
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    // MARK: - Persistent NVS Configuration & Flasher API

    /// Reads persistent NVS configuration from the connected ESP32-C6 node.
    /// `populateDraftCredentials` should ONLY be true when explicitly triggered by the user (Read from Node).
    @discardableResult
    public func fetchNVSConfig(populateDraftCredentials: Bool = false) async throws -> DeviceNVSConfig {
        isCommandPending = true
        pendingCommandDescription = "Reading active configuration from node..."

        do {
            let dispatcher = self.commandDispatcher
            let ack = try await Task.detached {
                try await dispatcher.getConfig()
            }.value

            isCommandPending = false
            pendingCommandDescription = nil
            lastAck = ack
            clearError()

            if let parsed = DeviceNVSConfig.parseFromPayload(ack.responsePayload) {
                self.activeNVSConfig = parsed
                self.syncDraftConfigFromActive(populateCredentials: populateDraftCredentials)
                self.selectedRate = Int(parsed.sampleRateHz)
                self.selectedTransport = parsed.transportMode
                self.targetIPInput = (parsed.probeIP == "0.0.0.0") ? "" : parsed.probeIP
                LogStore.shared.log(.app, level: .info, message: "Node config fetched: SSID=\(parsed.wifiSSID), Rate=\(parsed.sampleRateHz) Hz, Port=\(parsed.udpPort)")
                return parsed
            } else {
                throw NSError(domain: "DashboardViewModel", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid config payload received from node"])
            }
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    /// Applies configuration settings live and persists them to node NVS.
    public func applyNVSConfig(
        wifiSSID: String,
        wifiPass: String,
        sampleRateHz: UInt16,
        probeIP: String,
        transportMode: TransportMode,
        udpPort: UInt16,
        csiLLTF: Bool,
        csiHTLTF: Bool,
        csiSTBCHTLTF2: Bool,
        csiLTFMerge: Bool
    ) async throws {
        isCommandPending = true
        pendingCommandDescription = "Applying configuration to node NVS..."

        do {
            let dispatcher = self.commandDispatcher

            // 1. Set Rate
            _ = try await Task.detached {
                try await dispatcher.setRate(targetHz: sampleRateHz)
            }.value
            self.selectedRate = Int(sampleRateHz)

            // 2. Set Probe IP
            let cleanIP = probeIP.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetIP = cleanIP.isEmpty ? "0.0.0.0" : cleanIP
            _ = try await Task.detached {
                try await dispatcher.setTargetIP(ipString: targetIP)
            }.value
            self.activeGatewayIP = targetIP
            self.targetMode = (targetIP == "0.0.0.0") ? .autoGateway : .manual

            // 3. Set UDP Port
            _ = try await Task.detached {
                try await dispatcher.setUDPPort(port: udpPort)
            }.value

            // 4. Set CSI Filters
            _ = try await Task.detached {
                try await dispatcher.setCSIFilters(lltf: csiLLTF, htltf: csiHTLTF, stbc: csiSTBCHTLTF2, ltfMerge: csiLTFMerge)
            }.value

            // 5. Set Wi-Fi Credentials
            _ = try await Task.detached {
                try await dispatcher.setWifi(ssid: wifiSSID, pass: wifiPass)
            }.value

            // 6. Set Transport Mode (switch transport last)
            if transportMode != self.transportMode {
                _ = try await Task.detached {
                    try await dispatcher.setTransport(mode: transportMode)
                }.value
                self.transportManager.switchTransport(to: transportMode)
                self.transportMode = transportMode
                self.selectedTransport = transportMode
            }

            self.activeNVSConfig = DeviceNVSConfig(
                wifiSSID: wifiSSID,
                wifiPass: wifiPass,
                sampleRateHz: sampleRateHz,
                probeIP: targetIP,
                transportMode: transportMode,
                udpPort: udpPort,
                csiLLTF: csiLLTF,
                csiHTLTF: csiHTLTF,
                csiSTBCHTLTF2: csiSTBCHTLTF2,
                csiLTFMerge: csiLTFMerge
            )

            isCommandPending = false
            pendingCommandDescription = nil
            clearError()
            LogStore.shared.log(.app, level: .info, message: "Applied and persisted configuration to node NVS successfully")
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    /// Erases node NVS configuration and triggers node reboot.
    public func factoryResetNVS() async throws {
        isCommandPending = true
        pendingCommandDescription = "Performing factory reset..."

        do {
            let dispatcher = self.commandDispatcher
            let ack = try await Task.detached {
                try await dispatcher.factoryReset()
            }.value

            transportManager.resetMetrics()
            resetPublishedMetrics()
            activeNVSConfig = DeviceNVSConfig()
            isCommandPending = false
            pendingCommandDescription = nil
            lastAck = ack
            clearError()
            LogStore.shared.log(.app, level: .info, message: "Factory reset complete: node rebooting with default configuration")
        } catch {
            isCommandPending = false
            pendingCommandDescription = nil
            setErrorMessage(error.localizedDescription)
            throw error
        }
    }

    /// One-click idf.py build and flash runner.
    public func buildAndFlashFirmware() async -> Bool {
        guard !isFlasherRunning else { return false }
        isFlasherRunning = true

        let port = connectedPort ?? SerialTransport.discoverPort() ?? "/dev/cu.usbmodem11401"
        LogStore.shared.log(.app, level: .info, message: "Releasing serial port prior to flash: \(port)")
        disconnect()

        let success = await FirmwareFlasher.shared.buildAndFlash(port: port)

        if success {
            LogStore.shared.log(.app, level: .info, message: "Flash succeeded! Reconnecting serial port \(port)...")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            connectSerial(portPath: port)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            _ = try? await fetchNVSConfig()
        } else {
            LogStore.shared.log(.app, level: .error, message: "Build & Flash failed. Inspect Live Logs for details.")
        }

        isFlasherRunning = false
        return success
    }

    // MARK: - Connection Management

    public func connectSerial(portPath: String? = nil) {
        let path = portPath ?? SerialTransport.discoverPort() ?? "/dev/cu.usbmodem11401"
        do {
            print("[DashboardViewModel] Connecting serial transport to \(path)...")
            transportManager.resetMetrics()
            resetPublishedMetrics()
            try transportManager.serialTransport.open(port: path)
            isConnected = true
            connectedPort = transportManager.serialTransport.portPath
            clearError()
            print("[DashboardViewModel] Serial connected successfully to \(path)")
            LogStore.shared.log(.app, level: .info, message: "Serial connected successfully to \(path)")
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                _ = try? await self?.fetchNVSConfig()
            }
        } catch {
            let desc = "Serial connect failed on \(path): \(error.localizedDescription)"
            print("[DashboardViewModel] \(desc)")
            setErrorMessage(desc)
            isConnected = false
            connectedPort = nil
        }
    }

    public func connectUDP(port: UInt16 = WireProtocolConstants.defaultUDPPort) {
        do {
            print("[DashboardViewModel] Starting UDP transport on port \(port)...")
            transportManager.resetMetrics()
            resetPublishedMetrics()
            try transportManager.udpTransport.start(port: port)
            isConnected = true
            clearError()
        } catch {
            let desc = "UDP connect failed: \(error.localizedDescription)"
            print("[DashboardViewModel] \(desc)")
            setErrorMessage(desc)
        }
    }

    public func disconnect() {
        print("[DashboardViewModel] Disconnecting all transports...")
        transportManager.serialTransport.close()
        transportManager.udpTransport.stop()
        transportManager.resetMetrics()
        resetPublishedMetrics()
        isConnected = false
        connectedPort = nil
    }

    public func togglePause() {
        isPaused.toggle()
    }
}

// MARK: - TransportDelegate Implementation

extension DashboardViewModel: TransportDelegate {
    nonisolated public func transportManager(_ manager: TransportManager, didReceiveCSIFrame frame: CSIRawFrame) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleCSIFrame(frame)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.handleCSIFrame(frame)
            }
        }
    }

    nonisolated public func transportManager(_ manager: TransportManager, didReceiveNodeStatus status: NodeStatusTelemetry) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleNodeStatus(status)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.handleNodeStatus(status)
            }
        }
    }

    nonisolated public func transportManager(_ manager: TransportManager, didReceiveCommandAck ack: CommandAck) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleCommandAck(ack)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.handleCommandAck(ack)
            }
        }
    }

    nonisolated public func transportManager(_ manager: TransportManager, didEncounterError error: Error) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleError(error)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.handleError(error)
            }
        }
    }
}
