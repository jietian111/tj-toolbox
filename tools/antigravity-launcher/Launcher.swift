import CryptoKit
import AppKit
import Darwin
import SystemConfiguration

let appID = "com.google.antigravity"
let launcherName = "Antigravity 代理启动"
let fileManager = FileManager.default
let home = fileManager.homeDirectoryForCurrentUser
let logDirectory = home.appendingPathComponent("Library/Logs/AntigravityProxyLauncher", isDirectory: true)
let logURL = logDirectory.appendingPathComponent("launcher.log")
let checkOnly = CommandLine.arguments.contains("--check")
let workspace = NSWorkspace.shared
let formatter = ISO8601DateFormatter()
var logFile: FileHandle?

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func log(_ message: String) {
    let line = "[\(formatter.string(from: Date()))] \(message)\n"
    if let logFile { try? logFile.write(contentsOf: Data(line.utf8)) }
    if checkOnly { print(message) }
}

func setupLog() throws {
    try fileManager.createDirectory(at: logDirectory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
    let fd = Darwin.open(logURL.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure("无法写入诊断日志。请检查日志目录的权限。") }
    logFile = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

func dialog(_ title: String, _ detail: String, style: NSAlert.Style = .informational) -> NSAlert {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = title
    alert.informativeText = detail
    return alert
}

struct CommandResult {
    let status: Int32
    let output: String
}

func command(_ executable: String, _ arguments: [String], quietErrors: Bool = false) throws -> CommandResult {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    if quietErrors {
        process.standardError = FileHandle.nullDevice
    } else {
        process.standardError = pipe
    }
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return CommandResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
}

struct Installation {
    let url: URL
    let version: String
    let build: String?
    let executable: URL
    let icon: URL?

    init?(_ url: URL) {
        self.url = url.resolvingSymlinksInPath().standardizedFileURL
        let contents = self.url.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              info["CFBundleIdentifier"] as? String == appID,
              let name = info["CFBundleExecutable"] as? String,
              !name.isEmpty, !name.contains("/") else { return nil }
        build = info["CFBundleVersion"] as? String
        guard let version = info["CFBundleShortVersionString"] as? String ?? build else { return nil }
        self.version = version
        executable = contents.appendingPathComponent("MacOS").appendingPathComponent(name)
        guard fileManager.isExecutableFile(atPath: executable.path) else { return nil }

        let resources = contents.appendingPathComponent("Resources")
        let iconName = info["CFBundleIconFile"] as? String ?? ""
        let possibleIcons = [iconName, iconName + ".icns"].filter { !$0.isEmpty && !$0.contains("/") }
        icon = possibleIcons.map { resources.appendingPathComponent($0) }
            .first { fileManager.isReadableFile(atPath: $0.path) }
    }

    var description: String {
        if let build, build != version { return "\(version)（构建 \(build)）" }
        return version
    }
}

func locateInstallation() throws -> Installation {
    var urls = workspace.urlsForApplications(withBundleIdentifier: appID)
    let roots = [
        URL(fileURLWithPath: "/Applications"),
        home.appendingPathComponent("Applications")
    ]
    for root in roots {
        urls.append(root.appendingPathComponent("Antigravity.app"))
        if let folders = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            urls += folders.filter { $0.pathExtension.caseInsensitiveCompare("app") == .orderedSame }
        }
    }
    if let result = try? command("/usr/bin/mdfind",
                                 ["kMDItemContentType == 'com.apple.application-bundle' && (kMDItemCFBundleIdentifier == '\(appID)' || kMDItemFSName == 'Antigravity.app'cd)"],
                                 quietErrors: true), result.status == 0 {
        urls += result.output.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }

    let launcherPath = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
    let candidates = Set(urls.map { $0.resolvingSymlinksInPath().standardizedFileURL })
        .filter { $0.path != launcherPath }
        .compactMap(Installation.init)
        .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }

    let installs = candidates.filter { installation in
        guard installation.url.path.hasPrefix("/Volumes/") else { return true }
        let parent = installation.url.deletingLastPathComponent()
        let volume = try? installation.url.resourceValues(forKeys: [.volumeURLKey, .volumeIsReadOnlyKey])
        let applicationsLink = parent.appendingPathComponent("Applications").resolvingSymlinksInPath()
        let installer = volume?.volumeIsReadOnly == true && (volume?.allValues[.volumeURLKey] as? URL)?.path == parent.path
            && applicationsLink.path == "/Applications"
        if installer { log("跳过只读安装镜像：\(installation.url.path)") }
        return !installer
    }

    guard let first = installs.first else {
        throw Failure("未找到有效的 Antigravity.app。请确认已从安装镜像将应用复制到「应用程序」文件夹。")
    }
    guard installs.count > 1 else { return first }

    log("找到多个安装副本：" + installs.map { "\($0.url.path) [\($0.description)]" }.joined(separator: " | "))
    let prompt = dialog("请选择要启动的 Antigravity", "发现多个安装副本。此次使用你选择的版本。")
    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 540, height: 28))
    picker.addItems(withTitles: installs.map { "\($0.description)   \($0.url.path)" })
    prompt.accessoryView = picker
    prompt.addButton(withTitle: checkOnly ? "检查这个副本" : "使用这个副本")
    prompt.addButton(withTitle: "取消")
    guard prompt.runModal() == .alertFirstButtonReturn, picker.indexOfSelectedItem >= 0 else {
        throw CancellationError()
    }
    return installs[picker.indexOfSelectedItem]
}

func syncIcon(_ installation: Installation) {
    guard let launcher = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : nil else { return }
    let bundledIcon = Bundle.main.url(forResource: "LauncherIcon", withExtension: "icns")
    let customIcon = launcher.appendingPathComponent("Icon\r")
    if let original = installation.icon, let currentBytes = try? Data(contentsOf: original),
       let bundledIcon, currentBytes == (try? Data(contentsOf: bundledIcon)) {
        if fileManager.fileExists(atPath: customIcon.path),
           !workspace.setIcon(nil, forFile: launcher.path, options: []) {
            log("图标：无法移除先前的自定义图标")
            return
        }
        log("图标：启动器 ICNS 与 \(original.lastPathComponent) 逐字节一致")
        return
    }

    let attribute = "local.antigravity.proxylauncher.icon-sha256"
    let digest = installation.icon.flatMap { try? Data(contentsOf: $0) }.map {
        SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
    }
    if let digest, fileManager.fileExists(atPath: customIcon.path),
       let previous = try? command("/usr/bin/xattr", ["-p", attribute, launcher.path], quietErrors: true),
       previous.status == 0, previous.output.trimmingCharacters(in: .whitespacesAndNewlines) == digest {
        log("图标：未变化")
        return
    }

    let image = installation.icon.flatMap { NSImage(contentsOf: $0) }
        ?? workspace.icon(forFile: installation.url.path)
    if workspace.setIcon(image, forFile: launcher.path, options: []) {
        if let digest {
            _ = try? command("/usr/bin/xattr", ["-w", attribute, digest, launcher.path], quietErrors: true)
        } else {
            _ = try? command("/usr/bin/xattr", ["-d", attribute, launcher.path], quietErrors: true)
        }
        log("图标：已同步 \(installation.icon?.lastPathComponent ?? "原应用的 Finder 图标")")
    } else {
        log("图标：同步失败，请检查桌面启动器的写入权限")
    }
}

struct Proxy {
    let host: String
    let port: Int
    let source: String

    var url: String { "http://\(host.contains(":") ? "[\(host)]" : host):\(port)" }
}

func normalizeLoopback(_ input: String) -> String? {
    var host = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    if host == "localhost" || host == "localhost." { return "localhost" }
    var address4 = in_addr()
    if host.withCString({ inet_pton(AF_INET, $0, &address4) }) == 1,
       UInt32(bigEndian: address4.s_addr) >> 24 == 127 { return host }
    var address6 = in6_addr()
    if host.withCString({ inet_pton(AF_INET6, $0, &address6) }) == 1,
       withUnsafeBytes(of: &address6, { Array($0) }) == Array(repeating: UInt8(0), count: 15) + [1] {
        return "::1"
    }
    return nil
}

func readProxy() throws -> Proxy? {
    guard let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] else {
        throw Failure("无法读取 macOS 当前生效的系统代理。请检查系统设置中的网络代理。")
    }

    func enabled(_ key: String) -> Bool { (settings[key] as? NSNumber)?.boolValue == true }

    var problems: [String] = []
    for scheme in ["HTTPS", "HTTP"] where enabled(scheme + "Enable") {
        let host = settings[scheme + "Proxy"] as? String ?? ""
        let port = (settings[scheme + "Port"] as? NSNumber)?.intValue ?? 0
        if let local = normalizeLoopback(host), (1...65535).contains(port) {
            for problem in problems { log("系统代理：\(problem)") }
            return Proxy(host: local, port: port, source: "macOS 系统 \(scheme) 代理")
        }
        problems.append(normalizeLoopback(host) == nil
            ? "系统已启用 \(scheme) 代理，但地址不是可识别的本机回环地址。"
            : "系统已启用 \(scheme) 代理，但没有有效端口。")
    }

    if enabled("ProxyAutoConfigEnable") {
        problems.append("系统启用了 PAC 自动代理配置，无法由系统设置直接确定本机 HTTP 端口。")
    }
    if enabled("ProxyAutoDiscoveryEnable") {
        problems.append("系统启用了自动代理发现，未提供固定的本机 HTTP 端口。")
    }
    if enabled("SOCKSEnable") {
        problems.append("系统提供了 SOCKS 代理。SOCKS 端口需要由代理软件明确标为 HTTP 或混合端口才能使用。")
    }
    for problem in problems { log("沿用 macOS 当前网络：\(problem)") }
    return nil
}

struct Probe {
    let host: String
    let connect: Int
    let http: Int
    let tls: Int
    let error: String?

    var summary: String { "\(host)  CONNECT \(connect) · HTTP \(http) · TLS \(tls)" }
}

func probe(_ host: String, proxy: Proxy) throws -> Probe {
    let result = try command("/usr/bin/curl", [
        "-q", "--silent", "--show-error", "--proxy", proxy.url, "--noproxy", "",
        "--connect-timeout", "6", "--max-time", "12", "--output", "/dev/null",
        "--write-out", "\n%{http_connect} %{http_code} %{ssl_verify_result}\n", "https://\(host)/"
    ])
    let lines = result.output.split(separator: "\n").map(String.init)
    let codes = lines.last?.split(separator: " ").compactMap { Int($0) } ?? []
    let connect = codes.count == 3 ? codes[0] : 0
    let http = codes.count == 3 ? codes[1] : 0
    let tls = codes.count == 3 ? codes[2] : -1
    let issue: String?
    if connect == 407 || http == 407 {
        issue = "代理需要鉴权或鉴权失败（HTTP 407）。请检查代理软件的本机监听设置。"
    } else if result.status == 28 {
        issue = "连接超时。请确认代理软件已运行并能访问该域名。"
    } else if tls > 0 || [35, 51, 53, 54, 58, 59, 60, 64, 66, 77, 80, 82, 83, 90, 91, 98].contains(result.status) {
        issue = "TLS 握手或证书校验失败。请检查代理的证书配置和系统时间。"
    } else if result.status == 7 {
        issue = "无法连接本机代理。请确认代理软件已启动且 HTTP 或混合端口正确。"
    } else if !(200...299).contains(connect) || !(100...599).contains(http) || result.status != 0 {
        issue = "代理未能建立 HTTPS 连接（CONNECT \(connect)，curl \(result.status)）。"
    } else {
        issue = nil
    }
    let probe = Probe(host: host, connect: connect, http: http, tls: tls, error: issue)
    log("探测：\(probe.summary)，curl \(result.status)\(issue.map { " · " + $0 } ?? " · HTTPS 已连通")")
    if result.status != 0, codes.count == 3, !lines.dropLast().isEmpty {
        log("curl 详情：" + lines.dropLast().joined(separator: " "))
    }
    return probe
}

struct ProcessInfoRow {
    let pid: pid_t
    let parent: pid_t
    let path: String
}

func processRows() -> [ProcessInfoRow] {
    guard let result = try? command("/bin/ps", ["-axo", "pid=,ppid=,comm="]), result.status == 0 else { return [] }
    return result.output.split(separator: "\n").compactMap { line in
        let fields = line.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
        guard fields.count == 3, let pid = pid_t(fields[0]), let parent = pid_t(fields[1]) else { return nil }
        return ProcessInfoRow(pid: pid, parent: parent, path: String(fields[2]))
    }
}

func ensureClosed(_ installation: Installation) throws {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: appID)
    let remaining = processRows().contains {
        guard $0.pid != getpid(), $0.path.hasPrefix("/") else { return false }
        if $0.path.hasPrefix(installation.url.path + "/Contents/") { return true }

        // Find the outer application bundle, including for nested Electron helpers.
        let components = URL(fileURLWithPath: $0.path).pathComponents
        guard let bundleEnd = components.indices.dropLast().first(where: {
            components[$0].lowercased().hasSuffix(".app") && components[$0 + 1] == "Contents"
        }) else { return false }
        let bundleURL = URL(fileURLWithPath: NSString.path(withComponents: Array(components[...bundleEnd])))
        return Bundle(url: bundleURL)?.bundleIdentifier == appID
    }
    if apps.contains(where: { !$0.isTerminated }) || remaining {
        throw Failure("Antigravity 或其后台进程仍在运行。请切换到 Antigravity，按 ⌘Q 完全退出，等几秒后再双击启动器。")
    }
}

func launch(_ installation: Installation, proxy: Proxy) throws -> NSRunningApplication {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    configuration.createsNewApplicationInstance = true
    configuration.environment = proxyEnvironment(proxy)
    // Electron's network service uses Chromium's proxy setting. Other children inherit the environment.
    configuration.arguments = ["--proxy-server=\(proxy.url)", "--proxy-bypass-list=localhost;127.0.0.1;[::1]"]
    var result: Result<NSRunningApplication, Error>?
    workspace.openApplication(at: installation.url, configuration: configuration) { app, error in
        let value: Result<NSRunningApplication, Error>
        if let app { value = .success(app) }
        else { value = .failure(error ?? Failure("macOS 未返回新实例。")) }
        DispatchQueue.main.async { result = value }
    }
    let deadline = Date().addingTimeInterval(25)
    while result == nil && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    guard let result else { throw Failure("等待 macOS 启动 Antigravity 超时。请查看应用是否已打开。") }
    return try result.get()
}

func proxyEnvironment(_ proxy: Proxy) -> [String: String] {
    let upper = ["HTTP_PROXY": proxy.url, "HTTPS_PROXY": proxy.url,
                 "ALL_PROXY": proxy.url, "NO_PROXY": "localhost,127.0.0.1,::1"]
    return upper.merging(Dictionary(uniqueKeysWithValues: upper.map { ($0.key.lowercased(), $0.value) })) { first, _ in first }
}

func matchingProxyVariables(_ pid: pid_t, proxy: Proxy) -> [String] {
    // ps may see unrelated variables. Keep only the expected proxy keys and never log its raw output.
    guard let env = try? command("/bin/ps", ["eww", "-p", String(pid), "-o", "command="], quietErrors: true),
          env.status == 0 else { return [] }
    let words = Set(env.output.split(whereSeparator: { $0.isWhitespace }).map(String.init))
    return proxyEnvironment(proxy).filter { key, value in
        key == key.uppercased() && words.contains("\(key)=\(value)")
    }.keys.sorted()
}

func audit(_ app: NSRunningApplication, installation: Installation, proxy: Proxy) throws {
    let mainPID = app.processIdentifier
    log("新实例：PID \(mainPID)")
    let deadline = Date().addingTimeInterval(30)
    var mainVerified = false
    var inherited = Set<pid_t>()
    var mainConnection = false
    var childConnection = false
    while Date() < deadline && !app.isTerminated {
        if !mainVerified {
            let matches = matchingProxyVariables(mainPID, proxy: proxy)
            mainVerified = matches.count == 4
            if mainVerified { log("主进程 PID \(mainPID) 的环境已验证：\(matches.joined(separator: ", "))") }
        }

        let rows = processRows()
        var family = Set([mainPID])
        var added = true
        while added {
            let size = family.count
            family.formUnion(rows.filter { family.contains($0.parent) }.map(\.pid))
            added = family.count != size
        }
        let children = rows.filter { $0.pid != mainPID && family.contains($0.pid)
            && $0.path.hasPrefix(installation.url.path + "/Contents/") }
        // Keep the app's network service and bundled backend; ignore renderer/GPU noise.
        let audited = children.filter { row in
            row.path.hasSuffix("/Antigravity Helper") || row.path.hasPrefix(installation.url.path + "/Contents/Resources/")
        }
        for row in audited where !inherited.contains(row.pid) {
            let matches = matchingProxyVariables(row.pid, proxy: proxy)
            if matches.count == 4 {
                inherited.insert(row.pid)
                log("子进程 \(URL(fileURLWithPath: row.path).lastPathComponent) PID \(row.pid) 的四项代理变量已验证")
            }
        }

        let pids = [mainPID] + audited.map(\.pid)
        if let sockets = try? command("/usr/sbin/lsof",
                                      ["-nP", "-a", "-p", pids.map(String.init).joined(separator: ","),
                                       "-iTCP", "-sTCP:ESTABLISHED", "-Fpn"], quietErrors: true) {
            var pid: pid_t = 0
            for field in sockets.output.split(separator: "\n") {
                if field.hasPrefix("p") { pid = pid_t(field.dropFirst()) ?? 0 }
                guard field.hasPrefix("n"), field.contains("->"), let peer = field.components(separatedBy: "->").last,
                      let colon = peer.lastIndex(of: ":"), Int(peer[peer.index(after: colon)...]) == proxy.port,
                      let host = normalizeLoopback(String(peer[..<colon])),
                      proxy.host == "localhost" || host == proxy.host else { continue }
                if pid == mainPID, !mainConnection {
                    mainConnection = true
                    log("主进程 PID \(pid) 已与代理建立 TCP 连接：\(peer)")
                } else if let child = audited.first(where: { $0.pid == pid }), !childConnection {
                    childConnection = true
                    log("后台进程 \(URL(fileURLWithPath: child.path).lastPathComponent) PID \(pid) 已与代理建立 TCP 连接：\(peer)")
                }
            }
        }
        if mainVerified && !inherited.isEmpty && childConnection { break }
        if !mainVerified && Date().timeIntervalSince(deadline) > -22 { break }
        Thread.sleep(forTimeInterval: 0.7)
    }
    if !childConnection { log("本次观察期间未捕获后台进程到本机代理的已建立连接") }
    if inherited.isEmpty { log("本次观察期间未确认后台子进程的四项代理变量") }
    guard mainVerified else { throw Failure("Antigravity 已收到启动请求，但无法确认新进程的代理环境。请先按 ⌘Q 退出，再检查日志。") }
}

func run() throws {
    try setupLog()
    log(checkOnly ? "开始只检查" : "开始桌面启动")
    let installation = try locateInstallation()
    log("应用：\(installation.url.path)，版本 \(installation.description)，可执行文件 \(installation.executable.lastPathComponent)")
    syncIcon(installation)
    guard let proxy = try readProxy() else {
        log("没有可注入的显式本机 HTTP/HTTPS 代理；沿用 macOS 当前网络")
        if !checkOnly {
            let result = try command("/usr/bin/open", ["-a", installation.url.path])
            guard result.status == 0 else { throw Failure("无法正常打开 Antigravity。") }
            log("已提交原版启动请求")
        }
        return
    }
    if !checkOnly { try ensureClosed(installation) }
    log("代理：\(proxy.url)（\(proxy.source)）")
    let probes = try ["oauth2.googleapis.com", "cloudcode-pa.googleapis.com"].map { try probe($0, proxy: proxy) }
    let failures = probes.compactMap { probe in probe.error.map { "\(probe.host)\n\($0)" } }
    if !failures.isEmpty { throw Failure(failures.joined(separator: "\n\n")) }

    if checkOnly {
        log("检查通过。端点响应仅用于确认 HTTPS 连通性。")
        return
    }

    let lockPath = logDirectory.appendingPathComponent("launch.lock").path
    let lock = Darwin.open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard lock >= 0 else { throw Failure("无法创建启动锁。请检查日志目录的权限。") }
    defer { Darwin.close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure("另一个代理启动请求正在处理。请稍等片刻。") }
    try ensureClosed(installation)
    let app = try launch(installation, proxy: proxy)
    try audit(app, installation: installation, proxy: proxy)
    log("桌面启动完成")
}

do {
    try run()
} catch is CancellationError {
    log("用户取消")
    exit(1)
} catch {
    let detail = error.localizedDescription
    log("失败：\(detail.replacingOccurrences(of: "\n", with: " "))")
    if !checkOnly {
        let alert = dialog("Antigravity 代理启动遇到问题", detail + "\n\n诊断日志：\(logURL.path)", style: .warning)
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "在 Finder 中显示日志")
        if alert.runModal() == .alertSecondButtonReturn {
            workspace.activateFileViewerSelecting([logURL])
        }
    }
    exit(1)
}
