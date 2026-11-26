//
//  FirmwareDrawerView.swift
//  CSIRadar
//
//  Collapsible Firmware Configuration & Live Log Console Drawer
//

import SwiftUI

public struct FirmwareDrawerView: View {
    @ObservedObject public var viewModel: DashboardViewModel
    @ObservedObject public var logStore = LogStore.shared
    @ObservedObject public var flasher = FirmwareFlasher.shared

    public init(viewModel: DashboardViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Drawer Drag & Title Bar
            drawerHeader

            Divider()
                .background(RadarTheme.gridHighlight)

            // Drawer Content Tab Switcher
            if viewModel.drawerTab == 0 {
                configView
            } else {
                liveLogsView
            }
        }
        .background(RadarTheme.background.opacity(0.97))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(RadarTheme.beamCyan.opacity(0.4), lineWidth: 1)
        )
        .onAppear {
            viewModel.populateCredentialsOnInitialOpenIfNeeded()
        }
    }

    // MARK: - Header & Tab Switcher

    private var drawerHeader: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 11))
                    .foregroundColor(RadarTheme.beamCyan)
                Text("FIRMWARE CONFIGURATION & SYSTEM CONSOLE")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }

            Spacer()

            // Segmented Picker
            Picker("", selection: $viewModel.drawerTab) {
                Text("FIRMWARE CONFIG").tag(0)
                Text("LIVE LOGS (\(logStore.entries.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .frame(width: 280)

            Spacer()

            // Close Button
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    viewModel.isDrawerOpen = false
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(Color.gray)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RadarTheme.bezel)
    }

    // MARK: - Tab 0: Firmware Config

    private var configView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                // Section 1: Wi-Fi STA Credentials
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. WI-FI STATION CREDENTIALS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("SSID (MAX 32 CHARS)")
                                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.gray)
                            TextField("Wi-Fi SSID", text: $viewModel.draftWifiSSID)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("PASSWORD")
                                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color.gray)
                                Spacer()
                                Button {
                                    viewModel.showDraftPassword.toggle()
                                } label: {
                                    Text(viewModel.showDraftPassword ? "HIDE" : "SHOW")
                                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                                        .foregroundColor(RadarTheme.beamCyan)
                                }
                                .buttonStyle(.plain)
                            }

                            if viewModel.showDraftPassword {
                                TextField("Password", text: $viewModel.draftWifiPass)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                            } else {
                                SecureField("Password", text: $viewModel.draftWifiPass)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                            }
                        }
                    }
                }

                Divider().background(RadarTheme.bezel)

                // Section 2: Rate, Probe IP & Transports
                VStack(alignment: .leading, spacing: 6) {
                    Text("2. CSI SAMPLING, PROBE TARGET & TRANSPORTS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)

                    HStack(spacing: 12) {
                        // Rate
                        VStack(alignment: .leading, spacing: 3) {
                            Text("SAMPLING RATE: \(Int(viewModel.draftSampleRateHz)) Hz")
                                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.gray)
                            Slider(value: $viewModel.draftSampleRateHz, in: 1...100, step: 1)
                                .tint(RadarTheme.phosphorGreen)
                        }

                        // Target IP
                        VStack(alignment: .leading, spacing: 3) {
                            Text("PROBE IP (0.0.0.0 = AUTO DHCP)")
                                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.gray)
                            TextField("0.0.0.0", text: $viewModel.draftProbeIP)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                        }

                        // Transport Mode
                        VStack(alignment: .leading, spacing: 3) {
                            Text("TRANSPORT MODE")
                                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.gray)
                            Picker("", selection: $viewModel.draftTransportMode) {
                                Text("USB").tag(TransportMode.usb)
                                Text("UDP").tag(TransportMode.udp)
                                Text("BOTH").tag(TransportMode.both)
                            }
                            .pickerStyle(.segmented)
                        }

                        // UDP Port
                        VStack(alignment: .leading, spacing: 3) {
                            Text("UDP PORT")
                                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.gray)
                            TextField("5555", text: $viewModel.draftUDPPort)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 80)
                        }
                    }
                }

                Divider().background(RadarTheme.bezel)

                // Section 3: 802.11 CSI Hardware Filters
                VStack(alignment: .leading, spacing: 6) {
                    Text("3. 802.11 CSI BASEBAND EXTRACTION FILTERS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)

                    HStack(spacing: 20) {
                        Toggle("L-LTF (Legacy)", isOn: $viewModel.draftCsiLLTF)
                        Toggle("HT-LTF (802.11n)", isOn: $viewModel.draftCsiHTLTF)
                        Toggle("STBC HT-LTF2", isOn: $viewModel.draftCsiSTBCHTLTF2)
                        Toggle("LTF Merge (Clean 128B)", isOn: $viewModel.draftCsiLTFMerge)
                    }
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .toggleStyle(.checkbox)
                }

                Divider().background(RadarTheme.bezel)

                // Section 4: Actions & Flasher
                VStack(alignment: .leading, spacing: 8) {
                    Text("4. NODE ACTIONS & ONE-CLICK ESP-IDF FLASHER")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)

                    HStack(spacing: 10) {
                        // Apply Button
                        Button {
                            Task {
                                let portU16 = UInt16(viewModel.draftUDPPort) ?? 5555
                                try? await viewModel.applyNVSConfig(
                                    wifiSSID: viewModel.draftWifiSSID,
                                    wifiPass: viewModel.draftWifiPass,
                                    sampleRateHz: UInt16(viewModel.draftSampleRateHz),
                                    probeIP: viewModel.draftProbeIP,
                                    transportMode: viewModel.draftTransportMode,
                                    udpPort: portU16,
                                    csiLLTF: viewModel.draftCsiLLTF,
                                    csiHTLTF: viewModel.draftCsiHTLTF,
                                    csiSTBCHTLTF2: viewModel.draftCsiSTBCHTLTF2,
                                    csiLTFMerge: viewModel.draftCsiLTFMerge
                                )
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("APPLY TO NVS (LIVE)")
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RadarTheme.phosphorGreen)
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isCommandPending)

                        // Read from Node Button
                        Button {
                            Task {
                                _ = try? await viewModel.fetchNVSConfig(populateDraftCredentials: true)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                Text("READ FROM NODE")
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RadarTheme.bezel)
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        // Reboot Node Button
                        Button {
                            Task {
                                try? await viewModel.dispatchReboot()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "power")
                                Text("REBOOT NODE")
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.18))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        // Factory Reset Button
                        Button {
                            viewModel.showFactoryResetAlert = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "trash.fill")
                                Text("FACTORY RESET")
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.18))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .alert("Factory Reset Confirmation", isPresented: $viewModel.showFactoryResetAlert) {
                            Button("Cancel", role: .cancel) {}
                            Button("Erase NVS & Reboot", role: .destructive) {
                                Task {
                                    try? await viewModel.factoryResetNVS()
                                }
                            }
                        } message: {
                            Text("Are you sure you want to erase all persistent settings from ESP32-C6 NVS? The device will restore compile-time defaults and reboot.")
                        }

                        Spacer()

                        // One-Click idf.py Build & Flash Button
                        Button {
                            Task {
                                _ = await viewModel.buildAndFlashFirmware()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if viewModel.isFlasherRunning {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "bolt.fill")
                                }
                                Text(viewModel.isFlasherRunning ? "FLASHING..." : "BUILD & FLASH (idf.py)")
                            }
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(viewModel.isFlasherRunning ? Color.gray : Color.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(viewModel.isFlasherRunning ? Color.gray.opacity(0.3) : RadarTheme.beamCyan)
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isFlasherRunning)
                    }

                    // Flasher Progress Status
                    if viewModel.isFlasherRunning || flasher.flashProgress > 0 {
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: flasher.flashProgress, total: 1.0)
                                .tint(RadarTheme.beamCyan)
                            Text(flasher.statusMessage)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(RadarTheme.beamCyan)
                        }
                    }
                }
            }
            .padding(14)
            .padding(.bottom, 24)
        }
        .frame(height: 320)
    }

    // MARK: - Tab 1: Live Logs

    private var liveLogsView: some View {
        VStack(spacing: 0) {
            // Log Toolbar
            HStack(spacing: 10) {
                // Source Filter
                Picker("SOURCE", selection: $logStore.filterSource) {
                    ForEach(LogSourceFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .frame(width: 130)

                // Level Filter
                Picker("LEVEL", selection: $logStore.filterLevel) {
                    ForEach(LogLevelFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .frame(width: 120)

                // Search
                TextField("Search logs...", text: $logStore.searchText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10, design: .monospaced))

                // Auto-Scroll Toggle
                Toggle("Auto-scroll", isOn: $logStore.isAutoScrollEnabled)
                    .font(.system(size: 9, design: .monospaced))
                    .toggleStyle(.checkbox)

                // Clear Button
                Button {
                    logStore.clear()
                } label: {
                    Text("CLEAR")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RadarTheme.bezel)
                        .cornerRadius(3)
                }
                .buttonStyle(.plain)

                // Export Button
                Button {
                    logStore.promptExportLogs()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                        Text("EXPORT")
                    }
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(RadarTheme.beamCyan)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RadarTheme.bezel)
                    .cornerRadius(3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(RadarTheme.bezel.opacity(0.8))

            Divider().background(RadarTheme.gridHighlight)

            // Log Console Stream
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(logStore.filteredEntries) { entry in
                            logRow(entry)
                                .id(entry.id)
                        }
                    }
                    .padding(8)
                }
                .background(Color.black.opacity(0.85))
                .onChange(of: logStore.entries.count) { _, _ in
                    if logStore.isAutoScrollEnabled, let last = logStore.filteredEntries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .frame(height: 280)
    }

    private func logRow(_ entry: DeviceLogEntry) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(entry.timestamp, style: .time)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(Color.gray)
                .frame(width: 55, alignment: .leading)

            // Source Badge
            Text("[\(entry.source.rawValue)]")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(sourceColor(entry.source))
                .frame(width: 65, alignment: .leading)

            // Level Badge
            Text(entry.level.title)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(levelColor(entry.level))
                .frame(width: 35, alignment: .leading)

            // Log Message
            Text(entry.message)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(levelColor(entry.level).opacity(0.95))
                .textSelection(.enabled)

            Spacer()
        }
    }

    private func sourceColor(_ source: LogSource) -> Color {
        switch source {
        case .esp32: return RadarTheme.beamCyan
        case .app: return RadarTheme.phosphorGreen
        case .flasher: return Color.yellow
        }
    }

    private func levelColor(_ level: LogLevel) -> Color {
        switch level {
        case .error: return Color.red
        case .warn: return Color.orange
        case .info: return Color.white
        case .debug: return Color.gray
        }
    }
}
