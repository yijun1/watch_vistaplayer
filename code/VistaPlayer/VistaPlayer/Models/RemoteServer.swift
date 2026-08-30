import Combine
import Foundation
import MediaSources

/// 已保存的远端服务器（§5 SMB/WebDAV）：UserDefaults 持久化元数据，
/// 密码单独存 Keychain（`RemoteServerStore.passwordKey(for:)`）。
struct RemoteServer: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case smb
        case webdav
    }

    var id: UUID
    var kind: Kind
    /// 用户可读的显示名（缺省用 host）。
    var name: String
    var host: String
    var port: Int
    /// SMB 为 share 名；WebDAV 为服务器根路径（如 /dav）。
    var rootPath: String
    var username: String

    init(id: UUID = UUID(), kind: Kind, name: String = "", host: String, port: Int, rootPath: String, username: String = "") {
        self.id = id
        self.kind = kind
        self.name = name
        self.host = host
        self.port = port
        self.rootPath = rootPath
        self.username = username
    }

    var displayName: String { name.isEmpty ? host : name }

    /// 默认端口：SMB 445，WebDAV 按 scheme（http 80 / https 443，表单里用 5005 等自定义也常见，由用户填）。
    static func defaultPort(for kind: Kind) -> Int {
        switch kind {
        case .smb: return 445
        case .webdav: return 443
        }
    }
}

/// 服务器集合的持久化与 MediaSource 装配（App 层组合点，§2 架构图的基础设施行）。
@MainActor
final class RemoteServerStore: ObservableObject {

    @Published private(set) var servers: [RemoteServer] = []

    private static let defaultsKey = "remoteServers"
    private let keychain = KeychainHelper(service: "com.nuanyue.ios.VistaPlayer.servers")

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([RemoteServer].self, from: data) {
            servers = decoded
        }
    }

    /// 新增/更新服务器；password 非空时写入 Keychain（空则保留旧值）。
    func save(_ server: RemoteServer, password: String) {
        if !password.isEmpty {
            try? keychain.save(password, account: server.id.uuidString)
        }
        var all = servers
        if let index = all.firstIndex(where: { $0.id == server.id }) {
            all[index] = server
        } else {
            all.append(server)
        }
        persist(all)
    }

    func remove(_ server: RemoteServer) {
        try? keychain.delete(account: server.id.uuidString)
        persist(servers.filter { $0.id != server.id })
    }

    func password(for server: RemoteServer) -> String {
        (try? keychain.read(account: server.id.uuidString)) ?? ""
    }

    /// 服务器 → MediaSource 实例（每次新建，连接按操作独立，见各源实现）。
    /// 返回 nil：host/rootPath 为用户自由输入，无法构成合法 URL 时不应崩溃。
    func makeSource(for server: RemoteServer) -> (any MediaSource)? {
        let credentials = server.username.isEmpty ? nil : SourceCredentials(
            username: server.username,
            password: password(for: server)
        )
        switch server.kind {
        case .smb:
            return SMBSource(
                endpoint: SMBSource.Endpoint(
                    host: server.host,
                    share: server.rootPath,
                    port: server.port,
                    credentials: credentials
                ),
                displayName: server.displayName
            )
        case .webdav:
            let scheme = server.port == 443 ? "https" : "http"
            guard let baseURL = URL(string: "\(scheme)://\(server.host):\(server.port)\(server.rootPath)") else {
                return nil
            }
            return WebDAVSource(
                endpoint: WebDAVSource.Endpoint(baseURL: baseURL, credentials: credentials),
                displayName: server.displayName
            )
        }
    }

    /// stream_cb open 回调用：按 vpsmb URL 反查已保存的 SMB 服务器。
    func smbServer(host: String, share: String) -> RemoteServer? {
        servers.first {
            $0.kind == .smb
                && $0.host.caseInsensitiveCompare(host) == .orderedSame
                && $0.rootPath == share
        }
    }

    private func persist(_ all: [RemoteServer]) {
        servers = all
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
