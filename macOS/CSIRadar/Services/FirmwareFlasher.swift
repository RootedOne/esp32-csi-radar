//
//  FirmwareFlasher.swift
//  CSIRadar
//
//  One-Click ESP-IDF Build & Flash Process Runner
//  Executes idf.py build & flash asynchronously with live LogStore streaming.
//

import Foundation

@MainActor
public final class FirmwareFlasher: ObservableObject {
    public static let shared = FirmwareFlasher()

    @Published public private(set) var isFlashing: Bool = false
    @Published public private(set) var flashProgress: Double = 0.0
    @Published public private(set) var statusMessage: String = "Ready"
    @Published public private(set) var lastExitCode: Int32? = nil
    @Published public var idfExportPath: String

    private var activeProcess: Process?

    public init() {
        let userHome = FileManager.default.homeDirectoryForCurrentUser.path
        let envIDF = ProcessInfo.processInfo.environment["IDF_PATH"]
        let candidateExportPaths = [
            envIDF.map { "\($0)/export.sh" },
            "\(userHome)/esp/esp-idf/export.sh",
            "/opt/esp/idf/export.sh"
        ].compactMap { $0 }

        self.idfExportPath = candidateExportPaths.first {
            FileManager.default.fileExists(atPath: $0)
        } ?? "\(userHome)/esp/esp-idf/export.sh"
    }

    public func buildAndFlash(
        port: String,
        firmwareDir: String? = nil,
        onProgress: ((String) -> Void)? = nil
    ) async -> Bool {
        guard !isFlashing else { return false }

        isFlashing = true
        flashProgress = 0.05
        statusMessage = "Starting idf.py build & flash..."
        lastExitCode = nil

        let targetFirmwareDir: String
        if let explicitDir = firmwareDir {
            targetFirmwareDir = explicitDir
        } else {
            targetFirmwareDir = Self.locateFirmwareDirectory()
        }

        LogStore.shared.log(.flasher, level: .info, message: "Target Port: \(port)")
        LogStore.shared.log(.flasher, level: .info, message: "Firmware Directory: \(targetFirmwareDir)")
        LogStore.shared.log(.flasher, level: .info, message: "ESP-IDF Export Script: \(idfExportPath)")

        let script = "source '\(idfExportPath)' >/dev/null 2>&1 && cd '\(targetFirmwareDir)' && idf.py build && idf.py -p '\(port)' flash"

        let success = await runProcess(script: script, onProgress: onProgress)

        isFlashing = false
        flashProgress = success ? 1.0 : 0.0
        statusMessage = success ? "Build & Flash Succeeded!" : "Build & Flash Failed (code: \(lastExitCode ?? -1))"

        return success
    }

    private func runProcess(
        script: String,
        onProgress: ((String) -> Void)?
    ) async -> Bool {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-lc", script]

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe

                let outHandle = pipe.fileHandleForReading

                outHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    if let text = String(data: data, encoding: .utf8) {
                        let lines = text.components(separatedBy: .newlines)
                        for line in lines {
                            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { continue }
                            Task { @MainActor in
                                LogStore.shared.log(.flasher, level: .info, message: trimmed)
                                onProgress?(trimmed)
                                self?.parseLineForProgress(trimmed)
                            }
                        }
                    }
                }

                do {
                    try process.run()
                    process.waitUntilExit()
                    outHandle.readabilityHandler = nil

                    let exitCode = process.terminationStatus
                    Task { @MainActor in
                        self?.lastExitCode = exitCode
                        if exitCode == 0 {
                            LogStore.shared.log(.flasher, level: .info, message: "Process completed successfully (exit code 0)")
                            continuation.resume(returning: true)
                        } else {
                            LogStore.shared.log(.flasher, level: .error, message: "Process failed with exit code \(exitCode)")
                            continuation.resume(returning: false)
                        }
                    }
                } catch {
                    outHandle.readabilityHandler = nil
                    Task { @MainActor in
                        LogStore.shared.log(.flasher, level: .error, message: "Failed to launch process: \(error.localizedDescription)")
                        continuation.resume(returning: false)
                    }
                }
            }
        }
    }

    private func parseLineForProgress(_ line: String) {
        if line.contains("Building") || line.contains("ninja all") {
            flashProgress = 0.25
            statusMessage = "Compiling firmware..."
        } else if line.contains("Linking") || line.contains("Creating esp32c6 image") {
            flashProgress = 0.50
            statusMessage = "Linking binary..."
        } else if line.contains("Connecting") || line.contains("Chip is ESP32-C6") {
            flashProgress = 0.65
            statusMessage = "Connecting to ESP32-C6 bootloader..."
        } else if line.contains("Writing at") || line.contains("Erasing") {
            flashProgress = 0.85
            statusMessage = "Writing flash..."
        } else if line.contains("Hash of data verified") || line.contains("Leaving...") {
            flashProgress = 0.95
            statusMessage = "Verifying flash..."
        }
    }

    /// Resolves the firmware project directory relative to cwd, source tree, or app bundle.
    private static func locateFirmwareDirectory() -> String {
        let fm = FileManager.default
        let currentDir = fm.currentDirectoryPath
        let seedURLs = [
            URL(fileURLWithPath: currentDir, isDirectory: true),
            Bundle.main.bundleURL,
            URL(fileURLWithPath: #filePath, isDirectory: false).deletingLastPathComponent()
        ]

        for seed in seedURLs {
            var dir = seed
            for _ in 0..<8 {
                let candidate = dir.appendingPathComponent("firmware", isDirectory: true)
                let cmakePath = candidate.appendingPathComponent("CMakeLists.txt").path
                if fm.fileExists(atPath: cmakePath) {
                    return candidate.path
                }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }

        return "\(currentDir)/firmware"
    }
}
