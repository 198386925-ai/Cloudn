// Cloudn · SPDX-License-Identifier: AGPL-3.0-or-later
import CloudnKit
import SwiftUI
import UniformTypeIdentifiers

/// 自定义字体：导入字体文件，拉丁、中文各选一个面，级联后全 App 生效。
/// 做法照 LUIYo 的更改字体页（预览卡、导入、两组列表、存储、恢复默认），用 Cloudn 的 SwiftUI 风格重写。
struct FontSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var importingFonts = false
    @State private var showingClearConfirm = false

    private var library: FontLibrary { app.fonts }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                previewCard
                enableCard
                importSection
                fontGroup(chinese: false)
                fontGroup(chinese: true)
                storageCard
                restoreButton
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .readableWidth()
        }
        .background(Color.paper)
        .navigationTitle("自定义字体")
        .navigationBarTitleDisplayMode(.inline)
        .documentPicker(isPresented: $importingFonts, types: [.font], multiple: true) { urls in
            importFonts(urls)
        }
        .confirmationDialog("清理已导入字体", isPresented: $showingClearConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { library.clearAllImported() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除全部从文件导入的字体，正在使用它们的选项会回到系统默认。")
        }
    }

    // MARK: - 预览

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("字体预览").font(.caption).foregroundStyle(Color.ink3)
            Text("你好，世界").font(currentPreviewFont(size: 22)).foregroundStyle(Color.ink)
            Text("Hello, Cloudn!").font(currentPreviewFont(size: 17)).foregroundStyle(Color.ink)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// 预览用当前选中的字体（不看总开关）
    private func currentPreviewFont(size: CGFloat) -> Font {
        if let uiFont = library.currentFont(size: size) {
            return Font(uiFont)
        }
        return Font.system(size: size)
    }

    // MARK: - 总开关

    private var enableCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("启用自定义字体", isOn: Binding(get: { library.isEnabled }, set: { library.setEnabled($0) }))
            Text("关闭后全 App 使用系统字体；已选的字体还留着，下次打开接着用。")
                .font(.footnote)
                .foregroundStyle(Color.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: - 导入

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { importingFonts = true } label: {
                Label("从文件导入字体", glyph: .plus).frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            Text("支持 TTF、OTF 与 TTC，单个文件不超过 64MB。")
                .font(.footnote)
                .foregroundStyle(Color.ink2)
                .padding(.horizontal, 4)
        }
    }

    private func importFonts(_ urls: [URL]) {
        var importedAny = false
        var failed = 0
        for url in urls {
            // 选择器交回的是临时副本：导入后删掉
            defer { try? FileManager.default.removeItem(at: url) }
            guard let data = try? Data(contentsOf: url) else { failed += 1; continue }
            guard let faces = library.importFont(data: data, filename: url.lastPathComponent) else { failed += 1; continue }
            // 新导入的面按覆盖范围自动选中（照 LUIYo）
            for face in faces {
                if face.coversLatin { library.setSelection(chinese: false, value: "imp:" + face.id) }
                if face.coversChinese { library.setSelection(chinese: true, value: "imp:" + face.id) }
            }
            importedAny = true
        }
        if failed > 0 {
            app.show("有 \(failed) 个文件不是有效的字体", error: true)
        } else if importedAny {
            app.show("已导入字体")
        }
    }

    // MARK: - 字体列表（拉丁 / 中文各一组）

    private func fontGroup(chinese: Bool) -> some View {
        let faces = library.allImported().filter { chinese ? $0.coversChinese : $0.coversLatin }
        let current = library.selection(chinese: chinese)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: chinese ? "中文字体" : "拉丁字体")
            VStack(spacing: 0) {
                fontRow(name: "系统默认",
                        preview: chinese ? "中文字体示例：你好，世界。" : "The quick brown fox 0123",
                        previewFont: Font.system(size: 13),
                        selected: current == "system",
                        value: "system", chinese: chinese, fileKey: nil)
                ForEach(faces) { face in
                    RowDivider(leading: 60)
                    fontRow(name: face.name,
                            preview: chinese ? "中文字体示例：你好，世界。" : "The quick brown fox 0123",
                            previewFont: previewFont(face, size: 13),
                            selected: current == "imp:" + face.id,
                            value: "imp:" + face.id, chinese: chinese, fileKey: face.fileKey)
                }
            }
            .card()
        }
    }

    @ViewBuilder
    private func fontRow(name: String, preview: String, previewFont: Font, selected: Bool,
                         value: String, chinese: Bool, fileKey: String?) -> some View {
        let row = Button {
            library.setSelection(chinese: chinese, value: value)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.regular)).foregroundStyle(Color.ink).lineLimit(1)
                    Text(preview).font(previewFont).foregroundStyle(Color.ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    IconView(.checkCircle, size: 20).foregroundStyle(Color.clayInk)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if let fileKey {
            row.contextMenu {
                Button(role: .destructive) {
                    library.deleteImported(fileKey: fileKey)
                } label: { Label("删除这个字体", glyph: .trash) }
            }
        } else {
            row
        }
    }

    private func previewFont(_ face: ImportedFont, size: CGFloat) -> Font {
        if let uiFont = library.previewFont(imported: face, size: size) {
            return Font(uiFont)
        }
        return Font.system(size: size)
    }

    // MARK: - 存储与恢复默认

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("字体存储").font(.subheadline.weight(.regular)).foregroundStyle(Color.ink)
            Text("已导入字体 · \(ByteFormat.string(Int64(library.importedTotalBytes)))")
                .font(.footnote).foregroundStyle(Color.ink2)
            Button("清理已导入字体") { showingClearConfirm = true }
                .foregroundStyle(Color.clayInk)
                .font(.footnote)
                .disabled(library.allImported().isEmpty)
                .opacity(library.allImported().isEmpty ? 0.4 : 1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var restoreButton: some View {
        Button("恢复默认") { library.resetAllSelections() }
            .foregroundStyle(Color.clayInk)
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }
}
