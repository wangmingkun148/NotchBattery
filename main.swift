// NotchBattery: 绕着 MacBook 刘海外沿画一条线显示电量
// 满电时沿左、下、右三边画满，电量越低线越短
import Cocoa
import Darwin
import IOKit.ps

// 可调参数
let lineWidth: CGFloat = 0.5      // 线宽 (pt)，Retina 屏上 0.5pt 就是 1 物理像素
let glowRadius: CGFloat = 8       // 外发光模糊半径 (pt)，设 0 关闭
let glowWidth: CGFloat = 4        // 发光层线宽 (pt)，越宽越亮
let glowAlpha: Float = 0.9        // 发光强度 (0-1)
// 下面几个刘海尺寸是在 16 寸 MBP 默认缩放（刘海高 32pt）下实拍量出来的，
// 运行时会按当前刘海高度等比换算
let refNotchHeight: CGFloat = 32
let cornerWidth: CGFloat = 10     // 底部圆角水平长度 (pt)
let cornerHeight: CGFloat = 8     // 底部圆角竖直长度 (pt)
let cornerSharpness: CGFloat = 1.8 // 圆角曲率：2 是标准椭圆，越小越往里收，越大越方
let sideInset: CGFloat = 1        // 系统返回的刘海比实物每边宽约 1pt，两条竖边往里收一点
let topFlare: CGFloat = 4.6       // 刘海两侧顶端的屏幕圆角半径 (pt，实拍量得)，设 0 不外弯
let flareSweep: CGFloat = 45      // 两端沿顶部圆角拐的角度 (0-90)
let gap: CGFloat = 0              // 线离刘海边缘的间距 (pt)
let trackAlpha: CGFloat = 0.12    // 剩余电量的暗色底轨透明度，设 0 隐藏
let showWithin: CGFloat = 60      // 鼠标离刘海这个距离以内全显 (pt)
let hideBeyond: CGFloat = 180     // 超过这个距离全隐，中间线性过渡 (pt)
let fadeInMin: Double = 0.2       // 最快淡入时长 (秒)，防止鼠标快划过去时闪现
let fadeOutMin: Double = 0.2      // 最快淡出时长 (秒)
let startupShow: Double = 1.5     // 启动后先亮几秒提示已打开，设 0 不亮
let lowBattery = 20               // 低于这个电量变红（开了低电量模式仍显示黄色）
let blinkPeriod: Double = 4       // 高性能模式下光晕闪烁周期 (秒)

// 插着电时，线还没画到的那段上有小点往线头流
let flowDotSize: CGFloat = 1.5    // 小点直径 (pt)
let flowSpacing: CGFloat = 24     // 小点间距 (pt)
let flowSpeed: CGFloat = 24       // 正在充电时的流速 (pt/秒)
let flowGlow: CGFloat = 3         // 小点光晕模糊半径 (pt)，每个点下面垫一个同色模糊大点，设 0 关闭
let flowGlowSize: CGFloat = 4     // 光晕大点直径 (pt)，越大越亮
let flowGlowAlpha: Float = 0.8    // 光晕强度 (0-1)
// 接着电但没在充（比如充电器功率不够）：小点流得慢、颜色暗
let idleFlowSpeed: CGFloat = 5    // 流速 (pt/秒)
let idleFlowAlpha: Float = 0.35   // 透明度 (0-1)

// 调试参数：--level 50 固定电量，--charging 模拟充电，--plugged 模拟接着电但没在充，--lowpower / --highpower 模拟电源模式
let args = CommandLine.arguments
let levelOverride: Int? = args.firstIndex(of: "--level").flatMap { i in
    i + 1 < args.count ? Int(args[i + 1]) : nil
}
let chargingOverride = args.contains("--charging")
let pluggedOverride = args.contains("--plugged")
let lowPowerOverride = args.contains("--lowpower")
let highPowerOverride = args.contains("--highpower")

private typealias CopyPowerPreferences = @convention(c) () -> UnsafeRawPointer?

// 用 IOKit 私有接口读高性能模式（拿不到就跳过），不 dlclose 避免函数指针失效
private let copyPowerPreferences: CopyPowerPreferences? = {
    guard let framework = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL) else { return nil }
    guard let symbol = dlsym(framework, "IOPMCopyActivePMPreferences") else {
        dlclose(framework)
        return nil
    }
    return unsafeBitCast(symbol, to: CopyPowerPreferences.self)
}()

// 新版 macOS 部分机型用 LowPowerMode == 2 表示高性能模式
private func highPowerMode(onAC: Bool) -> Bool {
    guard let preferences = copyPowerPreferences?(),
          let all = Unmanaged<CFDictionary>.fromOpaque(preferences).takeRetainedValue() as? [String: Any],
          let p = all[onAC ? "AC Power" : "Battery Power"] as? [String: Any] else { return false }
    return p["LowPowerMode"] as? Int == 2 || p["HighPowerMode"] as? Int == 1
}

struct Battery {
    let level: Int        // 0-100
    let charging: Bool
    let onAC: Bool
}

func readBattery() -> Battery? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() else { return nil }
    let list = sources as [CFTypeRef]
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let cur = d[kIOPSCurrentCapacityKey] as? Int, cur >= 0,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return Battery(level: min(cur, max) * 100 / max,
                       charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                       onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
    return nil
}

// 默认会把无边框窗口挤到菜单栏下面，重写后不让系统改位置
final class OverlayWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: OverlayWindow?
    let track = CAShapeLayer()
    let glow = CAShapeLayer()   // 垫在下面的宽模糊层，做出外发光
    let bar = CAShapeLayer()
    let lineGroup = CALayer()   // 装 glow 和 bar
    let flow = CAShapeLayer()   // 插电时空段上流动的小点
    let flowHalo = CAShapeLayer() // 跟着小点一起动的模糊大点，做光晕
    let flowGroup = CALayer()   // 装 flowHalo 和 flow，统一控制显示和亮度
    private var flowMode = -1   // 0 不显示 / 1 只接电 / 2 充电中 / -1 待定
    private var source: CFRunLoopSource?
    private var mouseMonitor: Any?
    private var pendingRefresh: DispatchWorkItem?
    private var battery: Battery?
    private var batteryReadFailed = false
    private var lowPower = lowPowerOverride || ProcessInfo.processInfo.isLowPowerModeEnabled
    private var highPower = false
    private var renderedLevel: Int?
    private var renderedColor: NSColor?
    private var visibleTimer: Timer?
    var notchRect = NSRect.zero   // 屏幕坐标
    var targetAlpha: CGFloat = 0
    var fadeTimer: Timer?
    var lastTick: CFTimeInterval = 0
    var showUntil: CFTimeInterval = 0   // 启动后先强行亮到这个时间点

    // 运行中再打开一次就退出，直接当开关用
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        // 已经跑着另一个实例（比如放在别的目录）的话，一起关掉
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.notchbattery")
            .filter { $0.processIdentifier != me.processIdentifier }
        if !others.isEmpty {
            others.forEach { $0.terminate() }
            exit(0)
        }
        showUntil = CACurrentMediaTime() + startupShow
        DispatchQueue.main.asyncAfter(deadline: .now() + startupShow + 0.05) { [weak self] in self?.updateVisibility() }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            self?.updateVisibility()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(displayChanged(_:)), name: name, object: nil)
        }

        // 正常靠系统通知刷电量，注册失败就在线条显示时定时重试
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx = ctx else { return }
            let app = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { app.refreshBattery() }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            source = src
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshLowPowerMode() }
        }
        refreshBattery()
        refreshOverlay()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pendingRefresh?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        fadeTimer?.invalidate()
        visibleTimer?.invalidate()
        if let source = source { CFRunLoopSourceInvalidate(source) }
        if let mouseMonitor = mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }

    @objc private func displayChanged(_ note: Notification) {
        // 切换桌面时鼠标可能一直没动，转场结束后再校正一次窗口层级。
        if note.name == NSWorkspace.activeSpaceDidChangeNotification {
            updateVisibility(restoreOrder: true)
        }
        scheduleRefresh()
    }

    private func scheduleRefresh(retries: Int = 2) {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingRefresh = nil
            self.refreshOverlay(retries: retries)
            if self.window != nil { self.refreshBattery() }
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func removeOverlay() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        window?.orderOut(nil)
        window = nil
        updateVisibleChecks()
        updateAnimations()
    }

    // 屏幕参数可能在转场中短暂缺失，确认没有刘海屏后才移除窗口。
    private func refreshOverlay(retries: Int = 2) {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else {
            if retries > 0 {
                scheduleRefresh(retries: retries - 1)
            } else {
                removeOverlay()
            }
            return
        }

        let f = screen.frame
        let notchH = screen.safeAreaInsets.top
        let notchMinX = f.minX + left.width
        let notchW = f.width - left.width - right.width
        let pad = glowWidth + gap + glowRadius * 2 + 2
        let rect = NSRect(x: notchMinX, y: f.maxY - notchH, width: notchW, height: notchH)

        let frame = NSRect(x: notchMinX - pad, y: f.maxY - notchH - pad,
                           width: notchW + pad * 2, height: notchH + pad)
        if notchRect == rect, window?.frame == frame, track.contentsScale == screen.backingScaleFactor {
            updateVisibility(restoreOrder: true)
            return
        }
        removeOverlay()
        notchRect = rect
        let w = OverlayWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.setFrame(frame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        w.contentView = view

        // 窗口坐标系下刘海的范围：x 在 [pad, pad+notchW]，y 在 [pad, 顶]
        let o = gap + lineWidth / 2                 // 线中心到刘海边缘的距离
        let k = notchH / refNotchHeight
        let top = frame.height, x0 = pad + sideInset * k, x1 = pad + notchW - sideInset * k, y0 = pad
        let cw = cornerWidth * k, ch = cornerHeight * k, fl = topFlare * k
        let path = CGMutablePath()
        // 左端沿刘海旁的屏幕圆角外弯，半径减掉 o 让整条线落在亮屏区
        let sweep = min(90, max(0, flareSweep)) * .pi / 180
        if fl > o {
            let c = CGPoint(x: x0 - fl, y: top - fl), rr = fl - o
            path.move(to: CGPoint(x: c.x + rr * cos(sweep), y: c.y + rr * sin(sweep)))
            path.addArc(center: c, radius: rr, startAngle: sweep, endAngle: 0, clockwise: true)
        } else {
            path.move(to: CGPoint(x: x0 - o, y: top))
        }
        path.addLine(to: CGPoint(x: x0 - o, y: y0 + ch))
        // 底部两角用 1/4 超椭圆 |x/A|^n + |y/B|^n = 1 拟合，n = cornerSharpness
        let A = cw + o, B = ch + o, e = 2 / cornerSharpness, steps = 48
        func corner(cx: CGFloat, sx: CGFloat, reverse: Bool) {
            for i in 1...steps {
                let k = reverse ? steps - i : i
                let t = CGFloat(k) / CGFloat(steps) * .pi / 2
                path.addLine(to: CGPoint(x: cx + sx * A * pow(cos(t), e), y: y0 + ch - B * pow(sin(t), e)))
            }
        }
        corner(cx: x0 + cw, sx: -1, reverse: false)   // 左下角：竖边转底边
        path.addLine(to: CGPoint(x: x1 - cw, y: y0 - o))
        corner(cx: x1 - cw, sx: 1, reverse: true)     // 右下角：底边转竖边
        // 右端和左端对称
        if fl > o {
            path.addLine(to: CGPoint(x: x1 + o, y: top - fl))
            path.addArc(center: CGPoint(x: x1 + fl, y: top - fl), radius: fl - o,
                        startAngle: .pi, endAngle: .pi - sweep, clockwise: true)
        } else {
            path.addLine(to: CGPoint(x: x1 + o, y: top))
        }

        lineGroup.removeFromSuperlayer()
        lineGroup.frame = view.bounds
        flowGroup.removeFromSuperlayer()
        flowGroup.frame = view.bounds
        for l in [track, glow, bar, flowHalo, flow] {
            l.removeFromSuperlayer()
            l.frame = view.bounds
            l.path = path
            l.fillColor = nil
            l.lineWidth = lineWidth
            l.lineCap = .round
            l.contentsScale = screen.backingScaleFactor
        }
        view.layer!.addSublayer(track)
        view.layer!.addSublayer(lineGroup)
        lineGroup.addSublayer(glow)
        lineGroup.addSublayer(bar)
        track.strokeColor = NSColor.white.withAlphaComponent(trackAlpha).cgColor
        track.lineCap = .butt
        // 宽线做高斯模糊当外发光，细线自己再带一圈紧贴的小阴影提亮边缘
        view.layerUsesCoreImageFilters = true
        glow.lineWidth = glowWidth
        glow.opacity = glowRadius > 0 ? glowAlpha : 0
        glow.filters = glowRadius > 0 ? [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: glowRadius / 2])!] : nil
        bar.shadowOffset = .zero
        bar.shadowRadius = 2
        bar.shadowOpacity = glowRadius > 0 ? 1 : 0
        // 小点 = 长度 0 的虚线段 + 圆头；虚线相位匀速增加，点就沿路径往起点方向移动
        view.layer!.addSublayer(flowGroup)
        flowGroup.addSublayer(flowHalo)
        flowGroup.addSublayer(flow)
        for l in [flowHalo, flow] {
            l.lineDashPattern = [0, NSNumber(value: Double(flowSpacing))]
            l.strokeEnd = 1
            l.removeAllAnimations()
        }
        flow.lineWidth = flowDotSize
        flow.shadowOffset = .zero
        flow.shadowRadius = 1
        flow.shadowOpacity = flowGlow > 0 ? 1 : 0
        flowHalo.lineWidth = flowGlowSize
        flowHalo.opacity = flowGlow > 0 ? flowGlowAlpha : 0
        flowHalo.filters = flowGlow > 0 ? [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: flowGlow / 2])!] : nil
        flowGroup.isHidden = true
        flowMode = -1

        window = w
        updateVisibility()
    }

    // 按鼠标到刘海的距离算目标透明度
    func updateVisibility(restoreOrder: Bool = false) {
        guard let w = window else { return }
        let p = NSEvent.mouseLocation
        let dx = max(notchRect.minX - p.x, 0, p.x - notchRect.maxX)
        let dy = max(notchRect.minY - p.y, 0, p.y - notchRect.maxY)
        let d = (dx * dx + dy * dy).squareRoot()
        targetAlpha = min(1, max(0, (hideBeyond - d) / (hideBeyond - showWithin)))
        if CACurrentMediaTime() < showUntil { targetAlpha = 1 }

        // 透明度不变时不会进入 fadeStep，仍需恢复被系统移出前台的窗口。
        if targetAlpha > 0, w.alphaValue > 0, restoreOrder || !w.isVisible {
            showOverlay(w)
        }

        // 限制淡入淡出速度，用定时器逐帧推进
        if fadeTimer == nil, w.alphaValue != targetAlpha,
           targetAlpha == 0 || abs(w.alphaValue - targetAlpha) > 0.005 {
            lastTick = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(fadeStep),
                          userInfo: nil, repeats: true)
            RunLoop.main.add(t, forMode: .common)
            fadeTimer = t
        }
    }

    @objc private func fadeStep() {
        guard let w = window else { fadeTimer?.invalidate(); fadeTimer = nil; return }
        let now = CACurrentMediaTime()
        let dt = now - lastTick, cur = w.alphaValue
        let next = targetAlpha > cur ? min(targetAlpha, cur + CGFloat(dt / fadeInMin))
                                     : max(targetAlpha, cur - CGFloat(dt / fadeOutMin))
        lastTick = now
        w.alphaValue = next
        if next > 0, !w.isVisible {
            showOverlay(w)
        } else if next == 0 {
            w.orderOut(nil)
            updateVisibleChecks()
            updateAnimations()
        }
        if next == targetAlpha { fadeTimer?.invalidate(); fadeTimer = nil }
    }

    private func showOverlay(_ w: OverlayWindow) {
        w.orderFrontRegardless()
        if needsBatteryRetry { refreshBattery() }
        updateVisibleChecks()
        updateAnimations()
    }

    private func refreshBattery() {
        let previousSource = battery?.onAC
        let wasRetrying = needsBatteryRetry
        let reading = readBattery()
        batteryReadFailed = reading == nil
        if let reading = reading { battery = reading }
        updateBatteryLine()
        if previousSource != battery?.onAC || wasRetrying != needsBatteryRetry { updateVisibleChecks() }
        updateAnimations()
    }

    private func refreshLowPowerMode() {
        lowPower = lowPowerOverride || ProcessInfo.processInfo.isLowPowerModeEnabled
        updateBatteryLine()
        updateVisibleChecks()
        updateAnimations()
    }

    private func updateBatteryLine() {
        guard let level = levelOverride.map({ max(0, min(100, $0)) }) ?? battery?.level else { return }
        // 低电量模式变黄，低于阈值变红，平时绿色
        let color: NSColor = lowPower ? .systemYellow : level < lowBattery ? .systemRed : .systemGreen
        if color != renderedColor {
            let strokeColor = color.cgColor
            glow.strokeColor = strokeColor
            bar.strokeColor = strokeColor
            bar.shadowColor = strokeColor
            for l in [flowHalo, flow] { l.strokeColor = strokeColor; l.shadowColor = strokeColor }
            renderedColor = color
        }
        if level != renderedLevel {
            glow.strokeEnd = CGFloat(level) / 100
            bar.strokeEnd = CGFloat(level) / 100
            flowHalo.strokeStart = CGFloat(level) / 100
            flow.strokeStart = CGFloat(level) / 100
            renderedLevel = level
        }
    }

    private var needsBatteryRetry: Bool { source == nil || battery == nil || batteryReadFailed }

    private var canCheckHighPower: Bool {
        glowRadius > 0 && !highPowerOverride && !lowPower && battery != nil && copyPowerPreferences != nil
    }

    private func updateVisibleChecks() {
        guard window?.isVisible == true, canCheckHighPower || needsBatteryRetry else {
            visibleTimer?.invalidate()
            visibleTimer = nil
            highPower = false
            return
        }
        refreshHighPowerMode()
        guard visibleTimer == nil else { return }
        let timer = Timer(timeInterval: 5, target: self, selector: #selector(checkVisiblePower),
                          userInfo: nil, repeats: true)
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        visibleTimer = timer
    }

    @objc private func checkVisiblePower() {
        if needsBatteryRetry { refreshBattery() }
        refreshHighPowerMode()
    }

    private func refreshHighPowerMode() {
        let enabled = canCheckHighPower && battery.map { highPowerMode(onAC: $0.onAC) } == true
        guard enabled != highPower else { return }
        highPower = enabled
        updateAnimations()
    }

    private func updateAnimations() {
        let visible = window?.isVisible == true && (renderedLevel ?? 0) > 0
        let charging = !pluggedOverride && (chargingOverride || battery?.charging == true)
        let onAC = pluggedOverride || battery?.onAC == true
        // 插着电时空段上的小点往线头流：正在充电流得快，只接电没在充就慢且暗，线条隐藏时停掉
        let mode = !visible || (renderedLevel ?? 100) >= 100 || !(charging || onAC) ? 0 : charging ? 2 : 1
        setFlow(mode)
        // 高性能模式下外发光慢闪
        setLoop(on: visible && glowRadius > 0 && (highPowerOverride || highPower),
                layer: glow, key: "blink", from: glow.opacity, to: glow.opacity * 0.1, half: blinkPeriod / 2)
    }

    private func setFlow(_ mode: Int) {
        guard mode != flowMode else { return }
        flowMode = mode
        for l in [flowHalo, flow] { l.removeAnimation(forKey: "flow") }
        flowGroup.isHidden = mode == 0
        guard mode != 0 else { return }
        flowGroup.opacity = mode == 1 ? idleFlowAlpha : 1
        // 同一时刻加到两层上，起点一致，光晕和点始终对齐
        let a = CABasicAnimation(keyPath: "lineDashPhase")
        a.fromValue = 0; a.toValue = flowSpacing
        a.duration = Double(flowSpacing / (mode == 2 ? flowSpeed : idleFlowSpeed)); a.repeatCount = .infinity
        a.beginTime = flow.convertTime(CACurrentMediaTime(), from: nil)
        flowHalo.add(a, forKey: "flow")
        flow.add(a, forKey: "flow")
    }

    func setLoop(on: Bool, layer: CALayer, key: String, from: Float, to: Float, half: Double) {
        guard on != (layer.animation(forKey: key) != nil) else { return }
        guard on else { layer.removeAnimation(forKey: key); return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from; a.toValue = to
        a.duration = half; a.autoreverses = true; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(a, forKey: key)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
