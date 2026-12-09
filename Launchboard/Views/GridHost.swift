//
//  GridHost.swift
//  Launchboard
//
//  앱 격자를 별도 AppKit 뷰에 올려 두고, 페이지 넘김·스크롤은 그 레이어를 Core Animation으로 옮김.
//  SwiftUI 애니메이션은 macOS에서 60Hz로만 그려지지만, 레이어 애니메이션은 화면 서버가
//  ProMotion 화면에 맞춰 120Hz로 그림. 격자 안의 아이콘 뷰는 스크롤해도 다시 계산하지 않음.
//

import AppKit
import QuartzCore
import SwiftUI

/// SwiftUI 쪽에서 격자 자리를 잡는 뷰
struct GridHost: NSViewRepresentable {
    let store: LauncherStore
    /// 바뀌면 격자 레이어 크기·가림막을 다시 맞춤
    let metrics: GridMetrics
    let itemCount: Int

    func makeNSView(context: Context) -> GridHostView {
        GridHostView(store: store)
    }

    func updateNSView(_ view: GridHostView, context: Context) {
        view.refresh()
    }
}

/// 격자 레이어(GridHostingView)를 담고 잘라내는 틀. 스크롤 표시줄도 여기서 그림
final class GridHostView: NSView {
    private let store: LauncherStore
    private let hosting: GridHostingView
    private let indicator = CALayer()
    private let fadeMask = CAGradientLayer()
    private var appliedShift: CGSize?

    init(store: LauncherStore) {
        self.store = store
        hosting = GridHostingView(rootView: GridLayerRoot(store: store))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        addSubview(hosting)

        indicator.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor
        indicator.cornerRadius = 2.5
        indicator.isHidden = true
        layer?.addSublayer(indicator)

        fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor,
                           NSColor.black.cgColor, NSColor.clear.cgColor]

        store.motion.onShift = { [weak self] shift, spring in
            self?.apply(shift: shift, spring: spring)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// 이 틀 자체는 클릭을 받지 않음 (앱 칸이 아닌 곳은 뒤의 빈 곳이 받음)
    override func hitTest(_ point: NSPoint) -> NSView? {
        hosting.hitTest(convert(point, from: superview))
    }

    /// 크기·모드가 바뀌었을 때 격자 레이어 크기와 가림막을 맞춤
    func refresh() {
        let m = store.metrics
        // 격자 레이어는 모든 페이지(끌어서 새 페이지로 옮길 자리까지)를 덮어야 그 위를 클릭할 수 있음
        let size: CGSize
        if m.vertical {
            let count = store.isFiltering ? store.searchResults.count : store.layout.count
            size = CGSize(width: m.size.width, height: m.size.height * 2 + m.maxScroll(count: count))
        } else {
            size = CGSize(width: m.size.width * CGFloat(max(1, store.pageCount) + 1), height: m.size.height)
        }
        if hosting.frame.size != size { hosting.setFrameSize(size) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if m.vertical {
            // 세로 스크롤: 칩 아래 ~ 패널 아래 가장자리만 보이고, 위아래 끝은 살짝 흐려짐
            let clip = m.scrollClip
            let fade = m.scrollFade / max(1, clip.height)
            fadeMask.frame = clip
            fadeMask.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
            if layer?.mask !== fadeMask { layer?.mask = fadeMask }
        } else if layer?.mask != nil {
            layer?.mask = nil
        }
        CATransaction.commit()

        if appliedShift != store.gridShift {
            apply(shift: store.gridShift, spring: nil)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateIndicator()
            CATransaction.commit()
        }
    }

    // MARK: 움직임
    //
    // 디스플레이 링크로 매 프레임(ProMotion이면 120Hz) 스프링 위치를 직접 계산해 레이어만 옮김.
    // SwiftUI는 다시 그리지 않고, 손을 뗄 때의 속도를 스프링이 이어받음.

    private var link: CADisplayLink?
    /// 지금 화면에 보이는 위치와 속도(초당 pt)
    private var displayed = CGPoint.zero
    private var velocity = CGVector.zero
    private var target = CGPoint.zero
    private var springStart: CFTimeInterval = 0
    private var startOffset = CGVector.zero
    private var startVelocity = CGVector.zero
    private var omega = 0.0
    private var zeta = 0.0
    private var lastDirectApply: CFTimeInterval = 0

    /// 격자 레이어를 shift만큼 옮김. spring이 있으면 지금 보이는 자리·속도에서 스프링으로 이어서 움직임
    func apply(shift: CGSize, spring: ShiftSpring?) {
        appliedShift = shift
        let newTarget = CGPoint(x: shift.width, y: shift.height)
        let now = CACurrentMediaTime()
        guard let spring else {
            // 손가락·마우스를 따라 바로 옮김. 놓은 뒤 스프링이 이 속도를 이어받도록 속도를 기억
            let dt = now - lastDirectApply
            if link == nil, dt > 0.001, dt < 0.06 {
                let vx = Double(newTarget.x - displayed.x) / dt, vy = Double(newTarget.y - displayed.y) / dt
                let cap = 8000.0
                velocity = CGVector(dx: (velocity.dx + min(cap, max(-cap, vx))) / 2,
                                    dy: (velocity.dy + min(cap, max(-cap, vy))) / 2)
            } else {
                velocity = .zero
            }
            lastDirectApply = now
            stopLink()
            target = newTarget
            place(newTarget)
            return
        }
        lastDirectApply = 0
        target = newTarget
        omega = 2 * .pi / spring.response
        zeta = min(spring.damping, 0.999)
        springStart = now
        startOffset = CGVector(dx: displayed.x - target.x, dy: displayed.y - target.y)
        let v = spring.velocity ?? velocity
        let cap = spring.maxSpeed
        startVelocity = CGVector(dx: min(cap, max(-cap, v.dx)), dy: min(cap, max(-cap, v.dy)))
        if abs(startOffset.dx) < 0.3 && abs(startOffset.dy) < 0.3
            && abs(startVelocity.dx) < 10 && abs(startVelocity.dy) < 10 {
            finish()
            return
        }
        guard link == nil else { return }
        guard window != nil else {
            finish()
            return
        }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// 감쇠 스프링의 t초 뒤 위치(목표 기준)와 속도
    private func springAt(_ t: Double, x0: Double, v0: Double) -> (Double, Double) {
        let w = omega, z = zeta
        let wd = w * (1 - z * z).squareRoot()
        let decay = exp(-z * w * t)
        let b = (v0 + z * w * x0) / wd
        let c = cos(wd * t), s = sin(wd * t)
        let x = decay * (x0 * c + b * s)
        let v = -z * w * x + decay * wd * (-x0 * s + b * c)
        return (x, v)
    }

    @objc private func step(_ link: CADisplayLink) {
        // 다음 화면이 나올 시각 기준으로 계산해, 프레임 간격이 흔들려도 움직임은 고르게
        let t = max(0, link.targetTimestamp - springStart)
        let (x, vx) = springAt(t, x0: Double(startOffset.dx), v0: Double(startVelocity.dx))
        let (y, vy) = springAt(t, x0: Double(startOffset.dy), v0: Double(startVelocity.dy))
        velocity = CGVector(dx: vx, dy: vy)
        if abs(x) < 0.3 && abs(y) < 0.3 && abs(vx) < 10 && abs(vy) < 10 {
            finish()
            return
        }
        placeAnimated(CGPoint(x: target.x + x, y: target.y + y))
    }

    /// 움직이는 동안: 뷰 위치(frame)는 목적지에 두고(클릭 판정용), 레이어 transform만 매 프레임 바꿈.
    /// frame을 바꾸면 AppKit이 창의 그리기 주기(60Hz)에 맞춰 레이어에 옮겨 적어서 120Hz가 안 나옴
    private func placeAnimated(_ p: CGPoint) {
        displayed = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hosting.frame.origin != target { hosting.setFrameOrigin(target) }
        let flip: CGFloat = (layer?.isGeometryFlipped ?? false) ? 1 : -1
        hosting.layer?.transform = CATransform3DMakeTranslation(p.x - target.x, flip * (p.y - target.y), 0)
        updateIndicator()
        CATransaction.commit()
    }

    private func finish() {
        stopLink()
        velocity = .zero
        place(target)
        store.shiftSettled()
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    /// 격자 레이어와 스크롤 표시줄을 p 위치에 둠 (암시적 애니메이션 없이)
    private func place(_ p: CGPoint) {
        displayed = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosting.layer?.transform = CATransform3DIdentity
        hosting.setFrameOrigin(p)
        updateIndicator()
        CATransaction.commit()
    }

    /// 세로 스크롤 위치를 보여 주는 오른쪽의 가는 막대 (지금 보이는 위치 기준)
    private func updateIndicator() {
        guard let info = store.scrollIndicator(offset: displayed.y) else {
            indicator.isHidden = true
            return
        }
        let m = store.metrics
        let track = m.scrollClip.insetBy(dx: 0, dy: 10)
        let h = max(30, track.height * info.fraction)
        let x = m.size.width - (m.compact ? 10 : max(m.insets.trailing, 0) + 14)
        indicator.isHidden = false
        indicator.frame = CGRect(x: x - 2.5, y: track.minY + (track.height - h) * info.position, width: 5, height: h)
    }
}

/// 격자 SwiftUI 뷰를 담는 호스팅 뷰. 앱 칸 위가 아니면 클릭을 통과시킴
final class GridHostingView: NSHostingView<GridLayerRoot> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard rootView.store.gridHits(local) else { return nil }
        return super.hitTest(point)
    }

    // 아이콘을 눌러도 검색창이 입력을 계속 받게 함
    override var acceptsFirstResponder: Bool { false }
}

/// 격자 레이어 안의 SwiftUI 내용. 좌표는 첫 페이지 왼쪽 위 기준 (스크롤 전 위치)
struct GridLayerRoot: View {
    @ObservedObject var store: LauncherStore

    var body: some View {
        Group {
            if store.isFiltering {
                SearchGrid(store: store)
            } else {
                AppGrid(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: "grid")
        .environment(\.colorScheme, .dark)
    }
}
