// NotchBattery — 沿着刘海外沿画一条线显示电量。
// 满电时线从左上沿刘海左边、底边、右边绕满一圈；电量越低线越短。
import Cocoa
import IOKit.ps

// ===== 可调参数 =====
let lineWidth: CGFloat = 0.5      // 线宽 (pt)，Retina 屏上 0.5pt = 1 个物理像素
let glowRadius: CGFloat = 8       // 辉光扩散半径 (pt)，0 = 无辉光
let glowWidth: CGFloat = 4        // 辉光层线宽 (pt)，越宽越亮
let glowAlpha: Float = 0.9        // 辉光强度 0–1
// 下面 4 个刘海形状尺寸都是在刘海高 32pt 时量的（16 寸 MBP 默认缩放）；
// 实际使用时按「当前刘海高度 / 32」等比例换算，换缩放或换机型都跟着变
let refNotchHeight: CGFloat = 32
// 刘海底部圆角（按实拍照片量出来的）：
let cornerWidth: CGFloat = 10     // 圆角沿底边方向的长度 (pt)
let cornerHeight: CGFloat = 8     // 圆角沿竖边方向的长度 (pt)
let cornerSharpness: CGFloat = 1.8 // 形状：2 = 椭圆弧；越小转角中段越往里收（离直角顶点越远），越大越方
let sideInset: CGFloat = 1        // 系统报的刘海比实物每边宽约 1pt，两条竖边往里收这么多
let topFlare: CGFloat = 4.6      // 屏幕在刘海两旁顶端的圆角半径 (pt，照片实测)，线两端沿它弯；0 = 直上直下
let flareSweep: CGFloat = 45     // 两端沿圆角弯多少度就停 (0–90)，越小弯的部分越短
let gap: CGFloat = 0              // 线与刘海边缘的间距 (pt)
let trackAlpha: CGFloat = 0.12    // 未填充部分的淡色底轨透明度，0 = 不显示
let showWithin: CGFloat = 60      // 鼠标距刘海这么近时完全显示 (pt)
let hideBeyond: CGFloat = 180     // 超过这个距离完全隐藏，中间渐变 (pt)
let fadeInMin: Double = 0.2       // 从全隐到全显最少用时 (秒)，鼠标再快也不会突然出现
let fadeOutMin: Double = 0.2      // 从全显到全隐最少用时 (秒)
let startupShow: Double = 1.5     // 启动后不管鼠标在哪都先显示这么久 (秒)，0 = 不提示
let lowBattery = 20               // 低于此电量（且没开低电量模式）显示红色
let blinkPeriod: Double = 4       // 高电量模式下辉光一次明暗循环的秒数
// 充电：空着的那段路径上有小点从末端流向线头
let flowDotSize: CGFloat = 1.5    // 小点直径 (pt)
let flowSpacing: CGFloat = 24     // 小点间距 (pt)
let flowSpeed: CGFloat = 24       // 流动速度 (pt/秒)
let flowGlow: CGFloat = 3         // 小点辉光：每个点下面垫一个同色模糊大点，模糊半径 (pt)，0 = 无
let flowGlowSize: CGFloat = 4     // 模糊大点的直径 (pt)，越大光晕越大越亮
let flowGlowAlpha: Float = 0.8    // 光晕强度 0–1
// 接着电源但没在充电（充电器功率不够等）：小点更慢、更暗
let idleFlowSpeed: CGFloat = 5    // 流动速度 (pt/秒)
let idleFlowAlpha: Float = 0.35   // 透明度 0–1

// 调试：--level 50 固定显示 50%，--charging 模拟充电，--lowpower / --highpower 模拟模式
let args = CommandLine.arguments
let levelOverride: Int? = args.firstIndex(of: "--level").flatMap { i in
    i + 1 < args.count ? Int(args[i + 1]) : nil
}
let chargingOverride = args.contains("--charging")
let pluggedOverride = args.contains("--plugged")   // 模拟接着电但没在充电
let lowPowerOverride = args.contains("--lowpower")
let highPowerOverride = args.contains("--highpower")

/// 系统「能耗模式」按电源分别设置；键名虽叫 LowPowerMode，值 0 自动 / 1 低电量 / 2 高性能
@_silgen_name("IOPMCopyActivePMPreferences") func IOPMCopyActivePMPreferences() -> Unmanaged<CFDictionary>?
func highPowerMode(onAC: Bool) -> Bool {
    guard let all = IOPMCopyActivePMPreferences()?.takeRetainedValue() as? [String: Any],
          let p = all[onAC ? "AC Power" : "Battery Power"] as? [String: Any] else { return false }
    return p["LowPowerMode"] as? Int == 2 || p["HighPowerMode"] as? Int == 1
}

struct Battery {
    var level: Int        // 0–100
    var charging: Bool
    var onAC: Bool
}

func readBattery() -> Battery? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let cur = d[kIOPSCurrentCapacityKey] as? Int,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return Battery(level: cur * 100 / max,
                       charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                       onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
    return nil
}

/// 无边框窗口默认会被挤到菜单栏下方，这里不让系统改位置。
final class OverlayWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: OverlayWindow?
    let track = CAShapeLayer()
    let glow = CAShapeLayer()   // 线下方一条更宽、模糊的同色线
    let bar = CAShapeLayer()
    let lineGroup = CALayer()   // 装 glow + bar
    let flow = CAShapeLayer()   // 充电时空段上流动的小点
    let flowHalo = CAShapeLayer() // 小点下面同步移动的模糊大点 = 光晕
    let flowGroup = CALayer()   // 装 flowHalo + flow，统一控制显示和亮度
    var flowMode = -1           // 0 不显示 / 1 只接电 / 2 充电中
    var source: CFRunLoopSource?
    var notchRect = NSRect.zero   // 屏幕坐标
    var targetAlpha: CGFloat = 0
    var fadeTimer: Timer?
    var lastTick: CFTimeInterval = 0
    var showUntil: CFTimeInterval = 0   // 启动后先亮一下，告诉用户已经开了

    /// 运行中再双击 app（或从聚焦搜索打开）= 退出，不需要菜单栏图标
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        // 已有一份在运行（可能是另一个位置的拷贝）：把它关掉，自己也退出 = 开关
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.notchbattery")
            .filter { $0.processIdentifier != me.processIdentifier }
        if !others.isEmpty {
            others.forEach { $0.terminate() }
            exit(0)
        }
        showUntil = CACurrentMediaTime() + startupShow
        DispatchQueue.main.asyncAfter(deadline: .now() + startupShow + 0.05) { [weak self] in self?.updateVisibility() }
        rebuild()
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            self?.updateVisibility()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // 电量变化时系统回调，不轮询
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            Unmanaged<AppDelegate>.fromOpaque(ctx!).takeUnretainedValue().update()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            source = src
        }
        // 低电量模式开关有系统通知；切换高性能模式没有，靠每 5 秒顺带检查一次
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.update()
        }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.update() }
    }

    /// 找带刘海的内建屏，按刘海位置建窗口并画路径
    @objc func rebuild() {
        window?.orderOut(nil)
        window = nil
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return }

        let f = screen.frame
        let notchH = screen.safeAreaInsets.top
        let notchMinX = f.minX + left.width
        let notchW = f.width - left.width - right.width
        let pad = glowWidth + gap + glowRadius * 2 + 2
        notchRect = NSRect(x: notchMinX, y: f.maxY - notchH, width: notchW, height: notchH)

        let frame = NSRect(x: notchMinX - pad, y: f.maxY - notchH - pad,
                           width: notchW + pad * 2, height: notchH + pad)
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
        view.layer!.isHidden = true   // 窗口初始全透明
        w.contentView = view

        // 刘海在窗口坐标中：x ∈ [pad, pad+notchW]，y ∈ [pad, 顶]
        let o = gap + lineWidth / 2                 // 线中心到刘海边缘的距离
        let k = notchH / refNotchHeight
        let top = frame.height, x0 = pad + sideInset * k, x1 = pad + notchW - sideInset * k, y0 = pad
        let cw = cornerWidth * k, ch = cornerHeight * k, fl = topFlare * k
        let path = CGMutablePath()
        // 左端：沿屏幕在刘海旁的圆角走（与它同圆心、半径小半个线宽，整条线落在有像素的一侧）
        let sweep = min(90, max(0, flareSweep)) * .pi / 180
        if fl > o {
            let c = CGPoint(x: x0 - fl, y: top - fl), rr = fl - o
            path.move(to: CGPoint(x: c.x + rr * cos(sweep), y: c.y + rr * sin(sweep)))
            path.addArc(center: c, radius: rr, startAngle: sweep, endAngle: 0, clockwise: true)
        } else {
            path.move(to: CGPoint(x: x0 - o, y: top))
        }
        path.addLine(to: CGPoint(x: x0 - o, y: y0 + ch))
        // 底部两角用超椭圆 |x/A|^n + |y/B|^n = 1 的四分之一，n = cornerSharpness
        let A = cw + o, B = ch + o, e = 2 / cornerSharpness, steps = 48
        func corner(cx: CGFloat, sx: CGFloat, reverse: Bool) {
            for i in 1...steps {
                let k = reverse ? steps - i : i
                let t = CGFloat(k) / CGFloat(steps) * .pi / 2
                path.addLine(to: CGPoint(x: cx + sx * A * pow(cos(t), e), y: y0 + ch - B * pow(sin(t), e)))
            }
        }
        corner(cx: x0 + cw, sx: -1, reverse: false)   // 左下：从左边竖线弯到底边
        path.addLine(to: CGPoint(x: x1 - cw, y: y0 - o))
        corner(cx: x1 - cw, sx: 1, reverse: true)     // 右下：从底边弯到右边竖线
        // 右端：同左端，镜像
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
        view.layer!.addSublayer(flowGroup)
        flowGroup.addSublayer(flowHalo)
        flowGroup.addSublayer(flow)
        // 小点 = 长度 0 的虚线段 + 圆头；虚线相位匀速增加，点就沿路径往起点方向移动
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
        track.strokeColor = NSColor.white.withAlphaComponent(trackAlpha).cgColor
        track.lineCap = .butt
        // 辉光：宽线做高斯模糊（边缘柔和，不会像一条粗线）；细线本身再带一圈紧贴的小光晕
        view.layerUsesCoreImageFilters = true
        glow.lineWidth = glowWidth
        glow.opacity = glowRadius > 0 ? glowAlpha : 0
        glow.filters = glowRadius > 0 ? [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: glowRadius / 2])!] : nil
        bar.shadowOffset = .zero
        bar.shadowRadius = 2
        bar.shadowOpacity = glowRadius > 0 ? 1 : 0

        window = w
        w.orderFrontRegardless()
        update()
        updateVisibility()
    }

    /// 按鼠标到刘海的距离渐显渐隐
    func updateVisibility() {
        guard let w = window else { return }
        let p = NSEvent.mouseLocation
        let dx = max(notchRect.minX - p.x, 0, p.x - notchRect.maxX)
        let dy = max(notchRect.minY - p.y, 0, p.y - notchRect.maxY)
        let d = (dx * dx + dy * dy).squareRoot()
        targetAlpha = min(1, max(0, (hideBeyond - d) / (hideBeyond - showWithin)))
        if CACurrentMediaTime() < showUntil { targetAlpha = 1 }

        // 变亮变暗都限速，由计时器逐帧推进
        if abs(w.alphaValue - targetAlpha) > 0.005, fadeTimer == nil {
            lastTick = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.fadeStep() }
            RunLoop.main.add(t, forMode: .common)
            fadeTimer = t
        }
    }

    func fadeStep() {
        guard let w = window else { fadeTimer?.invalidate(); fadeTimer = nil; return }
        let now = CACurrentMediaTime()
        let dt = now - lastTick, cur = w.alphaValue
        let next = targetAlpha > cur ? min(targetAlpha, cur + CGFloat(dt / fadeInMin))
                                     : max(targetAlpha, cur - CGFloat(dt / fadeOutMin))
        lastTick = now
        w.alphaValue = next
        w.contentView?.layer?.isHidden = next <= 0   // 完全隐藏时停掉所有图层绘制和动画渲染
        if next == targetAlpha { fadeTimer?.invalidate(); fadeTimer = nil }
    }

    func update() {
        guard var b = readBattery() else { return }
        if let lv = levelOverride { b.level = max(0, min(100, lv)) }
        if chargingOverride { b.charging = true }
        if pluggedOverride { b.charging = false; b.onAC = true }

        let lowPower = lowPowerOverride || ProcessInfo.processInfo.isLowPowerModeEnabled
        let highPower = highPowerOverride || (!lowPower && highPowerMode(onAC: b.onAC))

        // 低电量模式：黄；没开低电量模式且电量 < 20：红；其余：绿
        let color: NSColor = lowPower ? .systemYellow : b.level < lowBattery ? .systemRed : .systemGreen
        for l in [glow, bar] {
            l.strokeColor = color.cgColor
            l.shadowColor = color.cgColor
            l.strokeEnd = CGFloat(b.level) / 100
        }

        // 插着电时空段上的小点流向线头：真在充电 → 正常速度；只接电没充 → 慢且暗
        for l in [flowHalo, flow] {
            l.strokeColor = color.cgColor
            l.shadowColor = color.cgColor
            l.strokeStart = CGFloat(b.level) / 100
        }
        let mode = (!b.onAC && !b.charging) || b.level >= 100 ? 0 : b.charging ? 2 : 1
        flowGroup.isHidden = mode == 0
        flowGroup.opacity = mode == 1 ? idleFlowAlpha : 1
        if mode != flowMode { [flowHalo, flow].forEach { $0.removeAnimation(forKey: "flow") }; flowMode = mode }
        if mode != 0, flow.animation(forKey: "flow") == nil {
            // 同一时刻加到两层上，起点一致，光晕和点始终对齐
            let a = CABasicAnimation(keyPath: "lineDashPhase")
            a.fromValue = 0; a.toValue = flowSpacing
            a.duration = Double(flowSpacing / (mode == 2 ? flowSpeed : idleFlowSpeed)); a.repeatCount = .infinity
            a.beginTime = flow.convertTime(CACurrentMediaTime(), from: nil)
            flowHalo.add(a, forKey: "flow")
            flow.add(a, forKey: "flow")
        }
        // 高电量模式时辉光慢速闪烁
        setLoop(on: highPower, layer: glow, key: "blink", from: glow.opacity, to: glow.opacity * 0.1, half: blinkPeriod / 2)
    }

    func setLoop(on: Bool, layer: CALayer, key: String, from: Float, to: Float, half: Double) {
        guard on else { layer.removeAnimation(forKey: key); return }
        guard layer.animation(forKey: key) == nil else { return }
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
