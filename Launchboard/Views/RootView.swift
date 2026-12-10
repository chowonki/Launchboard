//
//  RootView.swift
//  Launchboard
//

import AppKit
import SwiftUI

struct BlurBackground: NSViewRepresentable {
    /// 0보다 크면 팝업 패널용: 모서리를 둥글게 잘라냄
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        // SwiftUI의 clipShape는 창 뒤 블러를 잘라내지 못해서 maskImage를 사용
        view.maskImage = cornerRadius > 0 ? Self.mask(radius: cornerRadius) : nil
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

struct RootView: View {
    @ObservedObject var store: LauncherStore

    var body: some View {
        let m = store.metrics
        let popup = m.compact
        let radius = GridMetrics.popupCornerRadius
        let panel = RoundedRectangle(cornerRadius: popup ? radius : 0, style: .continuous)
        let panelTop = m.panelTop
        ZStack {
            if popup {
                // 그림자 여백을 누르면 패널 바깥을 누른 것으로 보고 닫음
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { store.onDismiss?() }
            }
            ZStack {
                if popup {
                    // 패널 그림자 (창이 패널보다 여백만큼 커서 그 안에 그려짐)
                    panel.fill(Color.black.opacity(0.01))
                        .shadow(color: Color.black.opacity(0.45), radius: 24, y: 12)
                    // 창 안의 흐림 뷰로 흐림 (윈도 서버의 창 블러를 걸면 창 전체가 60Hz로 합성되고,
                    // Liquid Glass는 매 프레임 비용이 커서 ProMotion에서 덜 부드러움). 위에 어두운 막을 깖
                    BlurBackground(cornerRadius: radius)
                    panel.fill(Color.black.opacity(GridMetrics.panelDim))
                    panel.strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                } else {
                    BlurBackground()
                    Color.black.opacity(GridMetrics.fullScreenDim)
                }
            }
            .frame(width: popup ? m.size.width : nil, height: popup ? m.size.height - panelTop : nil)
            .offset(y: panelTop / 2)   // 팝업: 검색창 아래부터 패널을 그림
            // 창을 끌어 옮기는 동안은 패널을 검색창 쪽으로 접음
            .scaleEffect(x: 1, y: store.movingWindow ? 0.02 : 1, anchor: .top)
            .opacity(store.movingWindow ? 0 : 1)
            // 팝업은 macOS 27 앱 보기처럼 약 1.12배에서 제자리로 줄어들며 나타남
            .scaleEffect(popup && !store.shown ? GridMetrics.popupAppearScale : 1)
            .opacity(store.shown ? 1 : 0)

            ZStack {
                MainContent(store: store)
                    .blur(radius: store.openFolderID == nil ? 0 : 16)
                if let id = store.openFolderID, let folder = store.folder(id) {
                    FolderOverlay(store: store, folder: folder)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .coordinateSpace(name: "root")
            .clipShape(PopupClip(panelTop: panelTop, cornerRadius: popup ? radius : 0))
            .scaleEffect(store.shown ? 1 : (popup ? GridMetrics.popupAppearScale : 1.07))
            .opacity(store.shown ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

struct MainContent: View {
    @ObservedObject var store: LauncherStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        let m = store.metrics
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { store.backgroundClicked() }
                .gesture(
                    // 빈 곳을 마우스로 끌어서 페이지 넘기기(세로 스크롤 방식은 위아래 스크롤).
                    // 팝업 창 옮기기는 검색창에서만 함
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            store.mouseSwipeChanged(value.translation)
                        }
                        .onEnded { value in
                            store.mouseSwipeEnded(value.translation,
                                                  predicted: value.predictedEndTranslation)
                        }
                )
                .contextMenu { BackgroundMenu(store: store) }

            if m.compact {
                // 팝업: 검색창 줄의 빈 곳은 패널 바깥이므로 누르면 닫음
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: m.size.width, height: m.panelTop)
                    .onTapGesture { store.onDismiss?() }
            }

            // 앱 목록 (창을 끌어 옮기는 동안은 접어서 감춤)
            ZStack(alignment: .topLeading) {
                CategoryChips(store: store, fontSize: 14, compact: m.compact)
                    .frame(width: m.compact ? m.size.width - 40 : m.gridRect.width)
                    .position(x: m.size.width / 2, y: m.chipsY)

                if m.pinned {
                    PinnedRow(store: store)
                }

                // 앱 격자: 별도 레이어에 올려 페이지 넘김·스크롤을 Core Animation(120Hz)으로 움직임
                GridHost(store: store, metrics: m,
                         itemCount: store.isFiltering ? store.searchResults.count : store.layout.count)
                    .frame(width: m.size.width, height: m.size.height)

                if store.isFiltering && store.searchResults.isEmpty {
                    // 카테고리 칩은 앱이 있는 것만 나오므로, 비는 경우는 검색 결과가 없을 때뿐
                    Text("결과 없음")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .position(x: m.size.width / 2, y: m.size.height / 2)
                        .allowsHitTesting(false)
                }

                DragGhost(store: store)

                PageDots(store: store)
                    .position(x: m.size.width / 2, y: m.dotsY)
            }
            .frame(width: m.size.width, height: m.size.height, alignment: .topLeading)
            .scaleEffect(x: 1, y: store.movingWindow ? 0.02 : 1, anchor: .top)
            .opacity(store.movingWindow ? 0 : 1)
            .allowsHitTesting(!store.movingWindow)

            searchField
                .position(x: m.size.width / 2, y: m.searchY)
        }
        .frame(width: m.size.width, height: m.size.height)
        .onAppear { searchFocused = true }
        .onChange(of: store.focusToken) { _, _ in searchFocused = true }
    }

    /// 검색창 바탕 유리
    private var searchGlass: some View {
        Capsule().fill(.ultraThinMaterial)
    }

    private var searchField: some View {
        // macOS 27 앱 보기의 검색창처럼 크고 두툼한 캡슐
        return HStack(spacing: 14) {
            AppStoreGlyph()
                .stroke(Color.white.opacity(0.9),
                        style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                .frame(width: 26, height: 26)
            // 기본 안내 문구는 너무 흐려서 색을 직접 지정
            TextField("", text: $store.query,
                      prompt: Text("응용 프로그램").foregroundStyle(Color.white.opacity(0.72)))
                .textFieldStyle(.plain)
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(.white)
                .focused($searchFocused)
        }
        .padding(.horizontal, 32)
        .frame(width: GridMetrics.searchSize.width, height: GridMetrics.searchSize.height)
        // 캡슐이 또렷하게 보이도록: 유리 재질 + 밝은 테두리 + 위쪽 하이라이트 + 그림자
        // 뒤 화면이 밝아도 흰 글자가 잘 보이도록 어두운 바탕을 유리 재질 위에 깔아 줌
        .background(Color.black.opacity(0.32), in: Capsule())
        .background(searchGlass)
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.15)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1)
        )
        // 그림자는 창 블러가 그 범위까지 사각형으로 번지게 만들어서, 창 블러를 쓸 때는 넣지 않음
        .shadow(color: Color.black.opacity(0.25), radius: 10, y: 4)
        // 팝업: 검색창(아이콘·여백 부분)을 끌어 창을 옮길 수 있음
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    if store.metrics.compact { AppDelegate.shared?.dragPopupWindow(translation: value.translation) }
                }
                .onEnded { _ in AppDelegate.shared?.endPopupDrag() }
        )
    }
}

/// 팝업 모드의 내용 잘라내기 모양: 위쪽 검색창 줄은 그대로 두고, 그 아래 패널은 모서리를 둥글게
struct PopupClip: Shape {
    var panelTop: CGFloat
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: panelTop))
        p.addRoundedRect(in: CGRect(x: rect.minX, y: rect.minY + panelTop,
                                    width: rect.width, height: rect.height - panelTop),
                         cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: .continuous)
        return p
    }
}

/// App Store 아이콘의 'A' 모양 (두 다리 + 가로대 + 왼쪽 아래 받침)
struct AppStoreGlyph: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        p.move(to: pt(0.58, 0.08)); p.addLine(to: pt(0.24, 0.70))   // 왼쪽 다리
        p.move(to: pt(0.42, 0.08)); p.addLine(to: pt(0.88, 0.92))   // 오른쪽 다리
        p.move(to: pt(0.08, 0.70)); p.addLine(to: pt(0.92, 0.70))   // 가로대
        p.move(to: pt(0.17, 0.83)); p.addLine(to: pt(0.11, 0.93))   // 왼쪽 아래 받침
        return p
    }
}

/// 검색창 아래 카테고리 칩 줄. 칩을 누르면 그 카테고리의 앱만 페이지로 보여 줌
struct CategoryChips: View {
    @ObservedObject var store: LauncherStore
    var fontSize: CGFloat = 12
    /// 팝업 모드: macOS 27 앱 보기 칩 크기(높이 26pt, 좌우 여백 10pt, 간격 8pt)에 맞추고,
    /// 순정처럼 "전체" 칩 없이 선택한 칩을 다시 누르면 전체로 돌아감
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 8 : fontSize * 0.5) {
            if !compact {
                chip("전체", selected: store.selectedCategory == nil) { store.selectedCategory = nil }
            }
            ForEach(store.availableCategories) { category in
                chip(category.title, selected: store.selectedCategory == category) {
                    store.selectedCategory = store.selectedCategory == category ? nil : category
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Text(title)
            .font(.system(size: fontSize, weight: .medium))
            .tracking(compact ? 0.7 : 0)
            .foregroundStyle(Color.white.opacity(selected ? 1 : 0.8))
            .padding(.horizontal, compact ? 10 : fontSize * 0.85)
            .frame(height: compact ? 26 : nil)
            .padding(.vertical, compact ? 0 : fontSize * 0.42)
            .background(Color.white.opacity(selected ? 0.30 : 0.08), in: Capsule())
            .background(Color.black.opacity(selected ? 0.10 : 0.22), in: Capsule())
            .contentShape(Capsule())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.15)) { action() }
                store.focusToken += 1   // 칩을 눌러도 바로 검색어를 칠 수 있게 포커스 유지
            }
    }
}

struct BackgroundMenu: View {
    @ObservedObject var store: LauncherStore

    var body: some View {
        Button("이름순으로 정렬") { store.sortByName() }
        Button("기본 배치로 초기화") { store.resetLayout() }
        if !store.hiddenAppPaths.isEmpty {
            Button("숨긴 앱 모두 다시 표시") { store.showAllHiddenApps() }
        }
        Divider()
        Button("설정…") { AppDelegate.shared?.openSettings() }
        Divider()
        Button("AppsPad 종료") { NSApp.terminate(nil) }
    }
}

struct PageDots: View {
    @ObservedObject var store: LauncherStore
    @ObservedObject private var motion: MotionState

    init(store: LauncherStore) {
        self.store = store
        self.motion = store.motion
    }
    var body: some View {
        let count = store.displayPageCount
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(i == store.currentPage ? 0.95 : (hovered == i ? 0.6 : 0.35)))
                    .frame(width: 8, height: 8)
                    .frame(width: Self.slot, height: 28)
            }
        }
        // 점 사이 틈까지 줄 전체가 눌림. 누른 채 옆으로 끌면 지나는 점의 페이지로 바로 넘어감
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let i = index(at: value.location.x, count: count)
                    if i != store.currentPage { store.goToPage(i) }
                }
        )
        .onContinuousHover { phase in
            if case .active(let p) = phase { hovered = index(at: p.x, count: count) } else { hovered = nil }
        }
        .opacity(count > 1 ? 1 : 0)
        .allowsHitTesting(count > 1)
    }

    @State private var hovered: Int?
    private static let slot: CGFloat = 20

    private func index(at x: CGFloat, count: Int) -> Int {
        min(max(0, Int(x / Self.slot)), count - 1)
    }
}

/// 앱 목록 맨 위에 고정한 최근·자주 사용 앱 줄. 페이지를 넘기거나 스크롤해도 그대로 있음
struct PinnedRow: View {
    @ObservedObject var store: LauncherStore

    var body: some View {
        let m = store.metrics
        let apps = Array(store.pinnedApps.prefix(m.cols))
        ZStack(alignment: .topLeading) {
            ForEach(Array(apps.enumerated()), id: \.element.id) { i, app in
                PinnedItemView(store: store, app: app, iconSize: m.iconSize, width: m.cellW)
                    .position(x: m.gridRect.minX + (CGFloat(i) + 0.5) * m.cellW, y: m.pinnedY)
            }
            // 고정 줄과 앱 목록 사이 구분선
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: m.gridRect.width - m.cellW * 0.3, height: 1)
                .position(x: m.gridRect.midX, y: m.gridRect.minY - 2)
                .allowsHitTesting(false)
        }
        .frame(width: m.size.width, height: m.size.height, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: apps.map(\.id))
    }
}

struct PinnedItemView: View {
    @ObservedObject var store: LauncherStore
    let app: AppInfo
    let iconSize: CGFloat
    let width: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: store.icon(for: app.path))
                .resizable()
                .interpolation(.high)
                .frame(width: iconSize, height: iconSize)
            Text(app.name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width - 8)
                .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
        }
        .frame(width: width, height: iconSize + labelOffset * 2)
        .contentShape(Rectangle())
        .onTapGesture { store.activatePinned(app.path) }
        .contextMenu {
            Button("열기") { store.launch(app.path) }
            Button("Finder에서 보기") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)])
            }
        }
    }
}
