import Foundation
import UIKit
import SwiftUI
import MachO

@_cdecl("RomeoFFHXAutoEntry")
public func RomeoFFHXAutoEntry() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        RomeoFFHXBridge.shared.bootstrap()
    }
}

private let _romeoFFHXConstructor: Void = {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        RomeoFFHXBridge.shared.bootstrap()
    }
}()

final class RomeoAntiCheat {
    static let shared = RomeoAntiCheat()
    private var timer: Timer?
    private var lastMach: UInt64 = mach_absolute_time()
    private var lastUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private let maxDrift: Double = 1.35
    private let badLibs = ["frida", "cycript", "substrate", "substitute", "ellekit", "cydia", "tweak", "flex", "hook"]
    private let jbPaths = ["/Applications/Cydia.app", "/Library/MobileSubstrate/MobileSubstrate.dylib", "/bin/bash", "/usr/sbin/sshd", "/etc/apt"]

    private init() {}

    func start(onTrip: @escaping (String) -> Void) {
        stop()
        lastMach = mach_absolute_time()
        lastUptime = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self = self, let code = self.scan() else { return }
            self.stop()
            onTrip(code)
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func scan() -> String? {
        if traced() { return "ROMEO_AC_DEBUGGER" }
        if badImage() { return "ROMEO_AC_DYLIB" }
        if jbFound() { return "ROMEO_AC_JAILBREAK" }
        if speedDrift() { return "ROMEO_AC_SPEED" }
        return nil
    }

    func collectTelemetry() -> [String: Any] {
        var loadedBad: [String] = []
        let n = _dyld_image_count()
        for i in 0..<n {
            if let p = _dyld_get_image_name(i) {
                let s = String(cString: p).lowercased()
                if badLibs.contains(where: { s.contains($0) }) { loadedBad.append(s) }
            }
        }
        return [
            "debugger": traced(),
            "dylibs": loadedBad,
            "jailbroken": jbFound(),
            "drift": currentDriftRatio()
        ]
    }

    private func traced() -> Bool {
        var info = kinfo_proc()
        var sz = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &sz, nil, 0) == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    private func badImage() -> Bool {
        let n = _dyld_image_count()
        for i in 0..<n {
            guard let p = _dyld_get_image_name(i) else { continue }
            let s = String(cString: p).lowercased()
            if badLibs.contains(where: { s.contains($0) }) { return true }
        }
        return false
    }

    private func jbFound() -> Bool {
        let fm = FileManager.default
        if jbPaths.contains(where: { fm.fileExists(atPath: $0) }) { return true }
        let probe = "/private/romeo_\(UUID().uuidString).tmp"
        do {
            try "1".write(toFile: probe, atomically: true, encoding: .utf8)
            try fm.removeItem(atPath: probe)
            return true
        } catch {
            return false
        }
    }

    private func currentDriftRatio() -> Double {
        let mNow = mach_absolute_time()
        let uNow = ProcessInfo.processInfo.systemUptime
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let dm = (Double(mNow &- lastMach) * Double(tb.numer)) / Double(tb.denom) / 1e9
        let du = uNow - lastUptime
        lastMach = mNow
        lastUptime = uNow
        guard du > 0.1 else { return 1.0 }
        return dm / du
    }

    private func speedDrift() -> Bool {
        return currentDriftRatio() > maxDrift
    }
}

final class RomeoPanelState: ObservableObject {
    @Published var licenseKey = ""
    @Published var authorized = false
    @Published var status = "Ready"
    @Published var acState = "Idle"
    @Published var esp = false
    @Published var aim = false
    @Published var noRecoil = false
    @Published var fov: Double = 90

    private let endpoint = URL(string: "https://romeoffhx.xyz/api/verify")!

    private var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? "ios-unknown"
    }

    func verify() {
        let k = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.count >= 6 else {
            authorized = false
            status = "Invalid key"
            return
        }
        status = "Checking..."
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "key": k,
            "hwid": deviceId,
            "telemetry": RomeoAntiCheat.shared.collectTelemetry()
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            DispatchQueue.main.async {
                guard let self = self, err == nil, let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self?.authorized = false
                    self?.status = "Network error"
                    return
                }
                if (obj["valid"] as? Bool) == true {
                    self.authorized = true
                    let rem = (obj["remainingText"] as? String) ?? ""
                    self.status = rem.isEmpty ? "Active" : "Active (\(rem))"
                } else {
                    self.authorized = false
                    self.esp = false
                    self.aim = false
                    self.noRecoil = false
                    let reason = (obj["reason"] as? String) ?? "Denied"
                    self.status = reason == "maintenance" ? "Maintenance" : reason
                }
            }
        }.resume()
    }

    func armAC() {
        acState = "Protected"
        RomeoAntiCheat.shared.start { [weak self] code in
            DispatchQueue.main.async {
                self?.acState = "Tripped: \(code)"
                self?.authorized = false
                self?.esp = false
                self?.aim = false
                self?.noRecoil = false
            }
        }
    }
}

struct RomeoPanelView: View {
    @ObservedObject var state: RomeoPanelState
    @Binding var shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ROMEOFFHX iOS").font(.system(.headline, design: .monospaced))
                Spacer()
                Button("Close") { shown = false }.font(.system(.subheadline, design: .monospaced))
            }
            Text("AC: \(state.acState)").font(.system(.caption, design: .monospaced))
            HStack {
                TextField("License Key", text: $state.licenseKey).textFieldStyle(.roundedBorder)
                Button("Verify") { state.verify() }.buttonStyle(.borderedProminent)
            }
            Text("Key: \(state.status)").font(.system(.caption2, design: .monospaced))
            Toggle("ESP Box", isOn: $state.esp).disabled(!state.authorized)
            Toggle("Aim Assist", isOn: $state.aim).disabled(!state.authorized)
            Toggle("No Recoil", isOn: $state.noRecoil).disabled(!state.authorized)
            Slider(value: $state.fov, in: 60...120, step: 1).disabled(!state.authorized)
            Button("Start AC") { state.armAC() }.frame(maxWidth: .infinity).buttonStyle(.bordered)
        }
        .padding(14)
        .frame(width: 310)
        .background(Color.black.opacity(0.92))
        .cornerRadius(14)
        .foregroundColor(.white)
    }
}

public final class RomeoFFHXBridge: NSObject {
    @objc public static let shared = RomeoFFHXBridge()
    private let state = RomeoPanelState()
    private var win: UIWindow?
    private var open = false
    private var acArmed = false
    private var mountAttempts = 0
    private var observerRegistered = false

    @objc public func bootstrap() {
        DispatchQueue.main.async {
            if !self.observerRegistered {
                self.observerRegistered = true
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(self.handleWindowAppeared),
                    name: UIWindow.didBecomeVisibleNotification,
                    object: nil
                )
            }
            if !self.acArmed {
                self.acArmed = true
                self.state.armAC()
            }
            self.mountAttempts = 0
            self.mountBubbleWithRetry()
        }
    }

    @objc private func handleWindowAppeared(_ note: Notification) {
        guard let visibleWin = note.object as? UIWindow, visibleWin !== self.win else { return }
        if let w = self.win {
            w.windowLevel = .statusBar + 100
            w.isHidden = false
        } else {
            self.mountBubble()
        }
    }

    private func mountBubbleWithRetry() {
        if win != nil {
            win?.windowLevel = .statusBar + 100
            win?.isHidden = false
            return
        }
        mountBubble()
        if win == nil && mountAttempts < 30 {
            mountAttempts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.mountBubbleWithRetry()
            }
        }
    }

    private func scene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }

    private func mountBubble() {
        guard win == nil, let sc = scene() else { return }
        let w = PassWindow(windowScene: sc)
        w.windowLevel = .statusBar + 100
        w.backgroundColor = .clear
        w.isHidden = false
        let vc = UIViewController()
        vc.view.backgroundColor = .clear
        let btn = UIButton(type: .system)
        btn.setTitle("R", for: .normal)
        btn.frame = CGRect(x: 20, y: 140, width: 44, height: 44)
        btn.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        btn.setTitleColor(.white, for: .normal)
        btn.layer.cornerRadius = 22
        btn.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        vc.view.addSubview(btn)
        w.rootViewController = vc
        win = w
    }

    @objc private func toggle() {
        open.toggle()
        drawPanel()
    }

    private func drawPanel() {
        guard let vc = win?.rootViewController else { return }
        vc.children.forEach { $0.willMove(toParent: nil); $0.view.removeFromSuperview(); $0.removeFromParent() }
        guard open else { return }
        let b = Binding<Bool>(get: { self.open }, set: { self.open = $0; if !$0 { self.drawPanel() } })
        let h = UIHostingController(rootView: RomeoPanelView(state: state, shown: b))
        h.view.backgroundColor = .clear
        h.view.translatesAutoresizingMaskIntoConstraints = false
        vc.addChild(h)
        vc.view.addSubview(h.view)
        NSLayoutConstraint.activate([
            h.view.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 20),
            h.view.topAnchor.constraint(equalTo: vc.view.topAnchor, constant: 196)
        ])
        h.didMove(toParent: vc)
    }

    private final class PassWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self.rootViewController?.view ? nil : hit
        }
    }
}
