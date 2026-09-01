#!/usr/bin/env python3
"""
VistaPlayer Mac HTTP Server —— 配套服务端

启动：
    python3 vistaplayer-server.py ~/Movies --port 8000

功能：
  1. 标准静态文件服务（python3 -m http.server 行为）
  2. /api/files —— 返回 JSON 格式文件列表（Watch App 直接消费）
  3. / —— web UI（简单的文件浏览页面）

使用方法：
  1. 在 Mac 上运行此脚本
  2. 脚本会自动检测本机 IP（192.168.x.x）
  3. 在 Apple Watch 的 VistaPlayer → 设置页输入 IP 和端口
  4. 在 Apple Watch 的 VistaPlayer → 下载页扫描 → 下载 → 播放
"""

import argparse
import json
import mimetypes
import os
import socket
import sys
from http.server import HTTPServer, SimpleHTTPRequestHandler
from pathlib import Path
from urllib.parse import unquote


# VistaPlayer 支持的媒体文件扩展名（AVPlayer 原生）
VIDEO_EXTENSIONS = {".mp4", ".m4v", ".mov", ".3gp"}
AUDIO_EXTENSIONS = {".mp3", ".m4a", ".aac", ".wav", ".m4b"}

# 可以尝试但非原生的格式（提示转码）
EXTENDED_VIDEO_EXTENSIONS = {".mkv", ".avi", ".flv", ".webm", ".ts", ".m2ts", ".vob"}
EXTENDED_AUDIO_EXTENSIONS = {".flac", ".ogg", ".opus", ".wma", ".ape"}

# 着陆页统计用：全部媒体扩展名
ALL_MEDIA_EXTENSIONS = (VIDEO_EXTENSIONS | AUDIO_EXTENSIONS
                        | EXTENDED_VIDEO_EXTENSIONS | EXTENDED_AUDIO_EXTENSIONS)


def get_local_ip() -> str:
    """获取本机局域网 IP"""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


class VistaPlayerHandler(SimpleHTTPRequestHandler):
    """增强版 HTTP Request Handler，支持 JSON API"""

    def __init__(self, *args, directory=None, **kwargs):
        self.root_dir = Path(directory or os.getcwd())
        super().__init__(*args, directory=str(self.root_dir), **kwargs)

    def do_GET(self):
        # JSON API：文件列表
        if self.path.startswith("/api/files"):
            self.serve_api_files()
            return
        
        # API 服务器信息
        if self.path.startswith("/api/server"):
            self.serve_api_server()
            return
        
        # 根路径返回说明页
        if self.path == "/" or self.path == "":
            self.serve_landing_page()
            return
        
        # 其他：标准静态文件服务
        super().do_GET()

    # ---- API Endpoints ----

    def serve_api_files(self):
        """返回 JSON 格式文件列表"""
        query_path = self.path.split("?")[0]  # 去掉 query params

        # 如果是 /api/files，列出根目录
        relative = ""
        if query_path.startswith("/api/files/"):
            # URL 解码（客户端按 percent-encoding 编码中文/空格文件名）
            relative = unquote(query_path[len("/api/files/"):])

        target_dir = (self.root_dir / relative).resolve()
        # 路径穿越防护：解析后的绝对路径必须仍在根目录内
        root_resolved = self.root_dir.resolve()
        if target_dir != root_resolved and root_resolved not in target_dir.parents:
            self.send_json({"error": "Forbidden"}, status=403)
            return
        if not target_dir.is_dir():
            self.send_json({"error": "Not a directory"}, status=404)
            return

        items = []
        try:
            for entry in sorted(target_dir.iterdir()):
                if entry.name.startswith("."):
                    continue  # 跳过隐藏文件

                stat = entry.stat()
                is_dir = entry.is_dir()
                ext = entry.suffix.lower()

                item = {
                    "name": entry.name,
                    "path": f"/{relative}/{entry.name}" if relative else f"/{entry.name}",
                    "isDirectory": is_dir,
                }

                if not is_dir:
                    item["size"] = stat.st_size
                    item["modifiedAt"] = int(stat.st_mtime)
                    item["mediaType"] = (
                        "video" if ext in VIDEO_EXTENSIONS or ext in EXTENDED_VIDEO_EXTENSIONS else
                        "audio" if ext in AUDIO_EXTENSIONS or ext in EXTENDED_AUDIO_EXTENSIONS else
                        "unknown"
                    )

                items.append(item)
        except PermissionError:
            self.send_json({"error": "Permission denied"}, status=403)
            return

        self.send_json({"path": f"/{relative}", "items": items})

    def serve_api_server(self):
        """返回服务器信息"""
        self.send_json({
            "server": "VistaPlayer",
            "version": "1.0",
            "root": str(self.root_dir),
            "filesApi": "/api/files",
        })

    def send_json(self, data, status=200):
        """发送 JSON 响应"""
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    # ---- Landing Page ----

    def serve_landing_page(self):
        """返回简单的说明页"""
        media_count = sum(
            1 for f in self.root_dir.rglob("*")
            if f.suffix.lower() in ALL_MEDIA_EXTENSIONS and f.is_file()
        )
        total_size = sum(
            f.stat().st_size for f in self.root_dir.rglob("*")
            if f.suffix.lower() in ALL_MEDIA_EXTENSIONS and f.is_file()
        )
        
        html = f"""<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>VistaPlayer Server</title>
<style>
body {{ font-family: -apple-system, sans-serif; max-width: 600px; margin: 40px auto; padding: 0 20px; }}
h1 {{ color: #FF8A00; }}
.card {{ background: #f5f5f5; padding: 16px; border-radius: 8px; margin: 16px 0; }}
code {{ background: #e0e0e0; padding: 2px 6px; border-radius: 4px; }}
.api {{ font-family: monospace; }}
</style></head>
<body>
<h1>🟢 VistaPlayer Server 运行中</h1>
<div class="card">
<p><strong>服务目录：</strong><code>{self.root_dir}</code></p>
<p><strong>媒体文件数：</strong>{media_count} 个</p>
<p><strong>总大小：</strong>{total_size / 1024 / 1024:.1f} MB</p>
</div>
<h2>📱 Apple Watch 连接</h2>
<div class="card">
<p>在 Apple Watch 上打开 VistaPlayer → 设置页</p>
<p>输入 Mac 的 IP 地址：<code>{get_local_ip()}</code></p>
<p>端口：<code>{self.server.server_port}</code></p>
</div>
<h2>🔗 API 示例</h2>
<div class="card">
<p class="api">GET /api/files — 文件列表 (JSON)</p>
<p class="api">GET /api/server — 服务器信息</p>
<p class="api">GET /文件路径.mp4 — 直接下载</p>
</div>
</body></html>"""
        
        body = html.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        """美化日志"""
        print(f"[{self.log_date_time_string()}] {args[0]}")


def main():
    parser = argparse.ArgumentParser(
        description="VistaPlayer Mac HTTP Server — 为 Apple Watch 提供视频文件"
    )
    parser.add_argument(
        "directory",
        nargs="?",
        default="~/Movies",
        help="媒体文件目录（默认: ~/Movies）"
    )
    parser.add_argument(
        "--port", "-p",
        type=int,
        default=8000,
        help="监听端口（默认: 8000）"
    )
    parser.add_argument(
        "--host",
        default="0.0.0.0",
        help="监听地址（默认: 0.0.0.0 所有网卡）"
    )
    
    args = parser.parse_args()
    
    # 展开 ~ 和相对路径
    media_dir = Path(args.directory).expanduser().resolve()
    if not media_dir.exists():
        print(f"❌ 目录不存在：{media_dir}")
        media_dir.mkdir(parents=True, exist_ok=True)
        print(f"✅ 已创建目录：{media_dir}")
    
    local_ip = get_local_ip()
    
    print("\n" + "=" * 60)
    print("  🟢 VistaPlayer Mac HTTP Server")
    print("=" * 60)
    print(f"  📁 媒体目录:  {media_dir}")
    print(f"  🌐 本机 IP:   {local_ip}")
    print(f"  🔌 端口:      {args.port}")
    print(f"  📱 Watch 连接: http://{local_ip}:{args.port}")
    print("=" * 60)
    print(f"  ⌨️  Ctrl+C 停止\n")
    
    # 启动服务器
    try:
        handler = lambda *a, **kw: VistaPlayerHandler(*a, directory=str(media_dir), **kw)
        server = HTTPServer((args.host, args.port), handler)
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n\n🛑 服务器已停止")
    except PermissionError:
        print(f"\n❌ 端口 {args.port} 被占用或权限不足")
        print(f"   尝试用其他端口：python3 vistaplayer-server.py --port 8080")
        sys.exit(1)
    except OSError as e:
        print(f"\n❌ 启动失败：{e}")
        sys.exit(1)


if __name__ == "__main__":
    main()
