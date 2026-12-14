//
//  AppDelegate.swift
//  Launchboard
//

import AppKit
import SwiftUI
import Carbon.HIToolbox

// MARK: - 창 / 앱

extension NSAlert {
    /// Launchboard 창이 메뉴 막대 위 레벨에 있어도 경고창이 그 아래로 숨지 않게 띄움.
    /// runModal은 경고창 레벨을 모달 패널 레벨로 되돌리므로, 경고창이 떠 있는 동안
    /// Launchboard 창을 그보다 낮은 레벨로 잠시 내렸다가 다시 올림
    @MainActor
    func runModalAboveLauncher() -> NSApplication.ModalResponse {
        guard let launcher = AppDelegate.shared?.window, launcher.isVisible,
              launcher.level >= .modalPanel else { return runModal() }
        let saved = launcher.level
        launcher.level = .floating
        defer { if launcher.isVisible { launcher.level = saved } }
        return runModal()
    }
}

final class LauncherWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // 검색창 등 입력란의 커서를 macOS 27 앱 보기처럼 빛나는 모양으로 바꿈.
    // SwiftUI 입력란은 자기 전용 편집기를 써야 해서 편집기는 그대로 두고 커서만 꾸밈
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        if let textView = editor as? NSTextView { GlowCaret.apply(to: textView) }
        return editor
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        if let textView = firstResponder as? NSTextView { GlowCaret.apply(to: textView) }
        return ok
    }
}

/// macOS 27 앱 보기처럼 커서(삽입 표시)를 흰 막대 + 둘레에 은은한 빛(위는 파랑, 아래는 주황)으로 그림
enum GlowCaret {
    /// 위에서 아래 순서의 빛 색
    private static let glowColors: [NSColor] = [
        NSColor(red: 0.45, green: 0.72, blue: 1.0, alpha: 1),    // 파랑
        NSColor(red: 0.85, green: 0.6, blue: 1.0, alpha: 1),     // 보라
        NSColor(red: 1.0, green: 0.78, blue: 0.42, alpha: 1),    // 주황
    ]
    private static let width: CGFloat = 2.5

    @MainActor
    static func apply(to textView: NSTextView) {
        textView.insertionPointColor = .clear   // 기본 파란 막대는 감추고 직접 그린 것만 보이게
        // 커서 뷰는 편집기 바깥의 오버레이에 편집이 시작된 뒤 생기므로,
        // 창 전체에서 조금씩 시간을 두고 찾아 꾸밈
        for delay in [0.0, 0.05, 0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak textView] in
                if let root = textView?.window?.contentView?.superview { decorateIndicators(in: root) }
            }
        }
    }

    // macOS 14 이상: 커서는 NSTextInsertionIndicator 하위 뷰가 그림
    @MainActor
    private static func decorateIndicators(in view: NSView) {
        for sub in view.subviews {
            if let indicator = sub as? NSTextInsertionIndicator {
                decorate(indicator)
            } else {
                decorateIndicators(in: sub)
            }
        }
    }

    @MainActor
    private static func decorate(_ indicator: NSTextInsertionIndicator) {
        // 커서 뷰 자체는 폭이 0이고, 실제 막대는 안쪽 레이어가 그리며 깜빡임도 그 레이어의 투명도로 함.
        // 그 레이어 안에 빛과 흰 막대를 넣어 깜빡임을 그대로 따르게 함
        guard let bar = indicator.layer?.sublayers?.first(where: { !$0.isHidden && $0.frame.width > 0 && $0.frame.width < 4 }),
              bar.sublayers?.contains(where: { $0.name == "glow" }) != true else { return }
        indicator.color = .clear
        indicator.layer?.masksToBounds = false
        bar.masksToBounds = false

        // 이 커서는 입력란 영역 밖으로는 그려지지 않으므로(SwiftUI가 잘라냄)
        // 흰 막대를 위아래로 조금 줄이고, 그 여백과 좌우로 빛이 번지게 함
        let inset: CGFloat = 3
        let container = CALayer()
        container.name = "glow"
        container.frame = bar.bounds.insetBy(dx: -(width - bar.bounds.width) / 2, dy: inset)
        container.autoresizingMask = [.layerHeightSizable]

        // 막대를 세 토막으로 나눠 위아래로 색이 바뀌는 빛을 만듦
        let flipped = bar.contentsAreFlipped()   // 커서 레이어는 위가 0인 좌표계
        let count = CGFloat(glowColors.count)
        let h = container.bounds.height / count
        for (i, color) in glowColors.enumerated() {
            // 첫 색(파랑)이 맨 위에 오게 배치
            let y = flipped ? h * CGFloat(i) : container.bounds.height - h * CGFloat(i + 1)
            // 토막마다 그 색의 타원형 빛을 겹쳐 그려, 위아래로 색이 자연스럽게 바뀌게 함
            let seg = CAGradientLayer()
            seg.type = .radial
            seg.colors = [color.withAlphaComponent(0.75).cgColor, color.withAlphaComponent(0).cgColor]
            seg.startPoint = CGPoint(x: 0.5, y: 0.5)
            seg.endPoint = CGPoint(x: 1, y: 1)
            seg.frame = CGRect(x: 0, y: y, width: width, height: h).insetBy(dx: -6, dy: -inset - 1)
            seg.autoresizingMask = [.layerHeightSizable, .layerMinYMargin, .layerMaxYMargin]
            container.addSublayer(seg)
        }

        let core = CALayer()
        core.frame = container.bounds
        core.autoresizingMask = [.layerHeightSizable]
        core.backgroundColor = NSColor.white.cgColor
        core.cornerRadius = width / 2
        container.addSublayer(core)

        bar.addSublayer(container)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    var store: LauncherStore!
    var window: LauncherWindow!
    private var monitors: [Any] = []
    private var hiding = false
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    /// 로그인 시 실행된 직후에는 화면을 자동으로 띄우지 않음
    private var suppressAutoShowUntil = Date.distantPast
    /// 마지막으로 화면을 연 시각. 열자마자 들어오는 닫기 신호(Dock 재클릭, 비활성화)를 무시하는 데 사용
    private var lastShownAt = Date.distantPast
    private var justShown: Bool { Date().timeIntervalSince(lastShownAt) < 0.6 }
    /// 마지막으로 닫은 시각. 닫자마자 들어오는 '앱 활성화' 신호로 다시 열리는 것을 막음
    private var lastHiddenAt = Date.distantPast
    private var justHidden: Bool { Date().timeIntervalSince(lastHiddenAt) < 0.8 }
    /// 마지막으로 열기/닫기를 전환한 시각 (한 번의 클릭에서 오는 중복 신호 무시용)
    private var lastToggleAt = Date.distantPast
    /// Launchboard를 열기 전에 앞에 있던 앱. 닫을 때 그 앱으로 포커스를 돌려줌
    private var previousApp: NSRunningApplication?
    /// 앱을 실행한 뒤 그 앱(또는 다른 앱)이 앞으로 나오기 전까지 true.
    /// 실행이 보안 경고창(Gatekeeper 등)에 막히면 우리 앱이 활성 상태로 남는데,
    /// 경고창을 닫을 때 다시 활성화되더라도 화면을 자동으로 열지 않기 위해 사용
    private var awaitingLaunchedApp = false
    /// 정리 창이 뜰 때까지 열기 재시도를 막고, 도우미가 실제로 활성화됐는지 구분함
    private var smartDelete: NSRunningApplication?
    private var smartDeleteActivated = false

    private var isOpen: Bool { window.isVisible && store.shown && !hiding }
    private var canRetryActivation: Bool { isOpen && smartDelete == nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        store = LauncherStore()
        buildMenu()

        let w = LauncherWindow(contentRect: NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
                               styleMask: [.borderless],
                               backing: .buffered,
                               defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .floating              // Dock보다 아래 → Launchpad처럼 Dock이 보임
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: RootView(store: store))
        hosting.sizingOptions = []
        w.contentView = hosting
        window = w

        // An app launch transfers focus to the selected app. Do not reactivate
        // the app that was open before Launchboard after the closing animation.
        store.onLaunch = { [weak self] in
            self?.awaitingLaunchedApp = true
            self?.hide(deactivate: false)
        }
        store.onDismiss = { [weak self] in self?.hide() }
        store.onAppTrashed = { [weak self] in
            guard let self, self.isOpen, NSApp.isActive,
                  let helper = NSRunningApplication.runningApplications(
                      withBundleIdentifier: "net.freemacsoft.AppCleaner-SmartDelete"
                  ).first(where: { !$0.isTerminated }) else { return }
            // 정리 창은 AppCleaner의 상주 도우미가 띄움. 창이 실제로 활성화될 때만
            // applicationDidResignActive에서 AppsPad를 닫아, 정리할 게 없으면 편집을 유지함.
            self.smartDelete = helper
            NSApp.yieldActivation(to: helper)
        }

        installMonitors()
        AppSettings.shared.applyHotKey()
        // 앞에 나온 앱이 바뀔 때마다 단축키를 켜거나 끔 (데스크톱에서만 동작 옵션)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated {
                if let delegate = AppDelegate.shared, let app, app != .current {
                    // 보안 경고창 등은 제외하고, 일반 앱이 앞으로 나왔을 때만 실행 대기를 끝냄
                    if app.activationPolicy == .regular { delegate.awaitingLaunchedApp = false }
                    delegate.smartDeleteActivated = app == delegate.smartDelete
                }
                AppSettings.shared.updateHotKeyRegistration(frontmostBundleID: bundleID)
            }
        }
        setupStatusItem()

        if AppSettings.wasLaunchedAtLogin() {
            // 로그인 항목으로 실행되면 백그라운드에서 조용히 대기
            suppressAutoShowUntil = Date().addingTimeInterval(5)
        } else {
            // 앱이 완전히 준비된 다음 열어야 활성화가 무시되지 않음
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lastToggleAt = Date()
                self.show()
            }
        }
    }

    // MARK: 메뉴 막대 아이콘

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.grid.3x3.fill",
                                     accessibilityDescription: "AppsPad")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let settings = AppSettings.shared
        settings.refresh()
        menu.removeAllItems()

        let open = NSMenuItem(title: "AppsPad 열기  (\(settings.hotKey.display))", action: #selector(openFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())

        let mode = NSMenuItem(title: "팝업으로 보기", action: #selector(toggleDisplayMode), keyEquivalent: "f")
        mode.keyEquivalentModifierMask = [.control, .command]
        mode.target = self
        mode.state = settings.popupMode ? .on : .off
        menu.addItem(mode)

        let prefs = NSMenuItem(title: "설정…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())

        let login = NSMenuItem(title: "로그인 시 자동 실행", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = settings.launchAtLogin ? .on : .off
        menu.addItem(login)

        let dock = NSMenuItem(title: "Dock 실행 표시등 숨기기", action: #selector(toggleDockIcon), keyEquivalent: "")
        dock.target = self
        dock.state = settings.hideDockIndicator ? .on : .off
        menu.addItem(dock)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "AppsPad 종료",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func openFromMenu() { show() }

    /// ⌘W: 설정 창이 앞에 있으면 설정 창을, 아니면 Launchboard 화면을 닫음
    @objc private func closeFrontWindow() {
        if let key = NSApp.keyWindow, key !== window {
            key.performClose(nil)
            return
        }
        if isOpen {
            lastToggleAt = Date()
            hide()
        }
    }

    // MARK: 설정 창

    @objc func openSettings() {
        hide(deactivate: false)
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(settings: AppSettings.shared))
            let w = NSWindow(contentViewController: host)
            w.title = "AppsPad 설정"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// 전체 화면 ↔ 팝업 전환. 열려 있으면 새 모양으로 바로 다시 띄움
    @objc func toggleDisplayMode() {
        savePopupOriginIfMoved()   // 팝업에서 옮겨 둔 위치는 전환 전에 기억
        AppSettings.shared.popupMode.toggle()
        if isOpen { show() }
    }

    @objc private func toggleLaunchAtLogin() {
        AppSettings.shared.setLaunchAtLogin(!AppSettings.shared.launchAtLogin)
    }

    @objc private func toggleDockIcon() {
        AppSettings.shared.setHideDockIndicator(!AppSettings.shared.hideDockIndicator)
    }

    private func installMonitors() {
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated { self.handleKeyDown(event) }
            return consumed ? nil : event
        }) { monitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            guard let self else { return event }
            MainActor.assumeIsolated { self.store.handleScroll(event) }
            return nil
        }) { monitors.append(m) }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // 삭제 확인 창 같은 다른 창의 키 입력은 건드리지 않음
        guard event.window === window else { return false }
        switch Int(event.keyCode) {
        case kVK_Escape:
            if !store.handleEscape() { hide() }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if store.isSearching && store.openFolderID == nil {
                store.launchSelection()
                return true
            }
            return false
        case kVK_LeftArrow: return store.arrow(dx: -1, dy: 0)
        case kVK_RightArrow: return store.arrow(dx: 1, dy: 0)
        case kVK_UpArrow: return store.arrow(dx: 0, dy: -1)
        case kVK_DownArrow: return store.arrow(dx: 0, dy: 1)
        default: return false
        }
    }

    private func metrics(for screen: NSScreen) -> GridMetrics {
        let full = screen.frame
        let visible = screen.visibleFrame
        // Dock·메뉴 막대를 숨기면 화면 전체를, 아니면 그 둘을 피해서 배치
        let hideDock = AppSettings.shared.hideDockWhenOpen
        let menuBar = hideDock ? 0 : full.maxY - visible.maxY
        let insets = EdgeInsets(top: max(screen.safeAreaInsets.top, menuBar, 12),
                                leading: hideDock ? 0 : visible.minX - full.minX,
                                bottom: hideDock ? 0 : visible.minY - full.minY,
                                trailing: hideDock ? 0 : full.maxX - visible.maxX)
        return GridMetrics(size: full.size, insets: insets,
                           vertical: AppSettings.shared.verticalScroll,
                           pinned: AppSettings.shared.pinnedRow != .off)
    }

    func show() {
        hiding = false
        awaitingLaunchedApp = false
        smartDelete = nil
        smartDeleteActivated = false
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let screen {
            let m: GridMetrics
            if AppSettings.shared.popupMode {
                // 팝업 모드: Dock·메뉴 막대를 피한 영역 가운데(살짝 위)에 패널을 띄움
                let visible = screen.visibleFrame
                let size = GridMetrics.popupSize(in: visible.size)
                let margin = GridMetrics.popupShadowMargin
                var origin = CGPoint(x: visible.midX - size.width / 2,
                                     y: min(visible.maxY - size.height - 20,
                                            visible.midY - size.height / 2 + visible.height * 0.04))
                // 드래그로 옮겨 둔 위치가 이 화면 안이면 그 자리에 다시 띄움
                if let saved = savedPopupOrigin(),
                   visible.intersects(NSRect(origin: saved, size: size)) {
                    origin.x = min(max(saved.x, visible.minX), visible.maxX - size.width)
                    origin.y = min(max(saved.y, visible.minY), visible.maxY - size.height)
                }
                window.setFrame(NSRect(origin: origin, size: size)
                                    .insetBy(dx: -margin, dy: -margin), display: false)
                m = GridMetrics(size: size, compact: true, vertical: AppSettings.shared.verticalScroll,
                                pinned: AppSettings.shared.pinnedRow != .off)
            } else {
                window.setFrame(screen.frame, display: false)
                m = metrics(for: screen)
            }
            if store.metrics != m { store.metrics = m }
        }
        let alreadyShown = window.isVisible && store.shown
        if !alreadyShown {
            // 팝업은 열림 애니메이션이 끊기지 않도록 앱 목록 다시 읽기를 애니메이션이 끝난 뒤로 미룸
            let deferReload = store.metrics.compact
            store.prepareForShow(reloadNow: !deferReload)
            if deferReload {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard let self, self.isOpen else { return }
                    self.store.reload()
                }
            }
            lastShownAt = Date()
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != NSRunningApplication.current.processIdentifier {
                previousApp = front
            }
        }
        // Dock·메뉴 막대를 숨기는 전체 화면에서는 창을 메뉴 막대 위로 올려 덮음.
        // (Dock 실행 표시등을 숨긴 상태에서는 시스템의 메뉴 막대 자동 숨김이 먹지 않아요)
        // 팝업: 창을 띄우기 전에 내용을 최종 모습으로 미리 그려 두고 투명하게 숨겨 둠.
        // (띄운 뒤에 그리면 첫 프레임이 늦게 나와 애니메이션 앞부분이 건너뛰어져 끊겨 보임)
        let popupAppear = !store.shown && store.metrics.compact
        if popupAppear {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { store.shown = true }
            window.contentView?.wantsLayer = true
            window.contentView?.layoutSubtreeIfNeeded()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.contentView?.layer?.removeAnimation(forKey: "appear")
            window.contentView?.layer?.removeAnimation(forKey: "appearFade")
            window.contentView?.layer?.opacity = 0
            CATransaction.commit()
            window.displayIfNeeded()
        }
        let coverMenuBar = !store.metrics.compact && AppSettings.shared.hideDockWhenOpen
        window.level = coverMenuBar ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .floating
        bringToFront()
        NSApp.presentationOptions = AppSettings.shared.presentationOptions
        // 첫 실행 직후 등 활성화 요청이 무시된 경우를 대비해 잠시 뒤 다시 확인
        for delay in [0.15, 0.4, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.canRetryActivation, NSApp.modalWindow == nil,
                      !NSApp.isActive || !self.window.isKeyWindow else { return }
                self.bringToFront()
                NSApp.presentationOptions = AppSettings.shared.presentationOptions
            }
        }
        if popupAppear {
            // 창이 화면에 올라간 다음 프레임부터 애니메이션을 시작
            DispatchQueue.main.async { [weak self] in self?.animatePopupAppear() }
        } else if !store.shown {
            withAnimation(.easeOut(duration: 0.22)) { store.shown = true }
        }
    }

    /// 팝업이 macOS 27 앱 보기처럼 약간 크게 시작해 제자리로 줄어들며 나타나게 함
    private func animatePopupAppear() {
        guard let view = window.contentView else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let b = layer.bounds
        // 레이어의 기준점과 상관없이 가운데를 중심으로 확대되도록 이동 → 확대 → 되돌림
        let cx = b.width * (0.5 - layer.anchorPoint.x)
        let cy = b.height * (0.5 - layer.anchorPoint.y)
        let s = GridMetrics.popupAppearScale
        var from = CATransform3DMakeTranslation(cx, cy, 0)
        from = CATransform3DScale(from, s, s, 1)
        from = CATransform3DTranslate(from, -cx, -cy, 0)

        // 순정 녹화를 프레임별로 재 본 곡선: 약 0.1초 만에 제자리를 살짝 지나쳤다가 되돌아와 멈춤
        let begin = CACurrentMediaTime()
        let scale = CASpringAnimation(perceptualDuration: GridMetrics.popupAppearDuration,
                                      bounce: GridMetrics.popupAppearBounce)
        scale.keyPath = "transform"
        scale.fromValue = NSValue(caTransform3D: from)
        scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        scale.duration = scale.settlingDuration
        scale.beginTime = begin
        scale.fillMode = .backwards
        // 투명도는 크기가 제자리에 닿을 무렵까지 고르게 채움
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = GridMetrics.popupAppearFadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .linear)
        fade.beginTime = begin
        fade.fillMode = .backwards

        // ProMotion 화면에서는 120Hz로 그리도록 요청 (60Hz 화면에서는 그 화면 주사율로)
        let frameRate = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        scale.preferredFrameRateRange = frameRate
        fade.preferredFrameRateRange = frameRate

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.removeAnimation(forKey: "appear")
        layer.removeAnimation(forKey: "appearFade")
        layer.add(scale, forKey: "appear")
        layer.add(fade, forKey: "appearFade")
        CATransaction.commit()
    }

    // MARK: 팝업 위치

    private static let popupOriginKey = "popupOrigin"
    private var popupMoved = false

    /// 저장해 둔 팝업 패널(그림자 여백 제외)의 화면 좌표
    private func savedPopupOrigin() -> CGPoint? {
        guard let text = UserDefaults.standard.string(forKey: Self.popupOriginKey) else { return nil }
        return NSPointFromString(text)
    }

    /// 끌기를 시작할 때의 마우스 위치와 창 위치 (화면 좌표)
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    /// 팝업의 검색창이나 패널 빈 곳을 끌면 창을 옮김. 옮기는 동안은 앱 목록을 접어 검색창만 따라다니게 함
    /// translation: SwiftUI 끌기 제스처가 알려 준 이동량(아래가 +). 끌기가 인식되기 전 움직인 만큼도 반영하는 데 씀
    func dragPopupWindow(translation: CGSize = .zero) {
        guard store.metrics.compact, window.isVisible else { return }
        // 지금 처리 중인 끌기 이벤트의 위치(화면 좌표). 없으면 현재 마우스 위치
        var mouse = NSEvent.mouseLocation
        if let event = NSApp.currentEvent, event.type == .leftMouseDragged, let w = event.window {
            mouse = w.convertPoint(toScreen: event.locationInWindow)
        }
        if dragStart == nil {
            // 화면 좌표는 위가 +이므로 세로 이동량은 부호를 바꿔 처음 누른 지점을 구함
            let pressed = NSPoint(x: mouse.x - translation.width, y: mouse.y + translation.height)
            dragStart = (pressed, window.frame.origin)
            withAnimation(.easeOut(duration: 0.18)) { store.movingWindow = true }
        }
        guard let start = dragStart else { return }
        window.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                      y: start.origin.y + mouse.y - start.mouse.y))
        popupMoved = true
    }

    /// 끌기를 마치면 앱 목록을 다시 펼침
    func endPopupDrag() {
        guard dragStart != nil else { return }
        dragStart = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { store.movingWindow = false }
    }

    /// 드래그로 옮긴 적이 있으면 닫을 때 그 위치를 기억
    private func savePopupOriginIfMoved() {
        guard popupMoved, store.metrics.compact else { return }
        popupMoved = false
        let margin = GridMetrics.popupShadowMargin
        let origin = CGPoint(x: window.frame.minX + margin, y: window.frame.minY + margin)
        UserDefaults.standard.set(NSStringFromPoint(origin), forKey: Self.popupOriginKey)
    }

    /// 앱을 활성화하고 Launchboard 창을 키 창으로 만듦
    private func bringToFront() {
        // macOS 14+의 협조적 활성화(activate())는 첫 실행 때 무시될 수 있어 강제 활성화도 함께 사용
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14.0, *) { NSApp.activate() }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        store.focusToken += 1   // 검색창에 포커스
    }

    func hide(deactivate: Bool = true) {
        guard window.isVisible, !hiding else { return }
        hiding = true
        lastHiddenAt = Date()
        savePopupOriginIfMoved()
        // 메뉴 막대·Dock 숨김은 앱이 아직 활성 상태일 때 바로 풀어야 다음 앱에서 메뉴 막대가 정상 표시됨
        NSApp.presentationOptions = []
        withAnimation(.easeIn(duration: 0.18)) { store.shown = false }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 190_000_000)
            guard let self, self.hiding else { return }
            self.window.orderOut(nil)
            NSApp.presentationOptions = []
            self.hiding = false
            // 전체 화면을 닫다가 AppsPad가 다시 활성화되면 정리 창에 한 번만 초점을 돌려줌.
            // 사용자가 이미 다른 앱으로 넘어갔거나 설정을 연 경우에는 개입하지 않음.
            if let helper = self.smartDelete, self.smartDeleteActivated, NSApp.isActive, !deactivate,
               !helper.isTerminated, self.settingsWindow?.isVisible != true {
                helper.activate(options: [.activateAllWindows])
            }
            self.smartDelete = nil
            if deactivate && NSApp.isActive {
                // 이전 앱으로 포커스를 돌려줌 (NSApp.hide는 Dock 클릭 시 다시 열리는 원인이 됨)
                if let prev = self.previousApp, !prev.isTerminated {
                    prev.activate()
                } else {
                    NSApp.hide(nil)
                }
            }
        }
    }

    /// Dock 클릭·단축키·메뉴 공통: 열려 있으면 닫고, 닫혀 있으면 엶.
    /// 한 번의 동작에서 신호가 여러 번 와도 한 번만 전환
    func toggle() {
        guard Date().timeIntervalSince(lastToggleAt) > 0.35 else { return }
        lastToggleAt = Date()
        if isOpen { hide() } else { show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock 아이콘 클릭: Launchpad처럼 열려 있으면 닫고, 닫혀 있으면 엶
        toggle()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if Date() < suppressAutoShowUntil { return }
        if awaitingLaunchedApp {
            // 실행한 앱이 보안 경고창 등에 막혔다가 그 창이 닫히며 다시 활성화된 경우:
            // 화면을 다시 열지 않고, 열기 전에 쓰던 앱으로 포커스를 돌려줌.
            // (같은 순간 Dock 클릭·단축키로 직접 연 경우는 그쪽을 따름)
            awaitingLaunchedApp = false
            let activatedAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, !self.isOpen, NSApp.isActive,
                      self.lastToggleAt < activatedAt.addingTimeInterval(-0.35),
                      self.settingsWindow?.isVisible != true else { return }
                if let prev = self.previousApp, !prev.isTerminated {
                    prev.activate()
                } else {
                    NSApp.hide(nil)
                }
            }
            return
        }
        if settingsWindow?.isVisible == true { return }
        // 활성화만 되고 Dock 클릭(전환) 신호가 따로 오지 않는 경우(⌘Tab 등)를 위한 보조 처리.
        // 잠깐 기다렸다가 그 사이 전환이 없었고 닫혀 있을 때만 엶
        let activatedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            if self.lastToggleAt >= activatedAt.addingTimeInterval(-0.35) { return }
            if self.justHidden || self.isOpen || !NSApp.isActive { return }
            if self.settingsWindow?.isVisible == true { return }
            self.lastToggleAt = Date()
            self.show()
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        // 열자마자 다른 앱(Finder·Dock)이 순간적으로 앞으로 오는 경우엔 닫지 않고 다시 앞으로 가져옴
        if justShown && canRetryActivation {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.canRetryActivation else { return }
                self.show()
            }
            return
        }
        NSApp.presentationOptions = []
        // 다른 앱으로 넘어갔으니 포커스를 되돌릴 필요 없이 닫기만 함
        hide(deactivate: false)
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        let prefs = NSMenuItem(title: "설정…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        // ⌃⌘F: 전체 화면 ↔ 팝업 전환 (열려 있으면 바로 다시 배치)
        let mode = NSMenuItem(title: "전체 화면 ↔ 팝업 전환", action: #selector(toggleDisplayMode), keyEquivalent: "f")
        mode.keyEquivalentModifierMask = [.control, .command]
        mode.target = self
        appMenu.addItem(mode)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "AppsPad 종료",
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "파일")
        let close = NSMenuItem(title: "닫기", action: #selector(closeFrontWindow), keyEquivalent: "w")
        close.target = self
        fileMenu.addItem(close)
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "편집")
        editMenu.addItem(withTitle: "잘라내기", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "복사", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "붙여넣기", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }
}
