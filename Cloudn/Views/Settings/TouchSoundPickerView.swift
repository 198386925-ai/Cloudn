// Cloudn · SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// 触控音效选择：点一个试听一声，打勾的是当前用的
struct TouchSoundPickerView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            ForEach(TouchSound.allCases) { sound in
                Button {
                    app.settings.touchSoundName = sound.rawValue
                    TouchFeedback.shared.previewSound(named: sound.rawValue, volume: app.settings.touchSoundVolume)
                } label: {
                    HStack {
                        Text(sound.displayName).foregroundStyle(Color.ink)
                        Spacer()
                        if app.settings.touchSoundName == sound.rawValue {
                            IconView(.checkCircle, size: 18).foregroundStyle(Color.success)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle("触控音效")
    }
}
