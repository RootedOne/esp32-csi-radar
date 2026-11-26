//
//  CSIRadarApp.swift
//  CSIRadarApp
//
//  Master Application Entry Point
//  Conforms strictly to TASK-06 specifications.
//

import SwiftUI
import AppKit
import CSIRadar

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

@main
struct CSIRadarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = DashboardViewModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup {
            DashboardView(viewModel: viewModel)
                .frame(minWidth: 1000, minHeight: 500)
                .onAppear {
                    // Start throttled updates if not already active
                    viewModel.radarSweepViewModel.startThrottledUpdates()
                    // Auto-connect to detected USB serial device if available
                    if let port = SerialTransport.discoverPort() {
                        print("[CSIRadarApp] Auto-connecting to discovered hardware on \(port)...")
                        viewModel.connectSerial(portPath: port)
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        // Resume display ticks if paused by backgrounding
                        viewModel.radarSweepViewModel.startThrottledUpdates()
                    case .inactive, .background:
                        // Conserve power when minimized / backgrounded
                        break
                    @unknown default:
                        break
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 740)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About ESP32-C6 CSI Radar System") {
                    NSApplication.shared.orderFrontStandardAboutPanel(
                        options: [
                            NSApplication.AboutPanelOptionKey.applicationName: "ESP32-C6 CSI Room Presence & Radar System",
                            NSApplication.AboutPanelOptionKey.version: "1.0.0",
                        ]
                    )
                }
            }
        }
    }
}
