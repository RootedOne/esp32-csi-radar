import Foundation
import CSIRadar

@main
struct TestAuto {
    static func main() async {
        let tm = TransportManager(initialMode: .usb)
        let disp = CommandDispatcher(transportManager: tm)
        guard let p = SerialTransport.discoverPort() else { return }
        try! tm.serialTransport.open(port: p)
        try? await Task.sleep(nanoseconds: 300_000_000)
        
        print("Setting Target IP to 0.0.0.0 (Auto-Gateway)...")
        let ackIP = try! await disp.setTargetIP(ipString: "0.0.0.0")
        print("Set Target IP Ack: \(ackIP.statusCode)")
        
        print("Setting Rate to 20 Hz...")
        let ackRate = try! await disp.setRate(targetHz: 20)
        print("Set Rate Ack: \(ackRate.statusCode)")
        
        var count = 0
        tm.onCSIFrame = { _ in count += 1 }
        
        let start = CFAbsoluteTimeGetCurrent()
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        
        print("Decoded \(count) CSI frames in \(elapsed) s => Effective: \(Double(count) / elapsed) Hz")
        
        print("\nSetting Rate to 50 Hz...")
        _ = try! await disp.setRate(targetHz: 50)
        count = 0
        let start50 = CFAbsoluteTimeGetCurrent()
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let elapsed50 = CFAbsoluteTimeGetCurrent() - start50
        print("Decoded \(count) CSI frames in \(elapsed50) s => Effective: \(Double(count) / elapsed50) Hz")
        
        _ = try? await disp.setRate(targetHz: 20)
        tm.serialTransport.close()
    }
}
