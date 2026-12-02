// Cloudn · SPDX-License-Identifier: AGPL-3.0-or-later
import CoreText
import CryptoKit
import Foundation
import ObjectiveC
import Observation
import SwiftUI
import UIKit

/// 一面用户导入的字体（TTC 一个文件多个面）
struct ImportedFont: Identifiable, Equatable {
    let id: String
    let fileKey: String
    let name: String
    let postScriptName: String
    let coversLatin: Bool
    let coversChinese: Bool
    let fileURL: URL
    let sizeBytes: Int
}

/// 字体库（只存用户导入的字体，不带内置候选字体）：
/// 拉丁、中文各选一个面，级联后拉丁字形走拉丁面、CJK 字形走中文面。
/// 选择存在 UserDefaults（cloudn.font.*），文件存在 Application Support 下 CloudnFonts/Imported。
/// 做法照 LUIYo 的 FontLibrary（拉丁 / 中文分选 + CTFont 级联）。
@Observable
final class FontLibrary {
    // MARK: - 注册 / 取面

    private var registeredFiles: Set<String> = []

    private func registerFile(_ url: URL) {
        let key = url.path
        if registeredFiles.contains(key) { return }
        registeredFiles.insert(key)
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    private func descriptors(for url: URL) -> [CTFontDescriptor] {
        (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]) ?? []
    }

    // MARK: - 导入的字体

    private(set) var imported: [ImportedFont] = []

    var importedDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CloudnFonts/Imported", isDirectory: true)
    }

    /// 启动时恢复：注册已导入的字体文件，列出所有面
    func loadImported() {
        imported = []
        let dir = importedDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            imported.append(contentsOf: entries(forFile: url))
        }
    }

    private func entries(forFile url: URL) -> [ImportedFont] {
        registerFile(url)
        let fileKey = url.deletingPathExtension().lastPathComponent
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return descriptors(for: url).enumerated().map { index, descriptor in
            let psName = (CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String) ?? fileKey
            let fullName = (CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String) ?? psName
            let ct = CTFontCreateWithFontDescriptor(descriptor, 10, nil)
            let charset = CTFontCopyCharacterSet(ct) as CharacterSet
            let latin = charset.contains(UnicodeScalar(0x41)!) && charset.contains(UnicodeScalar(0x61)!)
            let chinese = charset.contains(UnicodeScalar(0x4E2D)!)
            return ImportedFont(id: fileKey + ":" + String(index), fileKey: fileKey, name: fullName,
                                postScriptName: psName, coversLatin: latin, coversChinese: chinese,
                                fileURL: url, sizeBytes: size)
        }
    }

    /// 把字体文件导入库里（文件损坏、超过 64MB 返回 nil）。返回建出来的面。
    @discardableResult
    func importFont(data: Data, filename: String) -> [ImportedFont]? {
        guard data.count > 0, data.count <= 64 * 1024 * 1024 else { return nil }
        guard !descriptorsFromData(data).isEmpty else { return nil }
        let digest = SHA256.hash(data: data)
        let fileKey = digest.map { String(format: "%02x", $0) }.joined().prefix(16)
        let ext = (filename as NSString).pathExtension.isEmpty ? "ttf" : (filename as NSString).pathExtension
        let dir = importedDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(String(fileKey) + "." + ext)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
        }
        let faces = entries(forFile: url)
        if !faces.isEmpty {
            cacheLock.lock()
            imported.removeAll { $0.fileKey == String(fileKey) }
            imported.append(contentsOf: faces)
            revision += 1
            cacheLock.unlock()
        }
        return faces.isEmpty ? nil : faces
    }

    private func descriptorsFromData(_ data: Data) -> [CTFontDescriptor] {
        (CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor]) ?? []
    }

    func deleteImported(fileKey: String) {
        cacheLock.lock()
        let urls = Set(imported.filter { $0.fileKey == fileKey }.map { $0.fileURL })
        imported.removeAll { $0.fileKey == fileKey }
        revision += 1
        cacheLock.unlock()
        for url in urls { try? FileManager.default.removeItem(at: url) }
        // 指向已删面的选择回落到系统默认
        for chinese in [false, true] {
            let value = selection(chinese: chinese)
            if value.hasPrefix("imp:") {
                let id = String(value.dropFirst(4))
                if !containsImportedFace(id: id) {
                    setSelection(chinese: chinese, value: "system")
                }
            }
        }
    }

    /// 某面还在不在（锁里读 imported，免得跟导入/删除抢数组）
    private func containsImportedFace(id: String) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return imported.contains { $0.id == id }
    }

    func clearAllImported() {
        let keys = Set(imported.map { $0.fileKey })
        for key in keys { deleteImported(fileKey: key) }
    }

    /// 已导入的面（锁里拷一份出来给界面读，免得跟导入/删除抢数组）
    func allImported() -> [ImportedFont] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return imported
    }

    var importedTotalBytes: Int {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        var seen: Set<String> = []
        var total = 0
        for face in imported where !seen.contains(face.fileKey) {
            seen.insert(face.fileKey)
            total += face.sizeBytes
        }
        return total
    }

    // MARK: - 选择（拉丁一个 + 中文一个）与总开关

    private(set) var latinSelection: String = UserDefaults.standard.string(forKey: "cloudn.font.latin") ?? "system"
    private(set) var chineseSelection: String = UserDefaults.standard.string(forKey: "cloudn.font.chinese") ?? "system"
    /// 总开关（默认关）：关了全 App 用系统字体
    private(set) var isEnabled: Bool = UserDefaults.standard.bool(forKey: "cloudn.font.enabled")

    /// 字体选择版本号：换了字体 / 开关 / 导入 / 删除就 +1，
    /// RootView 用它当 .id，强制整棵视图重建、让已显式指定 .font 的 Text 也重新取字体
    private(set) var revision = 0

    // MARK: - 字体缓存（防卡顿）

    /// 描述符与级联描述符只算一次：读盘取描述符、算字符集、建级联表都很贵，
    /// 不能每次取字体都重做——全 App 每建一个 UIFont 都走这里，是这次卡顿的根因。
    /// 换字体 / 开关 / 导入 / 删除都会让 revision +1，缓存随它失效。
    /// 这把锁守住全部共享字体状态（选择、总开关、revision、imported 列表、缓存）：
    /// 方法交换后的取字体可能在任意线程跑，主线程的改选择不能跟它抢同一份状态。
    /// 用递归锁：deleteImported 里调 setSelection 会嵌套加锁。
    private let cacheLock = NSRecursiveLock()
    private var cacheRevision = -1
    private var cachedFaceDescriptors: [String: CTFontDescriptor] = [:]
    private var cachedCascadeDescriptors: [String: CTFontDescriptor] = [:]
    private var cachedSystemBaseDescriptor: CTFontDescriptor?

    /// 当前选择的一致快照（锁里一次取齐）：后台线程取字体只读这一份，
    /// 不会读到一半新一半旧的选择。
    private func snapshot() -> (enabled: Bool, latin: String, chinese: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return (isEnabled, latinSelection, chineseSelection)
    }

    func selection(chinese: Bool) -> String {
        let snap = snapshot()
        return chinese ? snap.chinese : snap.latin
    }

    func setSelection(chinese: Bool, value: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if chinese {
            chineseSelection = value
            UserDefaults.standard.set(value, forKey: "cloudn.font.chinese")
        } else {
            latinSelection = value
            UserDefaults.standard.set(value, forKey: "cloudn.font.latin")
        }
        revision += 1
    }

    func setEnabled(_ enabled: Bool) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "cloudn.font.enabled")
        revision += 1
    }

    /// 两边都回系统默认
    func resetAllSelections() {
        setSelection(chinese: false, value: "system")
        setSelection(chinese: true, value: "system")
    }

    /// 设置页副标题：没选显示"系统默认"，否则"拉丁：XX / 中文：XX"
    func summary() -> String {
        let snap = snapshot()
        if snap.latin == "system" && snap.chinese == "system" { return "系统默认" }
        let latin = displayName(forSelection: snap.latin) ?? "系统默认"
        let chinese = displayName(forSelection: snap.chinese) ?? "系统默认"
        return "拉丁：\(latin) / 中文：\(chinese)"
    }

    func displayName(forSelection value: String) -> String? {
        if value == "system" { return nil }
        if value.hasPrefix("imp:") {
            let id = String(value.dropFirst(4))
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return imported.first { $0.id == id }?.name
        }
        return nil
    }

    // MARK: - 取字体

    /// 某个面的描述符（与字号无关，只取一次并缓存；取不到返回 nil）
    private func descriptor(forSelection value: String) -> CTFontDescriptor? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cacheRevision != revision {
            cachedFaceDescriptors = [:]
            cachedCascadeDescriptors = [:]
            cacheRevision = revision
        }
        if let cached = cachedFaceDescriptors[value] { return cached }
        guard value.hasPrefix("imp:") else { return nil }
        let id = String(value.dropFirst(4))
        guard let face = imported.first(where: { $0.id == id }) else { return nil }
        registerFile(face.fileURL)
        let all = descriptors(for: face.fileURL)
        let index = Int(id.split(separator: ":").last.map(String.init) ?? "0") ?? 0
        guard all.indices.contains(index) else { return nil }
        cachedFaceDescriptors[value] = all[index]
        return all[index]
    }

    /// 级联描述符（拉丁面做底、中文面进级联表）：字符集只切一次，缓存起来
    private func cachedCascadeDescriptor(key: String, latin: CTFontDescriptor, chinese: CTFontDescriptor) -> CTFontDescriptor {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cacheRevision != revision {
            cachedFaceDescriptors = [:]
            cachedCascadeDescriptors = [:]
            cacheRevision = revision
        }
        if let cached = cachedCascadeDescriptors[key] { return cached }
        let desc = Self.cascadeDescriptor(latin: latin, chinese: chinese)
        cachedCascadeDescriptors[key] = desc
        return desc
    }

    /// 系统拉丁底的描述符（与字号无关，全进程一份）
    private func systemBaseDescriptor() -> CTFontDescriptor {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cachedSystemBaseDescriptor { return cached }
        let base = CTFontCreateUIFontForLanguage(.system, 17, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        let desc = CTFontCopyFontDescriptor(base)
        cachedSystemBaseDescriptor = desc
        return desc
    }

    /// 当前选中的字体（不看总开关，供预览用）：两边都是系统默认时返回 nil。
    /// 全常规：字重与斜体参数不再区分（用户要求）。
    func currentFont(size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont? {
        _ = weight
        _ = italic
        let snap = snapshot()
        guard snap.enabled else { return nil }
        let latinDesc = descriptor(forSelection: snap.latin)
        let chineseDesc = descriptor(forSelection: snap.chinese)
        if latinDesc == nil && chineseDesc == nil { return nil }
        if let latinDesc, let chineseDesc {
            let desc = cachedCascadeDescriptor(key: snap.latin + "|" + snap.chinese, latin: latinDesc, chinese: chineseDesc)
            return CTFontCreateWithFontDescriptor(desc, size, nil) as UIFont
        }
        if let latinDesc { return CTFontCreateWithFontDescriptor(latinDesc, size, nil) as UIFont }
        if let chineseDesc {
            let desc = cachedCascadeDescriptor(key: "sys|" + snap.chinese, latin: systemBaseDescriptor(), chinese: chineseDesc)
            return CTFontCreateWithFontDescriptor(desc, size, nil) as UIFont
        }
        return nil
    }

    /// 标题字体：用户选了自定义字体（且总开关开着）就走它，没选返回 nil（调用方用衬线兜底）
    func titleFont(size: CGFloat) -> UIFont? {
        currentFont(size: size)
    }

    /// 应用到全 App 的正文字体（只影响没显式指定 .font 的 Text；衬线标题不受影响）。
    /// 总开关关了、或两边都是系统默认时返回 nil（用系统字体）。
    func bodyFont(for typeSize: DynamicTypeSize) -> Font? {
        // typeSize 只用来让调用方订阅字号变化：字号变化时 RootView 重新求值，
        // 实际缩放由 UIFontMetrics 按当前特征取
        _ = typeSize
        let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17)
        guard let uiFont = currentFont(size: size) else { return nil }
        return Font(uiFont)
    }

    /// 一行里预览某个面用的字体
    func previewFont(imported face: ImportedFont, size: CGFloat) -> UIFont? {
        UIFont(name: face.postScriptName, size: size)
    }

    // MARK: - 拉丁 / 中文 级联（照 LUIYo 的 FontLibrary.cascade）

    static let chineseCharacters: CharacterSet = {
        var result = CharacterSet()
        for range in [0x2E80...0x303F, 0x3100...0x312F, 0x31A0...0x31EF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
                      0xF900...0xFAFF, 0xFF01...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x323AF] {
            result.insert(charactersIn: UnicodeScalar(range.lowerBound)!...UnicodeScalar(range.upperBound)!)
        }
        return result
    }()

    /// 级联描述符：拉丁描述符做底、中文描述符进级联表（字符集只按中文区切一次）。
    /// 描述符与字号无关，算一次缓存起来；取字体时只剩 CTFontCreateWithFontDescriptor 一步。
    static func cascadeDescriptor(latin latinDesc: CTFontDescriptor, chinese chineseDesc: CTFontDescriptor) -> CTFontDescriptor {
        let latin = CTFontCreateWithFontDescriptor(latinDesc, 12, nil)
        let chinese = CTFontCreateWithFontDescriptor(chineseDesc, 12, nil)
        let latinCharacters = (CTFontCopyCharacterSet(latin) as CharacterSet).subtracting(chineseCharacters)
        let chineseSet = (CTFontCopyCharacterSet(chinese) as CharacterSet).intersection(chineseCharacters)
        let chineseDescriptor = CTFontDescriptorCreateCopyWithAttributes(
            chineseDesc,
            [kCTFontCharacterSetAttribute: chineseSet as CFCharacterSet] as CFDictionary)
        return CTFontDescriptorCreateCopyWithAttributes(
            latinDesc,
            [kCTFontCharacterSetAttribute: latinCharacters as CFCharacterSet,
             kCTFontCascadeListAttribute: [chineseDescriptor]] as CFDictionary)
    }
}

// MARK: - 全局字体替换（让自定义字体在全 App 生效）

extension FontLibrary {
    /// 单例：全局字体替换（UIFont 方法交换）需要从任意上下文取到当前字体选择；
    /// AppModel 也用这一个实例
    static let shared = FontLibrary()

    /// 解析自定义 UIFont（只用 CoreText，不调 UIFont.systemFont，避免与全局替换递归）。
    /// 总开关关了、或两边都是系统默认时返回 nil（用系统字体）。
    func customUIFont(size: CGFloat, weight: UIFont.Weight) -> UIFont? {
        _ = weight // 全常规：字重参数不再区分
        let snap = snapshot()
        guard snap.enabled else { return nil }
        let latinDesc = descriptor(forSelection: snap.latin)
        let chineseDesc = descriptor(forSelection: snap.chinese)
        if latinDesc == nil && chineseDesc == nil { return nil }
        if let latinDesc, let chineseDesc {
            let desc = cachedCascadeDescriptor(key: snap.latin + "|" + snap.chinese, latin: latinDesc, chinese: chineseDesc)
            return CTFontCreateWithFontDescriptor(desc, size, nil) as UIFont
        }
        if let latinDesc { return CTFontCreateWithFontDescriptor(latinDesc, size, nil) as UIFont }
        if let chineseDesc {
            // 只有中文：用系统字体做拉丁底（描述符直接取，不走 UIFont.systemFont 防递归）
            let desc = cachedCascadeDescriptor(key: "sys|" + snap.chinese, latin: systemBaseDescriptor(), chinese: chineseDesc)
            return CTFontCreateWithFontDescriptor(desc, size, nil) as UIFont
        }
        return nil
    }

    /// 系统拉丁底字体（CoreText 直接取，不走 UIFont.systemFont 防递归）。
    /// 全常规：不再按字重取 emphasized / 加粗。
    static func systemLatinBase(size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    /// 某文字样式的基础字号（iOS 标准值；Dynamic Type 缩放由 UIFontMetrics 做）。
    /// 不调 UIFont.preferredFont（已交换，会递归）；CTFontUIFontType 也没有这些样式的成员。
    /// 字重不再区分：全 App 统一常规（用户要求）。
    static func baseSize(for style: UIFont.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: return 34
        case .title1: return 28
        case .title2: return 22
        case .title3: return 20
        case .headline: return 17
        case .callout: return 16
        case .subheadline: return 15
        case .footnote: return 13
        case .caption1: return 12
        case .caption2: return 11
        default: return 17 // .body
        }
    }

    /// 安装全局字体替换：把 UIFont 的系统字体方法换成自定义字体。
    /// 这样全 App 所有用 .font(.body/.footnote/.caption/.headline/...) 的 Text 都走自定义字体，
    /// 不用逐处改 251 处调用。衬线标题（.custom("NotoSerifSC-...")）和等宽字体
    /// （design: .monospaced）不走 systemFont，不受影响。
    /// 只装一次；选字体变了不用重装，替换后的方法每次都读当前选择。
    static func installGlobalFontOverride() {
        struct Once { static var done = false }
        guard !Once.done else { return }
        Once.done = true
        let cls: AnyClass = UIFont.self
        func swap(_ original: Selector, _ swizzled: Selector) {
            guard let orig = class_getClassMethod(cls, original),
                  let swiz = class_getClassMethod(cls, swizzled) else { return }
            method_exchangeImplementations(orig, swiz)
        }
        swap(Selector("systemFontOfSize:weight:"), Selector("cloudn_systemFontOfSize:weight:"))
        swap(Selector("boldSystemFontOfSize:"), Selector("cloudn_boldSystemFontOfSize:"))
        swap(Selector("preferredFontForTextStyle:"), Selector("cloudn_preferredFontForTextStyle:"))
        swap(Selector("preferredFontForTextStyle:compatibleWithTraitCollection:"),
             Selector("cloudn_preferredFontForTextStyle:compatibleWithTraitCollection:"))
        // 注意：systemFont(ofSize:weight:design:) 不交换——它管衬线/等宽等设计，
        // 原实现保留设计才是对的；且替换方法里调回自己会无限递归（已闪退实证）。
    }
}

/// UIFont 的替换实现。关键：替换方法里绝不能再调同名方法（方法交换后同名即自己，
/// 会无限递归、栈溢出闪退——2026-12-02 05:35 实证）。原实现一律用 CoreText 直接取系统字体。
/// 全常规：字重参数一律按 regular 取（用户要求）。
private extension UIFont {
    @objc static func cloudn_systemFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        if let custom = FontLibrary.shared.customUIFont(size: size, weight: .regular) { return custom }
        return FontLibrary.systemLatinBase(size: size) as UIFont
    }

    @objc static func cloudn_boldSystemFont(ofSize size: CGFloat) -> UIFont {
        if let custom = FontLibrary.shared.customUIFont(size: size, weight: .regular) { return custom }
        return FontLibrary.systemLatinBase(size: size) as UIFont
    }

    @objc static func cloudn_preferredFont(forTextStyle style: UIFont.TextStyle) -> UIFont {
        let size = FontLibrary.baseSize(for: style)
        if let custom = FontLibrary.shared.customUIFont(size: size, weight: .regular) {
            return UIFontMetrics(forTextStyle: style).scaledFont(for: custom)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: FontLibrary.systemLatinBase(size: size) as UIFont)
    }

    @objc static func cloudn_preferredFont(forTextStyle style: UIFont.TextStyle,
                                            compatibleWith traitCollection: UITraitCollection?) -> UIFont {
        let size = FontLibrary.baseSize(for: style)
        if let custom = FontLibrary.shared.customUIFont(size: size, weight: .regular) {
            return UIFontMetrics(forTextStyle: style).scaledFont(for: custom, compatibleWith: traitCollection)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: FontLibrary.systemLatinBase(size: size) as UIFont, compatibleWith: traitCollection)
    }
}
