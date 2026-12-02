// Cloudn · SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import ObjectiveC
import UIKit

/// 触控反馈：像 YHub 那样，监听全局点按，点按时震动 + 播放点击声。
/// 触发规则照 YHub 的 YHTouchBegan / WCTouchHitSomething 简化：键盘不参与；
/// 真按钮（UIControl/TabBar，不在滚动区里）按下即反馈；其余点到东西的（列表行、带手势的视图）
/// 抬手时反馈；多指、滑动不反馈。
final class TouchFeedback {
    static let shared = TouchFeedback()

    // MARK: - 偏好（键名与 AppSettings 共用，默认值与 AppSettings 注册的一致）

    static let hapticEnabledKey = "touchHapticEnabled"
    static let soundEnabledKey = "touchSoundEnabled"
    /// 0 轻 / 1 中 / 2 重
    static let hapticLevelKey = "touchHapticLevel"
    /// TouchSound rawValue
    static let soundNameKey = "touchSoundName"
    /// 0...1
    static let soundVolumeKey = "touchSoundVolume"

    private let defaults = UserDefaults.standard
    private var hapticEnabled: Bool { defaults.object(forKey: Self.hapticEnabledKey) as? Bool ?? true }
    private var soundEnabled: Bool { defaults.object(forKey: Self.soundEnabledKey) as? Bool ?? true }
    private var hapticLevel: Int { min(2, max(0, defaults.object(forKey: Self.hapticLevelKey) as? Int ?? 1)) }
    private var soundName: String { defaults.string(forKey: Self.soundNameKey) ?? TouchSound.click.rawValue }
    private var soundVolume: Double { min(1, max(0, defaults.object(forKey: Self.soundVolumeKey) as? Double ?? 1.0)) }

    // MARK: - 状态

    private var installed = false
    private var interrupted = false
    private var lastFire = Date.distantPast
    private var lastPreview = Date.distantPast
    private var lastPreviewSound: String?
    private var players: [TouchSound: AVAudioPlayer] = [:]
    /// 选音效页面打开时置 true：点按只给试听声，不再叠加旧音效的 fire()
    /// （否则点一行会先响旧声、再响新声，两个短音叠在一起，听不出切没切）
    var suppressFireSound = false

    private lazy var generators: [UIImpactFeedbackGenerator] = [
        UIImpactFeedbackGenerator(style: .light),
        UIImpactFeedbackGenerator(style: .medium),
        UIImpactFeedbackGenerator(style: .heavy),
    ]

    /// 一次触摸的跟踪记录（照 YHub 的 YHTouchState）
    private struct TouchState {
        var beganTime: TimeInterval
        var beganPoint: CGPoint
        var firedOnBegan: Bool
        var tracking: Bool
        var multiTouch: Bool
    }
    private var states: [ObjectIdentifier: TouchState] = [:]

    private init() {}

    // MARK: - 安装

    func install() {
        guard !installed else { return }
        installed = true
        // 音频会话：可混播，静音键拨了不响（和 YHub 一样）
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        generators.forEach { $0.prepare() }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.generators.forEach { $0.prepare() }
            // 回前台重激活音频会话：中断可能在后台结束、通知被错过，
            // 会话也可能中途被系统停用；不重激活就一直没声
            self?.interrupted = false
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue,
               let type = AVAudioSession.InterruptionType(rawValue: raw) {
                self.interrupted = (type == .began)
            }
        }
        // 交换 UIApplication.sendEvent(_:)：在原处理之前观察触摸
        let original = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.sendEvent(_:)))!
        let swizzled = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.cloudn_sendEvent(_:)))!
        method_exchangeImplementations(original, swizzled)
    }

    // MARK: - 触摸观察

    func observe(_ event: UIEvent) {
        guard let touches = event.allTouches, !touches.isEmpty else { return }
        let now = touches.first!.timestamp
        // 清掉超过 10 秒的陈旧记录（按住犹豫一下再松手，仍要给反馈；只防真正漏掉的死状态）
        states = states.filter { now - $0.value.beganTime <= 10 }
        // 对账：不在本次事件全集里的死状态清掉（只有键盘触摸的事件不参与）
        if touches.contains(where: { !Self.isKeyboardWindow($0.window) }) {
            let live = Set(touches.map { ObjectIdentifier($0) })
            states = states.filter { live.contains($0.key) }
        }
        for touch in touches {
            guard let window = touch.window, !Self.isKeyboardWindow(window) else { continue }
            switch touch.phase {
            case .began: touchBegan(touch)
            case .ended: touchEnded(touch)
            case .cancelled: states.removeValue(forKey: ObjectIdentifier(touch))
            default: break
            }
        }
    }

    private func touchBegan(_ touch: UITouch) {
        let multi = states.values.contains { $0.tracking }
        if multi {
            for key in states.keys where states[key]?.tracking == true {
                states[key]?.multiTouch = true
            }
        }
        var state = TouchState(beganTime: touch.timestamp,
                               beganPoint: touch.location(in: touch.window),
                               firedOnBegan: false, tracking: true, multiTouch: multi)
        if Self.isInstantControl(touch) {
            state.firedOnBegan = true
            states[ObjectIdentifier(touch)] = state
            fire()
            return
        }
        states[ObjectIdentifier(touch)] = state
    }

    private func touchEnded(_ touch: UITouch) {
        let key = ObjectIdentifier(touch)
        guard let state = states[key] else { return }
        states.removeValue(forKey: key)
        guard state.tracking, !state.firedOnBegan, !state.multiTouch else { return }
        let point = touch.location(in: touch.window)
        guard hypot(point.x - state.beganPoint.x, point.y - state.beganPoint.y) < 12 else { return }
        guard Self.hitSomething(touch) else { return }
        fire()
    }

    /// 键盘窗口不参与（照 YHub）
    private static func isKeyboardWindow(_ window: UIWindow?) -> Bool {
        guard let window else { return false }
        let name = String(describing: type(of: window))
        return name.contains("Keyboard")
    }

    /// 真按钮：命中 UIControl/TabBar，且不在 UIScrollView 内 → 按下即反馈
    private static func isInstantControl(_ touch: UITouch) -> Bool {
        var view = touch.view
        var control = false
        var depth = 0
        while let v = view, depth < 24 {
            if v is UIScrollView { return false }
            if !control && (v is UIControl || v is UITabBar) { control = true }
            if v is UIWindow { break }
            view = v.superview
            depth += 1
        }
        return control
    }

    /// 点到了东西：UIControl/Cell/TextView/TabBar，或 5 层内有 UITapGestureRecognizer，或窗口底部 100pt
    private static func hitSomething(_ touch: UITouch) -> Bool {
        guard var view = touch.view else { return false }
        var depth = 0
        while depth < 40 {
            if view is UIControl || view is UITableViewCell || view is UICollectionViewCell
                || view is UITextView || view is UITabBar { return true }
            if depth <= 5 && !(view is UIScrollView) {
                for g in view.gestureRecognizers ?? [] where g is UITapGestureRecognizer { return true }
            }
            if view is UIWindow { break }
            guard let superview = view.superview else { break }
            view = superview
            depth += 1
        }
        return false
    }

    // MARK: - 反馈

    private func fire() {
        // 节流：50ms 内只响一次
        let now = Date()
        guard now.timeIntervalSince(lastFire) >= 0.05 else { return }
        lastFire = now
        if hapticEnabled {
            generators[hapticLevel].impactOccurred()
        }
        if soundEnabled && !suppressFireSound {
            playSound(named: soundName, volume: soundVolume)
        }
    }

    /// 设置页试听：不看开关，只看音量；同一个音 80ms 内只响一次（拖音量滑杆不连响），
    /// 换了音就立即响（选音效页连点几行对比时，第二声不再被吞掉）
    func previewHaptic(level: Int) {
        guard hapticEnabled else { return }
        generators[min(2, max(0, level))].impactOccurred()
    }

    func previewSound(named rawValue: String, volume: Double) {
        let now = Date()
        if rawValue == lastPreviewSound, now.timeIntervalSince(lastPreview) < 0.08 { return }
        lastPreview = now
        lastPreviewSound = rawValue
        playSound(named: rawValue, volume: volume)
    }

    private func playSound(named rawValue: String, volume: Double) {
        guard !interrupted,
              let sound = TouchSound(rawValue: rawValue) else { return }
        let data = sound.data
        guard !data.isEmpty else { return }
        let player: AVAudioPlayer
        if let cached = players[sound] {
            player = cached
        } else {
            guard let created = try? AVAudioPlayer(data: data) else { return }
            created.prepareToPlay()
            players[sound] = created
            player = created
        }
        player.volume = Float(min(1, max(0, volume)))
        player.currentTime = 0
        player.play()
    }
}

extension UIApplication {
    /// 交换后的 sendEvent：先观察触摸，再走原实现
    @objc dynamic func cloudn_sendEvent(_ event: UIEvent) {
        TouchFeedback.shared.observe(event)
        self.cloudn_sendEvent(event)
    }
}
