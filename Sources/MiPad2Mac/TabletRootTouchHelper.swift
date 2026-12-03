import Foundation

/// Automatically detects whether a connected tablet has ADB + Root access and, when enabled,
/// applies an in-memory bind-mount over `/odm/bin/vendor.xiaomi.usb.dp-service` (with a 1-byte
/// path patch so `adapter_svid` read falls back to `is_mac=0`) to enable the native 914-byte
/// Touch Screen + Pen HID descriptor without modifying `/odm` or touching PD charging sysfs.
final class TabletRootTouchHelper {
    enum State: Equatable {
        case idle
        case activeNativeTouch
        case checking
        case noADB
        case noDevice
        case notRooted
        case rootedNotDeployed
        case deployedReady
        case deployedNeedsReenterDPIn
        case failed(String)

        var summary: String {
            switch self {
            case .idle: return "未检测"
            case .activeNativeTouch: return "已就绪（原生多指与触控笔）"
            case .checking: return "正在检测…"
            case .noADB: return "未检测到ADB工具（仅触控笔）"
            case .noDevice: return "未检测到ADB设备（仅触控笔）"
            case .notRooted: return "设备未获取Root权限（仅触控笔）"
            case .rootedNotDeployed: return "已获取Root权限，待执行内存注入"
            case .deployedReady: return "已完成内存注入，进入DP-in模式后生效"
            case .deployedNeedsReenterDPIn: return "已完成内存注入，重新进入DP-in模式后生效"
            case .failed(let message): return "注入失败：\(message)"
            }
        }

        var isChecking: Bool {
            if case .checking = self { return true }
            return false
        }

        var supportsFingerInput: Bool {
            switch self {
            case .activeNativeTouch, .rootedNotDeployed, .deployedReady, .deployedNeedsReenterDPIn:
                return true
            default:
                return false
            }
        }
    }

    private let defaults: UserDefaults
    private let autoInjectKey = "fingerTouchAutoInjectEnabled"
    private let queue = DispatchQueue(label: "org.mipad2mac.root-touch-helper", qos: .utility)
    private var busy = false
    private(set) var state: State = .idle
    var onStatusChanged: (State) -> Void = { _ in }

    var autoInjectEnabled: Bool {
        get { defaults.object(forKey: autoInjectKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: autoInjectKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static let originalServicePath = "/odm/bin/vendor.xiaomi.usb.dp-service"
    static let targetNeedle = Data("/sys/devices/platform/mca_strategy_pd_auth/adapter_svid".utf8)
    static let patchedNeedle = Data("/sys/devices/platform/mca_strategy_pd_auth/adapter_svi0".utf8)

    func checkAndDeployIfNeeded(alreadyHasTouchHID: Bool, inDPIn: Bool, forceDeploy: Bool = false) {
        if alreadyHasTouchHID {
            updateState(.activeNativeTouch)
            return
        }
        let shouldDeploy = forceDeploy || autoInjectEnabled
        queue.async { [weak self] in
            guard let self, !self.busy else { return }
            self.busy = true
            defer { self.busy = false }

            self.updateState(.checking)
            guard let adbPath = Self.locateADB() else {
                self.updateState(.noADB)
                return
            }

            let devicesOut = self.run(adbPath, args: ["devices"])
            let hasDevice = devicesOut.stdout
                .split(separator: "\n")
                .dropFirst()
                .contains { line in
                    let parts = line.split(whereSeparator: \.isWhitespace)
                    return parts.count >= 2 && parts[1] == "device"
                }
            guard devicesOut.exitCode == 0, hasDevice else {
                self.updateState(.noDevice)
                return
            }

            let rootOut = self.run(adbPath, args: ["shell", "su -c 'id'"])
            guard rootOut.exitCode == 0, rootOut.stdout.contains("uid=0") else {
                self.updateState(.notRooted)
                return
            }

            let mountCheck = self.run(adbPath, args: [
                "shell",
                "su -c \"grep -q '\(Self.originalServicePath)' /proc/mounts && echo MOUNTED || echo UNMOUNTED\""
            ])
            if mountCheck.stdout.contains("MOUNTED") {
                self.updateState(inDPIn ? .deployedNeedsReenterDPIn : .deployedReady)
                return
            }

            guard shouldDeploy else {
                self.updateState(.rootedNotDeployed)
                return
            }

            let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("mipad2mac-root-touch-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            let patchedURL = tempDir.appendingPathComponent("dp-service.patched")
            defer { try? FileManager.default.removeItem(at: tempDir) }

            do {
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            } catch {
                self.updateState(.failed("无法创建临时目录"))
                return
            }

            let pull = self.runRawStdout(adbPath, args: ["exec-out", "su -c 'cat \(Self.originalServicePath)'"])
            guard pull.exitCode == 0, !pull.data.isEmpty else {
                self.updateState(.failed("无法读取平板 dp-service"))
                return
            }

            guard let patched = Self.patchServiceBinary(pull.data) else {
                self.updateState(.failed("平板 dp-service 未匹配预期特征"))
                return
            }

            do {
                try patched.write(to: patchedURL)
            } catch {
                self.updateState(.failed("写入临时补丁文件失败"))
                return
            }

            let push = self.run(adbPath, args: ["push", patchedURL.path, "/data/local/tmp/mipad2mac-dp-service.tmp"])
            guard push.exitCode == 0 else {
                self.updateState(.failed("推送补丁副本失败"))
                return
            }

            let installScript = """
            mkdir -p /dev/mipad2mac_mnt && \
            (grep -q '/dev/mipad2mac_mnt ' /proc/mounts || mount -t tmpfs -o size=1M,mode=0755 tmpfs /dev/mipad2mac_mnt) && \
            cp /data/local/tmp/mipad2mac-dp-service.tmp /dev/mipad2mac_mnt/vendor.xiaomi.usb.dp-service && \
            rm -f /data/local/tmp/mipad2mac-dp-service.tmp && \
            chmod 0755 /dev/mipad2mac_mnt/vendor.xiaomi.usb.dp-service && \
            chown 0:2000 /dev/mipad2mac_mnt/vendor.xiaomi.usb.dp-service && \
            chcon --reference=\(Self.originalServicePath) /dev/mipad2mac_mnt/vendor.xiaomi.usb.dp-service && \
            mount --bind /dev/mipad2mac_mnt/vendor.xiaomi.usb.dp-service \(Self.originalServicePath)
            """
            let bindResult = self.run(adbPath, args: ["shell", "su -c '\(installScript)'"])
            guard bindResult.exitCode == 0 else {
                self.updateState(.failed("内存挂载失败：\(bindResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
                return
            }

            let runningCheck = self.run(adbPath, args: ["shell", "su -c 'pidof vendor.xiaomi.usb.dp-service'"])
            let wasRunning = !runningCheck.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if wasRunning {
                _ = self.run(adbPath, args: [
                    "shell",
                    "su -c 'killall vendor.xiaomi.usb.dp-service 2>/dev/null; sleep 0.3; setprop ctl.start vendor.usb.dp.hal'"
                ])
            }
            self.updateState((inDPIn || wasRunning) ? .deployedNeedsReenterDPIn : .deployedReady)
        }
    }

    static func patchServiceBinary(_ data: Data) -> Data? {
        guard let first = data.range(of: targetNeedle),
              data.range(of: targetNeedle, in: first.upperBound..<data.endIndex) == nil,
              targetNeedle.count == patchedNeedle.count else {
            return nil
        }
        var copy = data
        copy.replaceSubrange(first, with: patchedNeedle)
        return copy
    }

    static func locateADB() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/usr/bin/adb"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func updateState(_ newState: State) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state = newState
            self.onStatusChanged(newState)
        }
    }

    private func run(_ launchPath: String, args: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let res = runRawStdout(launchPath, args: args)
        let stdout = String(data: res.data, encoding: .utf8) ?? ""
        let stderr = String(data: res.stderrData, encoding: .utf8) ?? ""
        return (res.exitCode, stdout, stderr)
    }

    private func runRawStdout(_ launchPath: String, args: [String]) -> (exitCode: Int32, data: Data, stderrData: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return (-1, Data(), Data(error.localizedDescription.utf8))
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, outData, errData)
    }
}
