import Cocoa
import Carbon
import IOKit.hid

// MARK: - 配置
private let weTypeID = "com.tencent.inputmethod.wetype.pinyin"
// macOS keycodes for A-Z
private let letterKCs: Set<Int> = [
    0,  1,  2,  3,  4,  5,  6,  7,   // a s d f h g z x
    8,  9,  11, 12, 13, 14, 15, 16,  // c v b q w e r y
    17, 31, 32, 34, 35, 37, 38, 40,  // t o u i p l j k
    45, 46,                           // n m
]

// MARK: - 日志
private let logFmt: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
}()
func log(_ msg: String) {
    print("[\(logFmt.string(from: Date()))] \(msg)"); fflush(stdout)
}

// MARK: - LED 直控（缓存 device+element，避免每次全量枚举）
private var ledTargets: [(IOHIDDevice, IOHIDElement)] = []
private var ledManager: IOHIDManager?

func initLED() {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let matchKeys: [String: Any] = [
        kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
        kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard
    ]
    IOHIDManagerSetDeviceMatching(manager, matchKeys as CFDictionary)
    guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == KERN_SUCCESS else {
        log("⚠️ initLED: IOHIDManagerOpen 失败"); return
    }
    ledManager = manager  // 保持 manager 存活，防止 device 引用失效

    guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
        log("⚠️ initLED: 未找到键盘设备"); return
    }
    let elemKeys = [kIOHIDElementUsagePageKey: 0x08] as CFDictionary
    for device in deviceSet {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, elemKeys, 0) as? [IOHIDElement] else { continue }
        if let el = elements.first(where: { IOHIDElementGetUsage($0) == 0x02 }) {
            ledTargets.append((device, el))
        }
    }
    if ledTargets.isEmpty { log("⚠️ initLED: 未找到 Caps Lock LED element") }
    else { log("✅ initLED: 找到 \(ledTargets.count) 个键盘 LED") }
}

func setLED(_ on: Bool) {
    if ledTargets.isEmpty { initLED() }  // 懒初始化兜底
    for (device, element) in ledTargets {
        let val = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, on ? 1 : 0)
        IOHIDDeviceSetValue(device, element, val)
    }
}

// MARK: - LoneShift
struct LoneShift {
    private var down = false, alone = false
    mutating func handle(_ kc: Int, _ sd: Bool) -> Bool {
        guard kc == 56 || kc == 60 else { return false }
        if sd && !down { down = true; alone = true }
        else if !sd && down { down = false; if alone { alone = false; return true } }
        return false
    }
    mutating func otherKey() { if down { alone = false } }
}

// MARK: - AX 工具
func axFocused() -> AXUIElement? {
    let sys = AXUIElementCreateSystemWide()
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(sys, "AXFocusedUIElement" as CFString, &v) == .success else { return nil }
    return v as! AXUIElement
}

/// 读 focused element 的文本值, 返回 (值, 是否有值)
func axTextValue(_ el: AXUIElement) -> (String?, Bool) {
    var v: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, "AXValue" as CFString, &v) == .success {
        if let s = v as? String { return (s, true) }
        // AXValue 存在但不是 String (NSTextView 的 AXValue 是 CFAttributedString)
        // 尝试用 axSelectedText
    }
    if AXUIElementCopyAttributeValue(el, "AXSelectedText" as CFString, &v) == .success,
       let s = v as? String { return (s, true) }
    return (nil, false)
}

/// - Returns: (是否成功, 是否有 marked text)
func axMarkedTextState(_ el: AXUIElement) -> (Bool, Bool) {
    var v: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(el, "AXMarkedTextRange" as CFString, &v)
    guard err == .success, let rangeValue = v else { return (false, false) }
    guard CFGetTypeID(rangeValue) == AXValueGetTypeID(),
          AXValueGetType(rangeValue as! AXValue) == .cfRange else {
        return (true, false)
    }
    var range = CFRange(location: 0, length: 0)
    AXValueGetValue(rangeValue as! AXValue, .cfRange, &range)
    return (true, range.length > 0)
}

/// 读 focused element 的 AXRole, 帮助判断元素类型
func axRole(_ el: AXUIElement) -> String {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(el, "AXRole" as CFString, &v)
    return v as? String ?? "?"
}

// MARK: - App Delegate
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isChinese = true
    private var isWeType = false
    private var savedIsChinese = true
    private var shift = LoneShift()
    private var tap: CFMachPort?

    // 被动探测
    private var pendingVerify = false
    private var probeTimer: DispatchSourceTimer?
    private var lastFocusedEl: AXUIElement?
    private var textBefore: String?
    private var probeCount = 0

    func applicationDidFinishLaunching(_: Notification) {
        log("🟢 启动")
        initLED()
        syncInputSource()
        observeInputSource()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.installTap() }
        // 低频 tap 健康检查兜底（权限被撤等极端情况）
        Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            self?.ensureTapAlive()
        }
    }

    // MARK: 输入源

    private func checkWeType() -> Bool {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(src, kTISPropertyInputSourceID)
        else { return false }
        return (Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String) == weTypeID
    }

    private func syncInputSource() {
        let now = checkWeType()
        if now && !isWeType {
            isWeType = true
            isChinese = savedIsChinese
            setLED(isChinese)
            log("📝 切入 WeType → \(isChinese ? "中文" : "英文")")
        } else if !now && isWeType {
            savedIsChinese = isChinese
            isWeType = false
            setLED(false)
            log("📝 离开 WeType, 记住=\(savedIsChinese ? "中文" : "英文"), LED=off")
        }
    }

    private func observeInputSource() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDistributedCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, ptr, _, _, _ in
                guard let ptr = ptr else { return }
                let me = Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue()
                DispatchQueue.main.async { me.syncInputSource() }
            },
            "kTISNotifySelectedKeyboardInputSourceChanged" as CFString,
            nil, .deliverImmediately)
    }

    // MARK: Event Tap

    private func installTap() {
        if let old = tap { CFMachPortInvalidate(old); tap = nil }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: CGEventTapPlacement(rawValue: 0)!,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { proxy, type, event, refcon in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let r = refcon {
                        let d = Unmanaged<AppDelegate>.fromOpaque(r).takeUnretainedValue()
                        DispatchQueue.main.async { d.onTapDisabled() }
                    }
                    return nil
                }
                guard let r = refcon else { return Unmanaged.passUnretained(event) }
                let d = Unmanaged<AppDelegate>.fromOpaque(r).takeUnretainedValue()
                let kc = Int(event.getIntegerValueField(.keyboardEventKeycode))

                if type == .flagsChanged {
                    let sd = event.flags.contains(.maskShift)
                    if d.shift.handle(kc, sd) && d.isWeType {
                        d.isChinese.toggle()
                        setLED(d.isChinese)
                        log("🔑 \(d.isChinese ? "中文" : "英文") (Shift)")
                        d.scheduleProbe()
                    }
                } else if type == .keyDown {
                    d.shift.otherKey()
                    if d.pendingVerify && d.isWeType && letterKCs.contains(kc) {
                        d.startPassiveProbe()
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { log("❌ Tap 创建失败"); return }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetCurrent(),
            CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0), .commonModes)
        log("✅ Tap 已启动")
    }

    // MARK: — 被动探测（仅可靠判定）

    private func scheduleProbe() {
        pendingVerify = true
        probeTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 3)
        timer.setEventHandler { [weak self] in
            guard let self = self, self.pendingVerify else { return }
            self.pendingVerify = false
            log("⏱ 探测超时: Shift 后 3 秒未打字, pendingVerify 清除")
        }
        timer.resume()
        probeTimer = timer
    }

    private func startPassiveProbe() {
        pendingVerify = false
        probeTimer?.cancel()
        probeTimer = nil
        probeCount += 1
        let pid = probeCount

        lastFocusedEl = axFocused()
        guard let el = lastFocusedEl else {
            log("📊 探测[\(pid)]: axFocused()=nil, 跳过")
            return
        }

        // 读 role 帮助判断
        let role = axRole(el)
        let (markedAvail, hasMark) = axMarkedTextState(el)
        let (txtVal, txtAvail) = axTextValue(el)

        log("📊 探测[\(pid)] 开始: role=\(role) AXValue可用=\(txtAvail) AXMarkedText可用=\(markedAvail) 已有marked=\(hasMark) isChinese=\(isChinese ? "中" : "英")")

        // 如果已经有 marked text, 用户在中文打字中 → 跳过
        if hasMark {
            log("⚠️ 探测[\(pid)]: 已有 marked text, 跳过（用户正在中文输入）")
            lastFocusedEl = nil; textBefore = nil
            return
        }

        textBefore = txtVal

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self else { return }
            self.completePassiveProbe(pid: pid, el: el, txtBefore: txtVal, txtAvail: txtAvail)
        }
    }

    private func completePassiveProbe(pid: Int, el: AXUIElement, txtBefore: String?, txtAvail: Bool) {
        guard isWeType else {
            log("📊 探测[\(pid)]: isWeType=false, 丢弃"); return
        }

        // 读当前状态
        let (markedAvail, hasMark) = axMarkedTextState(el)
        let (txtAfter, _) = axTextValue(el)  // 只关心值, 不关心存在性
        let txtChanged = txtBefore != nil && txtAfter != nil && txtBefore! != txtAfter!

        log("📊 探测[\(pid)] 结果: hasMark=\(hasMark) markedAvail=\(markedAvail) txtBefore=\"\(txtBefore ?? "nil")\" txtAfter=\"\(txtAfter ?? "nil")\" txtChanged=\(txtChanged) 当前isChinese=\(isChinese ? "中" : "英")")

        // ---- 仅两个可靠分支 ----

        if hasMark {
            // ✅ WeType 创建了 inline 拼音 → 中文
            if !isChinese {
                isChinese = true; setLED(true)
                log("🔑 探测[\(pid)] 纠正→中文(marked text)")
            } else {
                log("📊 探测[\(pid)] 正确(中文, marked text)")
            }
        } else if txtChanged && markedAvail {
            // ✅ 文本变了 AND marked text 可用（说明不是因为没有 marked text 支持才没检测到）
            // → 字母输出到 app → 英文
            if isChinese {
                isChinese = false; setLED(false)
                log("🔑 探测[\(pid)] 纠正→英文(文本变化, marked可用)")
            } else {
                log("📊 探测[\(pid)] 正确(英文, 文本变化, marked可用)")
            }
        } else if txtChanged && !markedAvail {
            // ❓ 文本变了但 marked text 不可用 → 可能是中文确认了拼音, 无法判断
            log("📊 探测[\(pid)] 不确定(文本变了但marked不可用, 可能是中文确认拼音), 不纠正, isChinese保持=\(isChinese ? "中" : "英")")
        } else {
            // ❓ 无 marked text 且文本没变 → 无法判断
            let reason: String
            if !txtAvail { reason = "AXValue不可用" }
            else if txtBefore == nil { reason = "无文本基准值" }
            else { reason = "文本未变但无marked (非文本区/只读?)" }
            log("📊 探测[\(pid)] 不确定(\(reason)), 不纠正, isChinese保持=\(isChinese ? "中" : "英")")
        }

        lastFocusedEl = nil
        textBefore = nil
    }

    // MARK: — tap 失活

    private func onTapDisabled() {
        log("⚠️ Tap 被系统禁用，重建")
        installTap()
    }

    private func ensureTapAlive() {
        if tap == nil || !CGEvent.tapIsEnabled(tap: tap!) {
            log("⚠️ Tap 健康检查: 失活，重建")
            installTap()
        }
    }
}

// MARK: - 入口
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()