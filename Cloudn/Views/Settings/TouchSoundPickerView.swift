// Cloudn · SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// 触控音效选择：点一个试听一声，打勾的是当前用的
struct TouchSoundPickerView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        List {
            ForEach(TouchSound.allCases) { sound in
                Button {
                    settings.touchSoundName = sound.rawValue
                    TouchFeedback.shared.previewSound(named: sound.rawValue, volume: settings.touchSoundVolume)
                } label: {
                    HStack {
                        Text(sound.displayName).foregroundStyle(Color.ink)
                        Spacer()
                        if settings.touchSoundName == sound.rawValue {
                            IconView(.checkCircle, size: 18).foregroundStyle(Color.success)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle("触控音效")
        // 选音效时只响试听声：全局点按反馈的旧音效会盖住试听声，听不出切没切
        .onAppear { TouchFeedback.shared.suppressFireSound = true }
        .onDisappear { TouchFeedback.shared.suppressFireSound = false }
    }
}
