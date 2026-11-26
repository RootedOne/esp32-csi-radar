//
//  verify_serial_live.swift
//  CSIRadar Live Hardware Verification Test
//
//  Directly tests SerialTransport, TransportManager, and CommandDispatcher against live ESP32-C6.
//

import Foundation
import CSIRadar

@main
struct LiveVerifier {
    static func main() async {
        print("=================================================================")
        print("   ESP32-C6 LIVE HARDWARE SERIAL VERIFICATION (5-SECOND RUN)")
        print("=================================================================")

        let transportManager = TransportManager(initialMode: .usb)
        let dispatcher = CommandDispatcher(transportManager: transportManager)

        var nodeStatusCount = 0
        var csiFrameCount = 0
        var logCount = 0
        var commandAck: CommandAck? = nil
        var lastStatus: NodeStatusTelemetry? = nil
        var nvsConfig: DeviceNVSConfig? = nil

        transportManager.onLogMsg = { entry in
            logCount += 1
            print(">>> [FIRMWARE LOG #\(logCount)] [\(entry.level.title)] (uptime \(entry.uptimeMs) ms) \(entry.message)")
        }

        transportManager.onNodeStatus = { status in
            nodeStatusCount += 1
            lastStatus = status
            print(">>> [NODE_STATUS #\(nodeStatusCount)] RSSI: \(status.wifiRssi) dBm | Actual Hz: \(status.actualHz) | Heap: \(status.heapFree) B | Uptime: \(status.uptimeMs) ms | Gateway: \(status.activeGatewayIP)")
        }

        transportManager.onCSIFrame = { frame in
            csiFrameCount += 1
            if csiFrameCount % 10 == 0 || csiFrameCount == 1 {
                print(">>> [CSI_DATA #\(csiFrameCount)] Seq: \(frame.sequenceNumber) | Subcarriers: \(frame.subcarriers.count) | RSSI: \(frame.rssi) dBm")
            }
        }

        transportManager.onCommandAck = { ack in
            print(">>> [TRANSPORT COMMAND_ACK] Seq: \(ack.sequenceNumber), Status: \(ack.statusCode) (raw: \(ack.statusCode.rawValue))")
        }

        let port = SerialTransport.discoverPort()
        print("[LiveVerifier] Discovered serial port: \(port ?? "NONE")")

        guard let targetPort = port else {
            print("FAILED: No ESP32-C6 serial port discovered!")
            exit(1)
        }

        do {
            print("[LiveVerifier] Opening SerialTransport on \(targetPort)...")
            try transportManager.serialTransport.open(port: targetPort)
            print("[LiveVerifier] SerialTransport successfully opened!")
        } catch {
            print("FAILED to open serial port \(targetPort): \(error)")
            exit(1)
        }

        // Wait 0.5s for initial stale buffer to drain
        try? await Task.sleep(nanoseconds: 500_000_000)
        nodeStatusCount = 0
        csiFrameCount = 0

        print("\n[LiveVerifier] 1. Dispatching PING_STATUS (0x04) command to ESP32-C6...")
        do {
            let ack = try await dispatcher.requestNodeStatus()
            commandAck = ack
            print("[LiveVerifier] SUCCESS! Received ACK for PING_STATUS:")
            print("   Sequence Number : \(ack.sequenceNumber)")
            print("   Status Code     : \(ack.statusCode) (Success: \(ack.isSuccess))")
            print("   Payload Length  : \(ack.responsePayload.count) bytes\n")
        } catch {
            print("[LiveVerifier] ERROR dispatching PING_STATUS: \(error)")
        }

        print("[LiveVerifier] 2. Dispatching SET_TRANSPORT (0x02) -> .both to ESP32-C6...")
        var transportAckBoth: CommandAck? = nil
        do {
            let ack = try await dispatcher.setTransport(mode: .both)
            transportAckBoth = ack
            print("[LiveVerifier] SUCCESS! Received ACK for SET_TRANSPORT (.both):")
            print("   Sequence Number : \(ack.sequenceNumber)")
            print("   Status Code     : \(ack.statusCode) (Success: \(ack.isSuccess))\n")
        } catch {
            print("[LiveVerifier] ERROR dispatching SET_TRANSPORT (.both): \(error)")
        }

        print("[LiveVerifier] 3. Dispatching SET_TRANSPORT (0x02) -> .usb to ESP32-C6...")
        var transportAckUsb: CommandAck? = nil
        do {
            let ack = try await dispatcher.setTransport(mode: .usb)
            transportAckUsb = ack
            print("[LiveVerifier] SUCCESS! Received ACK for SET_TRANSPORT (.usb):")
            print("   Sequence Number : \(ack.sequenceNumber)")
            print("   Status Code     : \(ack.statusCode) (Success: \(ack.isSuccess))\n")
        } catch {
            print("[LiveVerifier] ERROR dispatching SET_TRANSPORT (.usb): \(error)")
        }

        print("[LiveVerifier] 4. Dispatching SET_RATE (0x01) -> 20 Hz to ESP32-C6...")
        var rateAck: CommandAck? = nil
        do {
            let ack = try await dispatcher.setRate(targetHz: 20)
            rateAck = ack
            print("[LiveVerifier] SUCCESS! Received ACK for SET_RATE (20 Hz):")
            print("   Sequence Number : \(ack.sequenceNumber)")
            print("   Status Code     : \(ack.statusCode) (Success: \(ack.isSuccess))\n")
        } catch {
            print("[LiveVerifier] ERROR dispatching SET_RATE: \(error)")
        }

        print("[LiveVerifier] 5. Dispatching GET_CONFIG (0x09) to retrieve active NVS configuration...")
        var configAck: CommandAck? = nil
        do {
            let ack = try await dispatcher.getConfig()
            configAck = ack
            print("[LiveVerifier] SUCCESS! Received ACK for GET_CONFIG:")
            print("   Sequence Number : \(ack.sequenceNumber)")
            print("   Status Code     : \(ack.statusCode) (Success: \(ack.isSuccess))")
            print("   Payload Length  : \(ack.responsePayload.count) bytes")
            if let cfg = DeviceNVSConfig.parseFromPayload(ack.responsePayload) {
                nvsConfig = cfg
                print("   [NVS Config Decoded]")
                print("     Wi-Fi SSID    : '\(cfg.wifiSSID)'")
                print("     Sample Rate   : \(cfg.sampleRateHz) Hz")
                print("     Probe IP      : \(cfg.probeIP)")
                print("     Transport     : \(cfg.transportMode)")
                print("     UDP Port      : \(cfg.udpPort)")
                print("     CSI Filters   : LLTF=\(cfg.csiLLTF), HTLTF=\(cfg.csiHTLTF), STBC=\(cfg.csiSTBCHTLTF2), MERGE=\(cfg.csiLTFMerge)\n")
            } else {
                print("   WARNING: Failed to parse DeviceNVSConfig from \(ack.responsePayload.count) byte payload\n")
            }
        } catch {
            print("[LiveVerifier] ERROR dispatching GET_CONFIG: \(error)")
        }

        print("[LiveVerifier] 6. Starting strictly 5.0-second live test @ 20 Hz over USB-Serial-JTAG...")
        let statsBefore20 = transportManager.serialTransport.stats
        let start20 = CFAbsoluteTimeGetCurrent()
        var count20 = 0

        let handler20: (CSIRawFrame) -> Void = { _ in count20 += 1 }
        transportManager.onCSIFrame = handler20

        try? await Task.sleep(nanoseconds: 5_000_000_000)
        let elapsed20 = CFAbsoluteTimeGetCurrent() - start20
        let statsAfter20 = transportManager.serialTransport.stats

        let frames20 = statsAfter20.frames - statsBefore20.frames
        let seqGaps20 = statsAfter20.sequenceGaps - statsBefore20.sequenceGaps
        let totalExpected20 = frames20 + seqGaps20
        let lossPct20 = totalExpected20 > 0 ? (Double(seqGaps20) / Double(totalExpected20) * 100.0) : 0.0
        let effectiveHz20 = Double(count20) / elapsed20
        print("   [20 Hz Result] Decoded: \(count20) frames in \(String(format: "%.2f", elapsed20)) s | Effective: \(String(format: "%.1f", effectiveHz20)) Hz | Loss: \(String(format: "%.2f%%", lossPct20))\n")

        print("[LiveVerifier] 7. Dispatching SET_RATE (0x01) -> 50 Hz to ESP32-C6...")
        var rateAck50: CommandAck? = nil
        do {
            let ack = try await dispatcher.setRate(targetHz: 50)
            rateAck50 = ack
            print("[LiveVerifier] SUCCESS! Received ACK for SET_RATE (50 Hz):")
            print("   Sequence Number : \(ack.sequenceNumber)")
            print("   Status Code     : \(ack.statusCode) (Success: \(ack.isSuccess))\n")
        } catch {
            print("[LiveVerifier] ERROR dispatching SET_RATE (50 Hz): \(error)")
        }

        // Wait 0.3s for 50 Hz cadence to stabilize
        try? await Task.sleep(nanoseconds: 300_000_000)

        print("[LiveVerifier] 8. Starting strictly 5.0-second live test @ 50 Hz over USB-Serial-JTAG...")
        let statsBefore50 = transportManager.serialTransport.stats
        let start50 = CFAbsoluteTimeGetCurrent()
        var count50 = 0

        let handler50: (CSIRawFrame) -> Void = { _ in count50 += 1 }
        transportManager.onCSIFrame = handler50

        try? await Task.sleep(nanoseconds: 5_000_000_000)
        let elapsed50 = CFAbsoluteTimeGetCurrent() - start50
        let statsAfter50 = transportManager.serialTransport.stats

        let frames50 = statsAfter50.frames - statsBefore50.frames
        let seqGaps50 = statsAfter50.sequenceGaps - statsBefore50.sequenceGaps
        let totalExpected50 = frames50 + seqGaps50
        let lossPct50 = totalExpected50 > 0 ? (Double(seqGaps50) / Double(totalExpected50) * 100.0) : 0.0
        let effectiveHz50 = Double(count50) / elapsed50
        print("   [50 Hz Result] Decoded: \(count50) frames in \(String(format: "%.2f", elapsed50)) s | Effective: \(String(format: "%.1f", effectiveHz50)) Hz | Loss: \(String(format: "%.2f%%", lossPct50))\n")

        // Restore rate to 20 Hz
        _ = try? await dispatcher.setRate(targetHz: 20)

        transportManager.serialTransport.close()
        print("[LiveVerifier] SerialTransport closed.")

        let totalCrcErrors = statsAfter50.crcFailures
        let totalCobsErrors = statsAfter50.cobsErrors

        print("\n=================================================================")
        print("                    VERIFICATION SUMMARY")
        print("=================================================================")
        print("Device Port                  : \(targetPort)")
        print("20 Hz Benchmark Effective    : \(String(format: "%.1f", effectiveHz20)) Hz (\(count20) frames, Loss: \(String(format: "%.2f%%", lossPct20)))")
        print("50 Hz Benchmark Effective    : \(String(format: "%.1f", effectiveHz50)) Hz (\(count50) frames, Loss: \(String(format: "%.2f%%", lossPct50)))")
        print("CRC-16 Failures              : \(totalCrcErrors) (Corrupted frames)")
        print("COBS Decoding Errors         : \(totalCobsErrors)")
        print("Total NODE_STATUS decoded    : \(nodeStatusCount)")
        print("PING_STATUS ACK Received     : \(commandAck != nil ? "YES (Status: \(commandAck!.statusCode))" : "NO")")
        print("SET_TRANSPORT (.both) ACK    : \(transportAckBoth != nil ? "YES (Status: \(transportAckBoth!.statusCode))" : "NO")")
        print("SET_TRANSPORT (.usb) ACK     : \(transportAckUsb != nil ? "YES (Status: \(transportAckUsb!.statusCode))" : "NO")")
        print("SET_RATE (20 Hz) ACK         : \(rateAck != nil ? "YES (Status: \(rateAck!.statusCode))" : "NO")")
        print("SET_RATE (50 Hz) ACK         : \(rateAck50 != nil ? "YES (Status: \(rateAck50!.statusCode))" : "NO")")
        print("GET_CONFIG ACK Received      : \(configAck != nil ? "YES (Status: \(configAck!.statusCode), Payload: \(configAck!.responsePayload.count)B)" : "NO")")
        print("Binary LOG_MSG packets       : \(logCount)")
        if let cfg = nvsConfig {
            print("Active NVS Config            : SSID='\(cfg.wifiSSID)', Rate=\(cfg.sampleRateHz)Hz, Mode=\(cfg.transportMode), Port=\(cfg.udpPort)")
        }
        if let status = lastStatus {
            print("Latest Node Uptime           : \(status.uptimeMs) ms")
            print("Latest Heap Free             : \(status.heapFree) bytes")
            print("Latest RSSI                  : \(status.wifiRssi) dBm")
            print("Latest Gateway IP            : \(status.activeGatewayIP)")
        }
        print("=================================================================")

        let allCommandsAcked = (commandAck?.isSuccess == true) &&
                              (transportAckBoth?.isSuccess == true) &&
                              (transportAckUsb?.isSuccess == true) &&
                              (rateAck?.isSuccess == true) &&
                              (rateAck50?.isSuccess == true) &&
                              (configAck?.isSuccess == true) &&
                              (nvsConfig != nil)

        let rate20Passed = effectiveHz20 >= 18.0 && lossPct20 < 1.0
        let rate50Passed = effectiveHz50 >= 45.0 && lossPct50 < 1.0

        if nodeStatusCount > 0 && allCommandsAcked && rate20Passed && rate50Passed && totalCrcErrors == 0 {
            print(">>> LIVE HARDWARE VERIFICATION PASSED (20 Hz & 50 Hz TRACKING, LOSS < 1.0%, 100% GREEN) <<<")
            exit(0)
        } else {
            print(">>> LIVE HARDWARE VERIFICATION FAILED (20Hz: \(String(format: "%.1f", effectiveHz20)) Hz, 50Hz: \(String(format: "%.1f", effectiveHz50)) Hz) <<<")
            exit(1)
        }
    }
}
