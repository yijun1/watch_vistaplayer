//
//  WatchLanguageView.swift
//  VistaPlayer Watch App
//
//  界面语言选择列表（跟随系统 + 50 种语言）
//

import SwiftUI

struct WatchLanguageView: View {
    @EnvironmentObject private var settings: WatchAppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(WatchAppLanguage.allCases) { language in
            Button {
                settings.appLanguage = language
                dismiss()
            } label: {
                HStack {
                    Text(language == .system ? L("跟随系统") : language.nativeName)
                        .foregroundStyle(.primary)
                    Spacer()
                    if settings.appLanguage == language {
                        Image(systemName: "checkmark")
                            .foregroundStyle(WatchTheme.accent)
                            .font(.body.weight(.semibold))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .navigationTitle(L("语言"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
