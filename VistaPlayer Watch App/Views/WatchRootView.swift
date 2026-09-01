//
//  WatchRootView.swift
//  VistaPlayer Watch App
//
//  根导航 —— 复刻 iOS 端 RootTabView 语义（TabView + fullScreenCover 播放器）：
//  Tab1「播放」最近播放卡片 / Tab2「媒体库」搜索+过滤+排序 /
//  Tab3「下载」Mac Server / Tab4「设置」
//

import SwiftUI

struct WatchRootView: View {
    @EnvironmentObject var appModel: WatchAppModel

    var body: some View {
        TabView {
            WatchHomeView()
                .tabItem {
                    Label(L("播放"), systemImage: "play.rectangle.on.rectangle")
                }

            WatchLibraryView(preferredFilter: .all)
                .tabItem {
                    Label(L("媒体库"), systemImage: "square.stack.3d.up")
                }

            WatchDownloadListView()
                .tabItem {
                    Label(L("下载"), systemImage: "arrow.down.circle")
                }

            WatchSettingsView()
                .tabItem {
                    Label(L("设置"), systemImage: "gearshape")
                }
        }
        .tabViewStyle(.page)
        .onAppear {
            appModel.refreshLocalFiles()
        }
    }
}
