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
            imported.removeAll { $0.fileKey == String(fileKey) }
            imported.append(contentsOf: faces)
            revision += 1
        }
        return faces.isEmpty ? nil : faces
    }

    private func descriptorsFromData(_ data: Data) -> [CTFontDescriptor] {
        (CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor]) ?? []
    }

    func deleteImported(fileKey: String) {
        let urls = Set(imported.filter { $0.fileKey == fileKey }.map { $0.fileURL })
        imported.removeAll { $0.fileKey == fileKey }
        for url in urls { try? FileManager.default.removeItem(at: url) }
        revision += 1
        // 指向已删面的选择回落到系统默认
        for chinese in [false, true] {
            let value = selection(chinese: chinese)
            if value.hasPrefix("imp:") {
                let id = String(value.dropFirst(4))
                if !imported.contains(where: { $0.id == id }) {
                    setSelection(chinese: chinese, value: "system")
                }
            }
        }
    }

    func clearAllImported() {
        let keys = Set(imported.map { $0.fileKey })
        for key in keys { deleteImported(fileKey: key) }
    }

    var importedTotalBytes: Int {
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

    func selection(chinese: Bool) -> String {
        chinese ? chineseSelection : latinSelection
    }

    func setSelection(chinese: Bool, value: String) {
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
        if latinSelection == "system" && chineseSelection == "system" { return "系统默认" }
        let latin = displayName(forSelection: latinSelection) ?? "系统默认"
        let chinese = displayName(forSelection: chineseSelection) ?? "系统默认"
        return "拉丁：\(latin) / 中文：\(chinese)"
    }

    func displayName(forSelection value: String) -> String? {
        if value == "system" { return nil }
        if value.hasPrefix("imp:") {
            let id = String(value.dropFirst(4))
            return imported.first { $0.id == id }?.name
        }
        return nil
    }

    // MARK: - 取字体

    private func face(forSelection value: String, size: CGFloat) -> CTFont? {
        if value.hasPrefix("imp:") {
            let id = String(value.dropFirst(4))
            guard let face = imported.first(where: { $0.id == id }) else { return nil }
            registerFile(face.fileURL)
            let all = descriptors(for: face.fileURL)
            let index = Int(id.split(separator: ":").last.map(String.init) ?? "0") ?? 0
            guard all.indices.contains(index) else { return nil }
            return CTFontCreateWithFontDescriptor(all[index], size, nil)
        }
        return nil
    }

    /// 当前选中的字体（不看总开关，供预览用）：两边都是系统默认时返回 nil
    func currentFont(size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont? {
        let latin = face(forSelection: latinSelection, size: size)
        let chinese = face(forSelection: chineseSelection, size: size)
        if latin == nil && chinese == nil { return nil }
        if let latin, chinese == nil { return latin as UIFont }
        if let chinese, latin == nil {
            let base = UIFont.systemFont(ofSize: size, weight: weight) as CTFont
            return Self.cascade(latin: base, chinese: chinese) as UIFont
        }
        if let latin, let chinese { return Self.cascade(latin: latin, chinese: chinese) as UIFont }
        return nil
    }

    /// 应用到全 App 的正文字体（只影响没显式指定 .font 的 Text；衬线标题不受影响）。
    /// 总开关关了、或两边都是系统默认时返回 nil（用系统字体）。
    func bodyFont(for typeSize: DynamicTypeSize) -> Font? {
        // typeSize 只用来让调用方订阅字号变化：字号变化时 RootView 重新求值，
        // 实际缩放由 UIFontMetrics 按当前特征取
        _ = typeSize
        guard isEnabled else { return nil }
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

    static func cascade(latin: CTFont, chinese: CTFont) -> CTFont {
        let latinCharacters = (CTFontCopyCharacterSet(latin) as CharacterSet).subtracting(chineseCharacters)
        let chineseSet = (CTFontCopyCharacterSet(chinese) as CharacterSet).intersection(chineseCharacters)
        let chineseDescriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(chinese),
            [kCTFontCharacterSetAttribute: chineseSet as CFCharacterSet] as CFDictionary)
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(latin),
            [kCTFontCharacterSetAttribute: latinCharacters as CFCharacterSet,
             kCTFontCascadeListAttribute: [chineseDescriptor]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(latin, 0.0, nil, descriptor)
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
        guard isEnabled else { return nil }
        let latin = face(forSelection: latinSelection, size: size)
        let chinese = face(forSelection: chineseSelection, size: size)
        if latin == nil && chinese == nil { return nil }
        if let latin, let chinese { return Self.cascade(latin: latin, chinese: chinese) as UIFont }
        if let latin { return latin as UIFont }
        if let chinese {
            // 只有中文：用系统字体做拉丁底（CoreText 直接取，不走 UIFont.systemFont 防递归）
            return Self.cascade(latin: Self.systemLatinBase(size: size, weight: weight), chinese: chinese) as UIFont
        }
        return nil
    }

    /// 系统拉丁底字体（CoreText 直接取，不走 UIFont.systemFont 防递归）。
    /// CTFontCreateUIFontForLanguage 返回可选，取不到时退 Helvetica；粗体用 traits 加粗。
    static func systemLatinBase(size: CGFloat, weight: UIFont.Weight) -> CTFont {
        let uiType: CTFontUIFontType = (weight == .semibold) ? .emphasizedSystem : .system
        var base = CTFontCreateUIFontForLanguage(uiType, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        if weight == .bold || weight == .heavy || weight == .black {
            let descriptor = CTFontCopyFontDescriptor(base)
            if let boldDescriptor = CTFontDescriptorCreateCopyWithSymbolicTraits(descriptor, .traitBold, .traitBold) {
                base = CTFontCreateWithFontDescriptor(boldDescriptor, size, nil)
            }
        }
        return base
    }

    /// 按文字样式取系统字体（CoreText 直接取，不调 UIFont.preferredFont——它已被交换，调了会递归）。
    /// size 传 0 取该样式的默认字号；再由调用方用 UIFontMetrics 按 Dynamic Type 缩放。
    static func systemFontForTextStyle(_ style: UIFont.TextStyle) -> UIFont {
        let uiType: CTFontUIFontType
        switch style {
        case .largeTitle: uiType = .largeTitle
        case .title1: uiType = .title1
        case .title2: uiType = .title2
        case .title3: uiType = .title3
        case .headline: uiType = .headline
        case .subheadline: uiType = .subhead
        case .callout: uiType = .callout
        case .footnote: uiType = .footnote
        case .caption1: uiType = .caption1
        case .caption2: uiType = .caption2
        default: uiType = .body
        }
        let ct = CTFontCreateUIFontForLanguage(uiType, 0, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        return ct as UIFont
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
private extension UIFont {
    @objc static func cloudn_systemFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        if let custom = FontLibrary.shared.customUIFont(size: size, weight: weight) { return custom }
        return FontLibrary.systemLatinBase(size: size, weight: weight) as UIFont
    }

    @objc static func cloudn_boldSystemFont(ofSize size: CGFloat) -> UIFont {
        if let custom = FontLibrary.shared.customUIFont(size: size, weight: .bold) { return custom }
        return FontLibrary.systemLatinBase(size: size, weight: .bold) as UIFont
    }

    @objc static func cloudn_preferredFont(forTextStyle style: UIFont.TextStyle) -> UIFont {
        let system = FontLibrary.systemFontForTextStyle(style)
        if let custom = FontLibrary.shared.customUIFont(size: system.pointSize, weight: system.traitWeight) {
            return UIFontMetrics(forTextStyle: style).scaledFont(for: custom)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: system)
    }

    @objc static func cloudn_preferredFont(forTextStyle style: UIFont.TextStyle,
                                            compatibleWith traitCollection: UITraitCollection?) -> UIFont {
        let system = FontLibrary.systemFontForTextStyle(style)
        if let custom = FontLibrary.shared.customUIFont(size: system.pointSize, weight: system.traitWeight) {
            return UIFontMetrics(forTextStyle: style).scaledFont(for: custom, compatibleWith: traitCollection)
        }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: system, compatibleWith: traitCollection)
    }

    /// 从字体描述符的 traits 里读粗细（headline 默认 semibold 等，靠这个保留）
    var traitWeight: UIFont.Weight {
        if let traits = fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any],
           let w = traits[.weight] as? NSNumber {
            return UIFont.Weight(rawValue: CGFloat(w.doubleValue))
        }
        return .regular
    }
}
