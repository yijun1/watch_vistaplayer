import Foundation
import MediaSources
import MPVCore

/// MPVCore 的 `MPVStream` ← MediaSources 的 `SMBReadStream` 适配（§5 stream_cb）。
/// 两包协议方法集相同但类型分属不同模块，这里只做纯转发。
/// nonisolated：App target 默认 MainActor 隔离，而 read/seek 由 mpv demux 线程调用，
/// 必须显式脱离主 actor（否则 Swift 6 下是错误）。
nonisolated final class SMBStreamAdapter: MPVStream {

    private let stream: SMBReadStream

    init(stream: SMBReadStream) {
        self.stream = stream
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) -> Int {
        stream.read(into: buffer)
    }

    func seek(to offset: Int64) -> Int64 {
        stream.seek(to: offset)
    }

    var size: Int64? { stream.size }

    func cancel() { stream.cancel() }

    func close() { stream.close() }
}

/// vpsmb URL → `SMBSource.Endpoint` 的线程安全快照（§5 stream_cb 装配）。
///
/// stream_cb 的 open 回调（`MPVStreamRegistry.StreamProvider`）运行在 mpv 的
/// demux 线程上，不能访问 @MainActor 的 `RemoteServerStore`；因此在服务器
/// 增删改时（主线程）整体重建快照，回调只查快照。Endpoint 含 Keychain 密码，
/// 快照重建时一并取好，demux 线程不再触碰 Keychain。
/// nonisolated：App target 默认 MainActor 隔离，此类必须可被任意线程访问（NSLock 保护）。
nonisolated final class SMBEndpointCache: @unchecked Sendable {

    private var endpoints: [String: SMBSource.Endpoint] = [:]
    private let lock = NSLock()

    /// key：host 与 share 均小写——URLComponents 自动小写 host，SMB share 名大小写不敏感。
    private static func key(host: String, share: String) -> String {
        host.lowercased() + "/" + share.lowercased()
    }

    func endpoint(host: String, share: String) -> SMBSource.Endpoint? {
        lock.lock()
        defer { lock.unlock() }
        return endpoints[Self.key(host: host, share: share)]
    }

    /// 全量替换（服务器条数少，每次变更整体重建即可，无需增量）。
    func replace(with newEndpoints: [SMBSource.Endpoint]) {
        lock.lock()
        // 用户可能添加两条 host/share 相同（或仅大小写不同）的 SMB 服务器，
        // uniqueKeysWithValues 遇重复 key 会崩溃，重复时保留首条。
        endpoints = Dictionary(newEndpoints.map {
            (Self.key(host: $0.host, share: $0.share), $0)
        }, uniquingKeysWith: { first, _ in first })
        lock.unlock()
    }
}
