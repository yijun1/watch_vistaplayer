//
//  WatchSettingsView.swift
//  VistaPlayer Watch App
//
//  设置页：Mac Server 地址（直接输入）+ 存储管理 + 播放偏好 + 界面语言
//

import SwiftUI

struct WatchSettingsView: View {
    @EnvironmentObject var appModel: WatchAppModel
    @EnvironmentObject private var settings: WatchAppSettings
    @State private var showingClearCacheConfirm = false
    
    var body: some View {
        NavigationStack {
            List {
                // Mac Server 配置 —— 直接在 List 里输入
                Section {
                    // IP 地址输入
                    HStack {
                        Text("IP")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("192.168.1.126", text: Binding(
                            get: { settings.macServerHost },
                            set: { settings.macServerHost = $0 }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }

                    // 端口输入
                    HStack {
                        Text(L("端口"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("8000", text: Binding(
                            get: { String(settings.macServerPort) },
                            set: { newValue in
                                let trimmed = newValue.filter { $0.isNumber }
                                if let port = Int(trimmed), port > 0, port <= 65535 {
                                    settings.macServerPort = port
                                }
                            }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }

                    // 当前完整 URL 预览
                    if let url = settings.macServerURL {
                        Text(url.absoluteString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    // 清空缓存
                    Button {
                        showingClearCacheConfirm = true
                    } label: {
                        Label(L("清空缓存"), systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Mac Server")
                } footer: {
                    Text(L("Mac 上运行: python3 vistaplayer-server.py ~/Movies --port 8000"))
                        .font(.caption2)
                }
                
                // 存储
                Section {
                    storageRow

                    Toggle(L("播放后自动清理"), isOn: Binding(
                        get: { settings.autoCleanupAfterPlay },
                        set: { settings.autoCleanupAfterPlay = $0 }
                    ))

                    Picker(L("存储配额"), selection: Binding(
                        get: { settings.storageQuotaGB },
                        set: { settings.storageQuotaGB = $0 }
                    )) {
                        Text("500 MB").tag(0.5)
                        Text("1 GB").tag(1.0)
                        Text("2 GB").tag(2.0)
                    }
                } header: {
                    Text(L("存储"))
                }

                // 播放
                Section {
                    Picker(L("默认倍速"), selection: Binding(
                        get: { settings.defaultPlaybackRate },
                        set: { settings.defaultPlaybackRate = $0 }
                    )) {
                        Text("0.5x").tag(0.5)
                        Text("0.75x").tag(0.75)
                        Text("1.0x").tag(1.0)
                        Text("1.25x").tag(1.25)
                        Text("1.5x").tag(1.5)
                        Text("2.0x").tag(2.0)
                    }

                    Toggle(L("后台音频"), isOn: Binding(
                        get: { settings.backgroundAudioEnabled },
                        set: { settings.backgroundAudioEnabled = $0 }
                    ))
                } header: {
                    Text(L("播放"))
                }

                // 通用 —— 界面语言
                Section {
                    NavigationLink {
                        WatchLanguageView()
                    } label: {
                        HStack {
                            Text(L("语言"))
                            Spacer()
                            Text(settings.appLanguage.displayName)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } header: {
                    Text(L("通用"))
                }

                // 关于
                Section {
                    HStack {
                        Text(L("版本"))
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(L("关于"))
                }
            }
            .navigationTitle(L("设置"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(L("清空缓存？"), isPresented: $showingClearCacheConfirm) {
                Button(L("清空"), role: .destructive) {
                    appModel.storage.deleteTmpFiles()
                    appModel.refreshLocalFiles()
                }
                Button(L("取消"), role: .cancel) {}
            } message: {
                Text(L("所有临时下载文件将被删除"))
            }
        }
    }

    // MARK: - Storage Row

    private var storageRow: some View {
        let quotaBytes = UInt64(settings.storageQuotaGB * 1_000_000_000)
        let usage = appModel.storage.currentUsage()
        let percent = quotaBytes > 0 ? Double(usage) / Double(quotaBytes) : 0

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "internaldrive")
                    .foregroundStyle(.orange)
                Text(L("存储"))
                Spacer()
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(usage), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(quotaBytes), countStyle: .file))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            
            ProgressView(value: min(percent, 1.0))
                .tint(percent > 0.8 ? .red : (percent > 0.6 ? .orange : .orange))
        }
    }
}
