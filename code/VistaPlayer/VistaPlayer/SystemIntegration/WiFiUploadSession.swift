import Foundation
import Network

/// 单条 HTTP 连接的状态机（Wi-Fi 上传，§5）：
/// 读请求行/头部 → 路由 → GET 直接应答；POST /upload 把 body 流式写入目标文件。
/// 每条连接只处理一个请求（Connection: close），浏览器会为多文件各开连接。
/// nonisolated：App target 默认 MainActor 隔离，而本类全部状态只在 NWConnection
/// 串行回调（连接队列）上访问，必须显式脱离主 actor（否则 handleNewConnection
/// 在后台队列创建/启动它时是隔离违规）。
nonisolated final class UploadSession: @unchecked Sendable {

    private enum Route {
        case page
        /// 安全码校验（GET /auth?code=）。
        case auth(code: String)
        /// 目录内容列表（JSON）。
        case list(path: String)
        /// 新建文件夹。
        case makeFolder(path: String)
        /// 重命名（同目录；path 含旧名，to 为新名）。
        case rename(path: String, to: String)
        /// 删除文件/文件夹。
        case delete(path: String)
        case upload(path: String, name: String)
        case notFound
    }

    private let connection: NWConnection
    private weak var owner: WiFiUploadServer?
    /// 自持有：连接存续期间保持 session 存活，cleanup 时打破循环。
    private var retainedSelf: UploadSession?

    private var buffer = Data()
    private var contentLength = 0
    /// 上传落盘状态：非 nil 表示正在接收 body。
    private var bodyHandle: FileHandle?
    private var bodyReceived = 0
    /// 半成品文件路径（写盘失败/客户端断连时删除，避免误留截断文件）。
    private var bodyDestination: URL?

    init(connection: NWConnection, owner: WiFiUploadServer) {
        self.connection = connection
        self.owner = owner
    }

    func start(on queue: DispatchQueue) {
        retainedSelf = self
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.cleanup() }
        }
        connection.start(queue: queue)
        receive()
    }

    // MARK: - 接收循环

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.consume(data) }
            if isComplete || error != nil { self.cleanup() }
        }
    }

    private func consume(_ data: Data) {
        if bodyHandle != nil {
            // body 阶段：直接写盘，收满 contentLength 后应答。
            writeBody(data)
            return
        }
        buffer.append(data)
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            // 头部上限 64KB，超出视为非法请求。
            if buffer.count > 64 * 1024 { respond(status: 431, body: "Header Too Large") }
            else { receive() }
            return
        }
        let headerData = buffer[..<headerEnd.lowerBound]
        buffer.removeSubrange(..<headerEnd.upperBound)
        guard let headerText = String(data: headerData, encoding: .utf8),
              let requestLine = headerText.components(separatedBy: "\r\n").first else {
            respond(status: 400, body: "Bad Request")
            return
        }
        let headers = Self.parseHeaders(headerText)
        contentLength = Int(headers["content-length"] ?? "") ?? 0
        let route = Self.route(for: requestLine)
        // curl/fetch 大 body 前的 100-continue 协商。
        if headers["expect"]?.lowercased().contains("100-continue") == true {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
                            completion: .idempotent)
        }
        switch route {
        case .page:
            respondHTML(Self.uploadPageHTML())
        case .auth(let code):
            if owner?.isValidCode(code) == true {
                respond(status: 200, contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":true}".utf8))
            } else {
                respond(status: 403, contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":false}".utf8))
            }
        case .list(let path):
            guard isAuthorized(requestLine: requestLine) else { return forbidden() }
            let items = owner?.items(at: path) ?? []
            let json = (try? JSONSerialization.data(withJSONObject: items)) ?? Data("[]".utf8)
            respond(status: 200, contentType: "application/json; charset=utf-8", body: json)
        case .makeFolder(let path):
            guard isAuthorized(requestLine: requestLine) else { return forbidden() }
            do {
                try owner?.makeFolder(at: path)
                respond(status: 200, contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":true}".utf8))
            } catch {
                respond(status: 500, body: "Cannot Create Folder")
            }
        case .rename(let path, let newName):
            guard isAuthorized(requestLine: requestLine) else { return forbidden() }
            do {
                try owner?.rename(at: path, to: newName)
                respond(status: 200, contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":true}".utf8))
            } catch {
                respond(status: 500, body: "Cannot Rename")
            }
        case .delete(let path):
            guard isAuthorized(requestLine: requestLine) else { return forbidden() }
            do {
                try owner?.delete(at: path)
                respond(status: 200, contentType: "application/json; charset=utf-8",
                        body: Data("{\"ok\":true}".utf8))
            } catch {
                respond(status: 500, body: "Cannot Delete")
            }
        case .upload(let path, let name):
            guard isAuthorized(requestLine: requestLine) else { return forbidden() }
            beginUpload(path: path, name: name)
        case .notFound:
            respond(status: 404, body: "Not Found")
        }
    }

    /// 受保护接口的安全码校验（query 里的 code 参数）。
    private func isAuthorized(requestLine: String) -> Bool {
        guard let components = URLComponents(string: requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "") else {
            return false
        }
        let code = components.queryItems?.first { $0.name == "code" }?.value ?? ""
        return owner?.isValidCode(code) == true
    }

    private func forbidden() {
        respond(status: 403, contentType: "application/json; charset=utf-8",
                body: Data("{\"ok\":false}".utf8))
    }

    // MARK: - 上传 body 流式写盘

    private func beginUpload(path: String, name: String) {
        guard contentLength > 0, let owner else {
            respond(status: 400, body: "Empty Upload")
            return
        }
        do {
            let destination = try owner.destinationURL(subpath: path, name: name)
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            bodyHandle = try FileHandle(forWritingTo: destination)
            bodyDestination = destination
        } catch {
            respond(status: 500, body: "Cannot Write File")
            return
        }
        if !buffer.isEmpty {
            let pending = buffer
            buffer.removeAll()
            writeBody(pending)
        } else {
            receive()
        }
    }

    private func writeBody(_ data: Data) {
        let remaining = contentLength - bodyReceived
        let chunk = data.prefix(remaining)
        do {
            try bodyHandle?.write(contentsOf: chunk)
        } catch {
            // 写盘失败（磁盘满等）：删除半成品并如实报错，
            // 吞错回 200 会让浏览器端显示成功而落盘的是截断文件。
            failUpload(status: 507, message: "Write Failed")
            return
        }
        bodyReceived += chunk.count
        if bodyReceived >= contentLength {
            try? bodyHandle?.close()
            bodyHandle = nil
            bodyDestination = nil
            // respond 的发送完成回调里已做 cleanup，不要再立即 cancel。
            respond(status: 200, contentType: "application/json; charset=utf-8",
                    body: Data("{\"ok\":true}".utf8))
        } else {
            receive()
        }
    }

    /// 上传失败收尾：关句柄、删半成品文件、回错误状态。
    private func failUpload(status: Int, message: String) {
        try? bodyHandle?.close()
        bodyHandle = nil
        if let destination = bodyDestination {
            try? FileManager.default.removeItem(at: destination)
            bodyDestination = nil
        }
        respond(status: status, body: message)
    }

    // MARK: - 应答

    private func respondHTML(_ html: String) {
        respond(status: 200, contentType: "text/html; charset=utf-8", body: Data(html.utf8))
    }

    private func respond(status: Int, body: String) {
        respond(status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
    }

    private func respond(status: Int, contentType: String, body: Data) {
        let reason = Self.reasonPhrase(for: status)
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage,
                        isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.cleanup()
        })
    }

    private func cleanup() {
        try? bodyHandle?.close()
        bodyHandle = nil
        // 客户端中途断连等未完成上传：删除半成品文件，避免与完整文件混淆。
        if bodyReceived < contentLength, let bodyDestination {
            try? FileManager.default.removeItem(at: bodyDestination)
        }
        bodyDestination = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        retainedSelf = nil
    }

    // MARK: - 解析

    private static func parseHeaders(_ headerText: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return headers
    }

    private static func route(for requestLine: String) -> Route {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return .notFound }
        let method = String(parts[0]).uppercased()
        guard let components = URLComponents(string: String(parts[1])) else { return .notFound }
        // 重复 query 参数取首个：uniqueKeysWithValues 遇重复 key 会 precondition 崩溃，
        // 而请求来自局域网任意客户端，不能信任其格式。
        let query = Dictionary(components.queryItems?.map {
            ($0.name, $0.value ?? "")
        } ?? [], uniquingKeysWith: { first, _ in first })
        switch (method, components.path) {
        case ("GET", "/"):
            return .page
        case ("GET", "/auth"):
            return .auth(code: query["code"] ?? "")
        case ("GET", "/list"):
            return .list(path: query["path"] ?? "")
        case ("POST", "/mkdir"):
            let path = query["path"] ?? ""
            guard !WiFiUploadServer.sanitizeSubpath(path).isEmpty else { return .notFound }
            return .makeFolder(path: path)
        case ("POST", "/rename"):
            let path = query["path"] ?? ""
            // 根目录（空路径）不可重命名/删除。
            guard !WiFiUploadServer.sanitizeSubpath(path).isEmpty else { return .notFound }
            return .rename(path: path, to: query["to"] ?? "")
        case ("POST", "/delete"):
            let path = query["path"] ?? ""
            guard !WiFiUploadServer.sanitizeSubpath(path).isEmpty else { return .notFound }
            return .delete(path: path)
        case ("POST", "/upload"):
            let name = query["name"] ?? ""
            guard !WiFiUploadServer.sanitizeComponent(name).isEmpty else { return .notFound }
            return .upload(path: query["path"] ?? "", name: name)
        default:
            return .notFound
        }
    }

    private static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        default: return "OK"
        }
    }

    // MARK: - 上传页

    /// 上传页（zFuse WiFi 传输风）：窗口拖拽 + 上传/新建文件夹/刷新按钮 +
    /// 当前目录列表（点文件夹进入）+ 并发上传队列（3 路，提升多文件吞吐）。
    /// 上传走 raw body fetch（避开 multipart 解析，服务端流式写盘）。
    static func uploadPageHTML() -> String {
        """
        <!doctype html>
        <html lang="zh">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>VistaPlayer</title>
        <style>
        * { box-sizing: border-box; }
        body { background:#000; color:#fff; font-family:-apple-system,sans-serif; margin:0; padding:24px; }
        body.drag::after { content:'松开以上传到当前文件夹'; position:fixed; inset:12px;
          border:3px dashed #ff8a00; border-radius:16px; background:rgba(255,138,0,.12);
          display:flex; align-items:center; justify-content:center; font-size:20px;
          color:#ff8a00; pointer-events:none; z-index:10; }
        h1 { font-size:24px; margin:0 0 8px; }
        .hint { color:#999; font-size:14px; margin:0 0 20px; }
        .toolbar { display:flex; gap:10px; margin-bottom:16px; }
        button { padding:9px 16px; border:0; border-radius:8px; font-size:14px;
          font-weight:600; cursor:pointer; color:#fff; }
        .blue { background:#2f6fd6; } .green { background:#4a9e3f; }
        .gray { background:#333; margin-left:auto; }
        #crumb { color:#999; font-size:13px; margin-bottom:8px; font-family:monospace; }
        ul { list-style:none; padding:0; margin:0; }
        li { display:flex; align-items:center; gap:10px; padding:11px 12px;
          background:#1c1c1c; border-radius:8px; margin-bottom:6px; font-size:15px; }
        li.dir { cursor:pointer; } li.dir:hover { background:#2a2a2a; }
        li .size { margin-left:auto; color:#888; font-size:13px; }
        #files li > span:first-child { flex:1; word-break:break-all; }
        li.up { font-size:13px; } li.done { color:#7dff8a; } li.fail { color:#ff7d7d; }
        .bar { flex:1; height:4px; background:#333; border-radius:2px; overflow:hidden; }
        .bar i { display:block; height:100%; width:0; background:#ff8a00; }
        .iconbtn { padding:4px 8px; font-size:14px; background:#333; border-radius:6px; }
        .empty { color:#666; text-align:center; padding:32px 0; font-size:14px; }
        #uploads { margin-top:20px; }
        #uploads h2 { font-size:14px; color:#999; font-weight:500; }
        #gate { max-width:320px; margin:80px auto; text-align:center; }
        #codeInput { width:100%; padding:12px; border-radius:8px; border:1px solid #444;
          background:#1c1c1c; color:#fff; font-size:28px; text-align:center;
          letter-spacing:12px; font-family:monospace; }
        #gate button { margin-top:16px; width:100%; padding:12px; font-size:16px; }
        .error { color:#ff7d7d; font-size:14px; }
        </style>
        </head>
        <body>
        <div id="gate" hidden>
          <h1>VistaPlayer</h1>
          <p class="hint">输入手机上显示的 4 位安全码</p>
          <input id="codeInput" type="tel" inputmode="numeric" pattern="[0-9]*"
                 maxlength="4" placeholder="0000" autocomplete="off">
          <p id="gateError" class="error" hidden>安全码错误，请重试</p>
          <button class="blue" id="authBtn">验证</button>
        </div>
        <div id="main" hidden>
        <h1>VistaPlayer</h1>
        <p class="hint">拖拽文件到这个窗口或者使用「上传文件…」按钮上传新文件</p>
        <div class="toolbar">
          <button class="blue" id="pickBtn">⬆ 上传文件…</button>
          <button class="green" id="mkdirBtn">📁 新建文件夹…</button>
          <button class="gray" id="refreshBtn">⟳ 刷新</button>
        </div>
        <div id="crumb">/</div>
        <ul id="files"></ul>
        <div id="uploads"></div>
        <input id="picker" type="file" multiple hidden>
        </div>
        <script>
        let path = '';
        let code = localStorage.getItem('vp_code') || '';
        const enc = encodeURIComponent;

        // 安全码验证门：未验证只显示输入框，验证通过才显示主界面。
        function showGate() {
          document.getElementById('gate').hidden = false;
          document.getElementById('main').hidden = true;
        }
        function showMain() {
          document.getElementById('gate').hidden = true;
          document.getElementById('main').hidden = false;
          loadList();
        }
        async function tryAuth(c) {
          try {
            const r = await fetch('/auth?code=' + enc(c));
            return r.status === 200;
          } catch (e) { return false; }
        }
        document.getElementById('authBtn').onclick = async () => {
          const c = document.getElementById('codeInput').value.trim();
          if (await tryAuth(c)) {
            code = c;
            localStorage.setItem('vp_code', c);
            showMain();
          } else {
            document.getElementById('gateError').hidden = false;
          }
        };

        // 受保护接口统一带 code；403 时退回验证门。
        async function api(url, options) {
          const sep = url.includes('?') ? '&' : '?';
          const r = await fetch(url + sep + 'code=' + enc(code), options);
          if (r.status === 403) showGate();
          return r;
        }

        function join(base, name) { return base ? base + '/' + name : name; }

        function fmtSize(bytes) {
          if (bytes == null) return '';
          const units = ['B','KB','MB','GB','TB']; let i = 0, n = bytes;
          while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
          return n.toFixed(n >= 100 || i === 0 ? 0 : 1) + ' ' + units[i];
        }

        async function loadList() {
          document.getElementById('crumb').textContent = '/' + path;
          const ul = document.getElementById('files');
          ul.textContent = '';
          const r = await api('/list?path=' + enc(path));
          if (r.status !== 200) return;
          const items = await r.json();
          if (path) {
            const up = document.createElement('li');
            up.className = 'dir'; up.textContent = '📁 ..';
            up.onclick = () => { path = path.split('/').slice(0, -1).join('/'); loadList(); };
            ul.appendChild(up);
          }
          if (!items.length && !path) {
            const d = document.createElement('div');
            d.className = 'empty'; d.textContent = '空文件夹';
            ul.appendChild(d);
          }
          for (const it of items) {
            const li = document.createElement('li');
            const name = document.createElement('span');
            name.textContent = (it.dir ? '📁 ' : '🎬 ') + it.name;
            li.appendChild(name);
            if (it.dir) {
              li.className = 'dir';
              li.onclick = () => { path = join(path, it.name); loadList(); };
            } else {
              const size = document.createElement('span');
              size.className = 'size'; size.textContent = fmtSize(it.size);
              li.appendChild(size);
            }
            // 重命名 / 删除
            const rn = document.createElement('button');
            rn.className = 'iconbtn'; rn.textContent = '✏️'; rn.title = '重命名';
            rn.onclick = e => { e.stopPropagation(); renameItem(it.name); };
            const del = document.createElement('button');
            del.className = 'iconbtn'; del.textContent = '🗑'; del.title = '删除';
            del.onclick = e => { e.stopPropagation(); deleteItem(it.name); };
            li.append(rn, del);
            ul.appendChild(li);
          }
        }

        async function renameItem(name) {
          const to = prompt('重命名为', name);
          if (!to || !to.trim() || to.trim() === name) return;
          await api('/rename?path=' + enc(join(path, name)) + '&to=' + enc(to.trim()),
                    { method: 'POST' });
          loadList();
        }

        async function deleteItem(name) {
          if (!confirm('确定删除「' + name + '」？文件夹会连同内容一起删除。')) return;
          await api('/delete?path=' + enc(join(path, name)), { method: 'POST' });
          loadList();
        }

        async function mkdir() {
          const name = prompt('新建文件夹名称');
          if (!name || !name.trim()) return;
          await api('/mkdir?path=' + enc(join(path, name.trim())), { method: 'POST' });
          loadList();
        }

        // 并发上传队列（3 路并行，兼顾吞吐与稳定）。
        const queue = []; let active = 0;
        function enqueue(files) {
          for (const f of files) queue.push(f);
          pump();
        }
        function pump() {
          while (active < 3 && queue.length) {
            active++;
            uploadOne(queue.shift()).finally(() => { active--; pump(); });
          }
        }
        function uploadOne(file) {
          return new Promise(resolve => {
            const box = document.getElementById('uploads');
            if (!box.firstChild) {
              const h = document.createElement('h2');
              h.textContent = '上传队列';
              box.appendChild(h);
            }
            const li = document.createElement('li');
            li.className = 'up';
            const label = document.createElement('span');
            label.textContent = file.name;
            const bar = document.createElement('span');
            bar.className = 'bar'; bar.innerHTML = '<i></i>';
            const pct = document.createElement('span');
            pct.textContent = '0%';
            li.append(label, bar, pct);
            box.appendChild(li);
            const x = new XMLHttpRequest();
            x.open('POST', '/upload?path=' + enc(path) + '&name=' + enc(file.name) +
                   '&code=' + enc(code));
            x.upload.onprogress = e => {
              if (!e.lengthComputable) return;
              const p = Math.round(e.loaded / e.total * 100);
              bar.firstChild.style.width = p + '%';
              pct.textContent = p + '%';
            };
            x.onload = () => {
              if (x.status === 403) { showGate(); }
              const ok = x.status === 200;
              li.className = ok ? 'up done' : 'up fail';
              pct.textContent = ok ? '✓ 完成' : '✗ 失败';
              loadList();
              resolve();
            };
            x.onerror = () => { li.className = 'up fail'; pct.textContent = '✗ 失败'; resolve(); };
            x.send(file);
          });
        }

        document.getElementById('pickBtn').onclick = () =>
          document.getElementById('picker').click();
        document.getElementById('picker').onchange = e => {
          enqueue(e.target.files); e.target.value = '';
        };
        document.getElementById('mkdirBtn').onclick = mkdir;
        document.getElementById('refreshBtn').onclick = loadList;

        // 整窗口拖拽。
        let dragDepth = 0;
        window.addEventListener('dragenter', e => { e.preventDefault(); dragDepth++; document.body.classList.add('drag'); });
        window.addEventListener('dragover', e => e.preventDefault());
        window.addEventListener('dragleave', e => { e.preventDefault(); if (--dragDepth <= 0) { dragDepth = 0; document.body.classList.remove('drag'); } });
        window.addEventListener('drop', e => {
          e.preventDefault(); dragDepth = 0;
          document.body.classList.remove('drag');
          if (e.dataTransfer.files.length) enqueue(e.dataTransfer.files);
        });

        // 进入页面：本地存的安全码先验一次，通过则直接进入主界面。
        (async () => {
          if (code && await tryAuth(code)) showMain(); else showGate();
        })();
        </script>
        </body>
        </html>
        """
    }
}
