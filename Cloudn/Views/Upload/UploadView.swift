// Cloudn · SPDX-License-Identifier: AGPL-3.0-or-later
import CloudnKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 上传：先选一个已登录且支持上传的网盘，再选目标文件夹（默认根目录），
/// 再选文件 / 照片或视频上传；下面是上传队列（进度、可取消、可重试）
struct UploadView: View {
    @Environment(AppModel.self) private var app
    /// 手动选的网盘；没选或已不可用时退到列表里的第一个
    @State private var selectedPlatform: SharePlatform?
    /// 手动选的目标文件夹；nil = 根目录。切网盘时回到根目录
    @State private var selectedFolder: (id: String, title: String)?
    @State private var pickingFolder = false
    @State private var importingFiles = false
    @State private var pickingMedia = false
    @State private var mediaItems: [PhotosPickerItem] = []
    @State private var preparingMedia = false

    /// 已登录、支持上传、且能取到根目录的网盘
    private var availablePlatforms: [SharePlatform] {
        SharePlatform.allCases.filter { platform in
            guard let kind = platform.accountKind,
                  app.accounts.accounts[kind] != nil,
                  app.resolvers.uploader(for: platform) != nil,
                  app.resolvers.manager(for: platform) != nil else { return false }
            return true
        }
    }

    /// 当前生效的目标网盘
    private var targetPlatform: SharePlatform? {
        if let selectedPlatform, availablePlatforms.contains(selectedPlatform) { return selectedPlatform }
        return availablePlatforms.first
    }

    private var targetFolderId: String? {
        guard let targetPlatform else { return nil }
        if let selectedFolder { return selectedFolder.id }
        return app.resolvers.manager(for: targetPlatform)?.driveRootId
    }

    /// 当前目标文件夹的显示名（根目录或已选的文件夹）
    private var targetFolderTitle: String {
        selectedFolder?.title ?? "根目录"
    }

    private var queue: [UploadStore.Item] { app.uploads.items }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    targetSection
                    actionsSection
                    if !queue.isEmpty { queueSection }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .readableWidth()
            }
            .background(Color.paper)
            .navigationTitle("上传文件")
        }
        .documentPicker(isPresented: $importingFiles, types: [.item], multiple: true) { urls in
            guard !urls.isEmpty, let platform = targetPlatform, let folderId = targetFolderId else { return }
            // 选择器交回的是临时副本：上传完删除
            let files: [(url: URL, temporary: Bool, scoped: Bool)] = urls.map { (url: $0, temporary: true, scoped: false) }
            app.uploads.enqueue(files, platform: platform, folderId: folderId)
        }
        .photosPicker(isPresented: $pickingMedia, selection: $mediaItems, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: mediaItems) { _, picked in
            guard !picked.isEmpty else { return }
            mediaItems = []
            exportMedia(picked)
        }
    }

    // MARK: - 传到哪里

    private var targetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "传到哪里")
            if availablePlatforms.isEmpty {
                EmptyStateCard(icon: .cloud, title: "还没有可上传的网盘",
                               detail: "登录一个支持上传的网盘后，在这里选文件上传",
                               actionTitle: "去登录") { app.selectedTab = .me }
            } else {
                VStack(spacing: 0) {
                    ForEach(availablePlatforms) { platform in
                        Button { selectedPlatform = platform } label: {
                            HStack(spacing: 12) {
                                PlatformTile(mark: .share(platform), size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(platform.displayName).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
                                    Text(targetFolderTitle).font(.caption).foregroundStyle(Color.ink2)
                                }
                                Spacer(minLength: 0)
                                if platform == targetPlatform {
                                    IconView(.checkCircle, size: 20).foregroundStyle(Color.clayInk)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if platform != availablePlatforms.last {
                            RowDivider(leading: 60)
                        }
                    }
                }
                .card()
                // 目标文件夹：默认根目录，点开选子文件夹；切网盘时回到根目录
                Button { pickingFolder = true } label: {
                    HStack(spacing: 12) {
                        IconView(.folder, size: 20).foregroundStyle(Color.clayInk)
                            .frame(width: 34, height: 34)
                            .background(Color.fillMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("目标文件夹").font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
                            Text(targetFolderTitle).font(.caption).foregroundStyle(Color.ink2).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        IconView(.chevronRight, size: 16).foregroundStyle(Color.ink3)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .card()
                .disabled(targetPlatform == nil)
            }
        }
        .sheet(isPresented: $pickingFolder) {
            if let platform = targetPlatform,
               let manager = app.resolvers.manager(for: platform) {
                DriveFolderPicker(platform: platform, manager: manager, excluding: "",
                                  actionVerb: "上传到") { id, title in
                    selectedFolder = (id: id, title: title)
                }
            }
        }
        .onChange(of: selectedPlatform) { _, _ in selectedFolder = nil }
    }

    // MARK: - 选文件

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { importingFiles = true } label: {
                    Label("上传文件", glyph: .arrowUp).frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                .disabled(targetPlatform == nil)
                Button { pickingMedia = true } label: {
                    Label("上传照片或视频", glyph: .image).frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .disabled(targetPlatform == nil || preparingMedia)
            }
            if preparingMedia {
                HStack(spacing: 6) {
                    Spinner(size: 14)
                    Text("正在从相册导出…").font(.caption).foregroundStyle(Color.ink2)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - 上传队列

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "上传队列", trailing: "\(queue.count) 个")
            VStack(spacing: 0) {
                ForEach(queue) { item in
                    UploadRow(item: item)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    if item.id != queue.last?.id {
                        RowDivider(leading: 60)
                    }
                }
            }
            .card()
        }
    }

    /// 相册里的照片 / 视频先导出成临时文件（保留原文件名与格式），再加入上传队列
    private func exportMedia(_ picked: [PhotosPickerItem]) {
        preparingMedia = true
        Task {
            defer { preparingMedia = false }
            var files: [(url: URL, temporary: Bool, scoped: Bool)] = []
            for item in picked {
                do {
                    if let f = try await item.loadTransferable(type: PickedMediaFile.self) { files.append((f.url, true, false)) }
                } catch {
                    app.show("读取相册文件失败：\(error.localizedDescription)", error: true)
                }
            }
            if !files.isEmpty, let platform = targetPlatform, let folderId = targetFolderId {
                app.uploads.enqueue(files, platform: platform, folderId: folderId)
            }
        }
    }
}
