import AppKit
import CryptoKit
import Darwin

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum ReleaseChannel {
    static let repository = "liuerwa/BarNest"
    static let releases = URL(string: "https://github.com/liuerwa/BarNest/releases")!
    static let files = FileManager.default

    static func versionParts(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard let value = Int(part), value >= 0, String(value) == part else { return nil }
            return value
        }
        return numbers.count == 3 ? numbers : nil
    }

    static func run(_ executable: String, _ args: [String], failure: String) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_HOST": "github.com"]) { _, new in new }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError(failure) }
        return data
    }

    static func gh() throws -> String {
        let userBin = files.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/gh").path
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", userBin]
        guard let path = candidates.first(where: files.isExecutableFile(atPath:)) else { throw UpdateError("私有仓库更新需要 GitHub CLI。请安装 gh 并执行 gh auth login，或打开版本页面手动下载。") }
        return path
    }

    static func latest() throws -> String {
        struct Release: Decodable { struct Asset: Decodable { let name: String }; let tag_name: String; let assets: [Asset] }
        let data = try run(gh(), ["api", "repos/\(repository)/releases/latest"], failure: "无法读取 GitHub Release。请检查网络，并确认 gh auth login 登录的账号有仓库访问权限。")
        let release = try JSONDecoder().decode(Release.self, from: data)
        let version = String(release.tag_name.dropFirst())
        let asset = archiveName(version)
        let names = Set(release.assets.map(\.name))
        guard release.tag_name.hasPrefix("v"), versionParts(version) != nil, names.contains(asset), names.contains(asset + ".sig") else { throw UpdateError("发布附件尚未就绪，请稍后重试。") }
        return version
    }

    static func archiveName(_ version: String) -> String { "BarNest-\(version)-macOS-universal.zip" }

    // The stage and installed app are on the same volume for the atomic swap.
    static func stage(version: String, current: Bundle) throws -> URL {
        guard let next = versionParts(version), let installed = current.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let old = versionParts(installed), old.lexicographicallyPrecedes(next) else { throw UpdateError("版本号无效或已经安装。") }
        let parent = current.bundleURL.deletingLastPathComponent()
        let directory = parent.appendingPathComponent(".BarNest-update-" + UUID().uuidString, isDirectory: true)
        do { try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw UpdateError("当前位置无法写入。请将小栏移到可写的应用程序目录后重试。") }
        do {
            let asset = archiveName(version)
            _ = try run(gh(), ["release", "download", "v" + version, "--repo", "github.com/" + repository, "--pattern", asset, "--pattern", asset + ".sig", "--dir", directory.path], failure: "下载失败，请检查网络和 GitHub 登录状态后重试。")
            try verifyArchive(directory.appendingPathComponent(asset), keyBundle: current)
            _ = try run("/usr/bin/ditto", ["-x", "-k", directory.appendingPathComponent(asset).path, directory.path], failure: "无法解压更新。")
            let app = directory.appendingPathComponent("BarNest.app")
            guard let bundle = Bundle(url: app), bundle.bundleIdentifier == current.bundleIdentifier,
                  bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else { throw UpdateError("下载的应用与目标版本不匹配。") }
            _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], failure: "应用签名校验失败。")
            try verifySigningIdentity(of: app, current: current)
            return app
        } catch { try? files.removeItem(at: directory); throw error }
    }

    static func verifySigningIdentity(of app: URL, current: Bundle) throws {
        let data = try run("/usr/bin/codesign", ["--display", "-r-", current.bundleURL.path], failure: "无法读取当前应用的签名身份。")
        let prefix = "designated => "
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // codesign prefixes an implicit ad-hoc requirement with "# ". Old
        // installations authenticate this one-time migration via the ZIP key.
        if text.hasPrefix("# designated => cdhash ") { return }
        guard text.hasPrefix(prefix) else {
            throw UpdateError("当前应用缺少可验证的签名身份。")
        }
        let requirement = String(text.dropFirst(prefix.count))
        _ = try run("/usr/bin/codesign", ["--verify", "--strict", "--test-requirement", "=" + requirement, app.path], failure: "新版应用的签名身份发生变化，已停止更新，以免丢失系统授权。")
    }

    static func verifyArchive(_ archive: URL, keyBundle: Bundle) throws {
        guard let url = keyBundle.url(forResource: "UpdatePublicKey", withExtension: nil) else { throw UpdateError("缺少更新验证公钥。") }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(contentsOf: url))
        guard try key.isValidSignature(Data(contentsOf: archive.appendingPathExtension("sig")), for: Data(contentsOf: archive, options: .mappedIfSafe)) else { throw UpdateError("更新包签名不匹配，已停止安装。") }
    }

    static func swap(_ installed: URL, _ staged: URL) throws {
        guard renamex_np(installed.path, staged.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateError("无法替换应用。请检查安装目录的写入权限。") }
    }

    static func install(_ staged: URL, over installed: URL) throws {
        try swap(installed, staged)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        // All paths are passed as arguments. Keep the old bundle for recovery
        // if Launch Services cannot open the replacement.
        helper.arguments = ["-c", """
        while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
        if /usr/bin/open -n "$2" --args --show-settings; then
          /bin/rm -rf "$3"
        else
          /bin/mv "$2" "$3/failed.app" && /bin/mv "$3/BarNest.app" "$2" && /usr/bin/open "$2"
        fi
        """, "BarNest-relaunch", String(ProcessInfo.processInfo.processIdentifier), installed.path, staged.deletingLastPathComponent().path]
        do { try helper.run() } catch { try swap(installed, staged); throw error }
    }
}

@MainActor
final class ReleaseUpdater: ObservableObject {
    static let shared = ReleaseUpdater()
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版" }
    @Published private(set) var status = ""
    @Published private(set) var available: String?
    @Published private(set) var busy = false
    private var timer: Timer?
    func start() {
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in Task { @MainActor in ReleaseUpdater.shared.check() } }
    }
    func check() {
        guard !busy else { return }; busy = true; status = "正在检查更新…"
        Task {
            defer { busy = false }
            do {
                let latest = try await Task.detached { try ReleaseChannel.latest() }.value
                let current = ReleaseChannel.versionParts(Self.version) ?? []
                available = current.lexicographicallyPrecedes(ReleaseChannel.versionParts(latest) ?? []) ? latest : nil
                status = available == nil ? "当前版本已是最新。" : "可更新到 \(latest)。"
            } catch { status = error.localizedDescription }
        }
    }
    func install() {
        guard !busy, let version = available else { return }; busy = true; status = "正在下载并验证更新…"
        Task {
            do {
                let app = try await Task.detached { try ReleaseChannel.stage(version: version, current: .main) }.value
                try ReleaseChannel.install(app, over: Bundle.main.bundleURL)
                NSApp.terminate(nil)
            } catch { status = error.localizedDescription; busy = false }
        }
    }
}
