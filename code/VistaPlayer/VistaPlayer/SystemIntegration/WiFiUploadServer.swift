import Combine
import Foundation
import Network

/// Wi-Fi 上传服务（§5/§6，参考 VLC WiFi Sharing）：
/// 局域网内置 HTTP 服务，浏览器打开上传页把媒体文件直传进 App 的
/// Documents 目录（UIFileSharingEnabled，文件 App 可见）。
///
/// 协议刻意从简：上传用 raw body（POST /upload?folder=&name=），
/// 不解析 multipart，大文件边收边写盘、不占内存。
@MainActor
final class WiFiUploadServer: ObservableObject {

    /// 持久化开关（§7）：开启过则下次启动/回前台自动恢复服务。
    nonisolated static let enabledKey = "wifiUpload.enabled"
    /// 随机端口与其生成时间（§7）：1111–9999，有效期 12 小时，过期重摇。
    private nonisolated static let portKey = "wifiUpload.port"
    private nonisolated static let portGeneratedAtKey = "wifiUpload.portGeneratedAt"
    private nonisolated static let portValidity: TimeInterval = 12 * 3600

    @Published private(set) var isRunning = false
    /// 浏览器访问地址（如 http://192.168.1.5:8080）。
    @Published private(set) var address: String?
    @Published private(set) var lastError: String?

    /// 当前会话的安全码（4 位纯数字）：每次启动重新生成。
    /// 在 listener 接受连接前写入、之后只读，故用 unsafe 免除 actor 跳跃。
    nonisolated(unsafe) private(set) var securityCode = ""

    /// 当前应使用的端口：有效期内复用持久化值，过期/缺失则重摇并持久化。
    /// forceNew 用于端口被占用等失败后的重试。
    nonisolated static func currentPort(forceNew: Bool = false,
                                       defaults: UserDefaults = .standard,
                                       now: Date = Date()) -> UInt16 {
        let stored = defaults.integer(forKey: portKey)
        let generatedAt = defaults.object(forKey: portGeneratedAtKey) as? Date ?? .distantPast
        let expired = now.timeIntervalSince(generatedAt) >= portValidity
        if forceNew || expired || !(1111...9999).contains(stored) {
            let fresh = UInt16.random(in: 1111...9999)
            defaults.set(Int(fresh), forKey: portKey)
            defaults.set(now, forKey: portGeneratedAtKey)
            return fresh
        }
        return UInt16(stored)
    }

    /// 校验浏览器提交的安全码。
    nonisolated func isValidCode(_ code: String) -> Bool {
        !code.isEmpty && code == securityCode
    }

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "wifiUpload.connections", attributes: .concurrent)
    /// 上传根目录（依赖注入以便测试）。
    private let rootDirectory: URL
    /// 端口被占用时的连续重试次数（上限 3，每次换新随机端口）。
    private var startAttempts = 0

    init(rootDirectory: URL? = nil) {
        self.rootDirectory = rootDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// 开关切换：记录偏好并启动/停止。
    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled { start() } else { stop() }
    }

    /// 启动时/回前台调用：仅当用户开启过才恢复。
    func restoreIfNeeded() {
        if isEnabled, !isRunning { start() }
    }

    func start() {
        guard listener == nil else { return }
        // 每次启动生成新的 4 位安全码（先于任何连接可读）。
        securityCode = String(format: "%04d", Int.random(in: 0...9999))
        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.currentPort())!)
            self.listener = listener
            // 新连接处理跑在后台队列（NWConnection 回调线程外转发）。
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.lastError = nil
                        self.startAttempts = 0
                        let port = listener.port?.rawValue ?? 0
                        if let ip = Self.wiFiIPv4Address() {
                            self.address = "http://\(ip):\(port)"
                        } else {
                            self.address = "http://<本机 IP>:\(port)"
                        }
                    case .failed(let error):
                        self.isRunning = false
                        self.address = nil
                        self.listener = nil
                        // 端口占用等失败：换新随机端口重试，最多 3 次。
                        self.startAttempts += 1
                        if self.startAttempts <= 3 {
                            _ = Self.currentPort(forceNew: true)
                            self.start()
                        } else {
                            self.startAttempts = 0
                            self.lastError = error.localizedDescription
                        }
                    default:
                        break
                    }
                }
            }
            listener.start(queue: queue)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        address = nil
        securityCode = ""
    }

    // MARK: - 连接处理（后台队列）

    private nonisolated func handleNewConnection(_ connection: NWConnection) {
        let session = UploadSession(connection: connection, owner: self)
        session.start(on: queue)
    }

    /// 目标路径：rootDirectory/subpath/name，重名自动加序号；目录不存在则创建。
    nonisolated func destinationURL(subpath: String, name: String) throws -> URL {
        let directory = resolve(subpath)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileName = Self.sanitizeComponent(name)
        var candidate = directory.appendingPathComponent(fileName)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let stem = (fileName as NSString).deletingPathExtension
            let ext = (fileName as NSString).pathExtension
            let renamed = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(renamed)
            counter += 1
        }
        return candidate
    }

    /// 目录内容（上传页列表）：文件夹在前，按名称排序。
    nonisolated func items(at subpath: String) -> [[String: Any]] {
        let directory = resolve(subpath)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles])) ?? []
        return urls.map { url -> [String: Any] in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? false
            return [
                "name": url.lastPathComponent,
                "dir": isDirectory,
                "size": isDirectory ? 0 : (values?.fileSize ?? 0),
            ]
        }
        .sorted {
            ($0["dir"] as? Bool) != ($1["dir"] as? Bool)
                ? ($0["dir"] as? Bool) == true
                : ($0["name"] as? String ?? "").localizedStandardCompare($1["name"] as? String ?? "") == .orderedAscending
        }
    }

    /// 新建文件夹（已存在不报错）。
    nonisolated func makeFolder(at subpath: String) throws {
        try FileManager.default.createDirectory(at: resolve(subpath), withIntermediateDirectories: true)
    }

    /// 重命名文件/文件夹（同目录内移动；新名字净化为空时拒绝）。
    nonisolated func rename(at subpath: String, to newName: String) throws {
        let cleanName = Self.sanitizeComponent(newName)
        guard !cleanName.isEmpty else { throw UploadError.badName }
        let source = resolve(subpath)
        let destination = source.deletingLastPathComponent()
            .appendingPathComponent(cleanName)
        try FileManager.default.moveItem(at: source, to: destination)
    }

    /// 删除文件/文件夹（文件夹递归删除；路径校验在路由层完成，根目录不可删）。
    nonisolated func delete(at subpath: String) throws {
        try FileManager.default.removeItem(at: resolve(subpath))
    }

    enum UploadError: Error {
        case badName
    }

    /// 子路径 → 根目录内的安全 URL：逐段净化（剥离分隔符），不可能逃逸出根目录。
    private nonisolated func resolve(_ subpath: String) -> URL {
        Self.sanitizeSubpath(subpath)
            .split(separator: "/")
            .map(String.init)
            .reduce(rootDirectory) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    /// 子路径净化：逐段 strip，丢弃空段，重新以 / 连接。
    nonisolated static func sanitizeSubpath(_ subpath: String) -> String {
        subpath.split(separator: "/")
            .map { sanitizeComponent(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// 防路径穿越：去掉路径分隔符与首尾空白；空/.".." 视为未提供。
    nonisolated static func sanitizeComponent(_ raw: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\")
        let cleaned = raw.components(separatedBy: separators).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        return (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "" : cleaned
    }

    /// 当前 Wi-Fi IPv4 地址（en0）。
    static func wiFiIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(interface.pointee.ifa_flags)
            let addr = interface.pointee.ifa_addr.pointee
            guard String(cString: interface.pointee.ifa_name) == "en0",
                  addr.sa_family == UInt8(AF_INET),
                  (flags & IFF_UP) == IFF_UP else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            var sa = addr
            if getnameinfo(&sa, socklen_t(MemoryLayout<sockaddr_in>.size),
                           &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
