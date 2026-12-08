//
//  RootView.swift
//  Launchboard
//

import AppKit
import SwiftUI

struct BlurBackground: NSViewRepresentable {
    /// 0보다 크면 팝업 패널용: 모서리를 둥글게 잘라내고, 가능하면 Liquid Glass를 씀
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSView {
        if cornerRadius > 0, let glass = Self.makeGlass(radius: cornerRadius) { return glass }
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        // SwiftUI의 clipShape는 창 뒤 블러를 잘라내지 못해서 maskImage를 사용
        view.maskImage = cornerRadius > 0 ? Self.mask(radius: cornerRadius) : nil
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// macOS 26(Tahoe) 이상: 뒤 화면이 흐리게 비쳐 보이는 유리 재질
    private static func makeGlass(radius: CGFloat) -> NSView? {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = radius
            glass.appearance = NSAppearance(named: .darkAqua)
            return glass
        }
        #endif
        return nil
    }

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
                    if WindowBlur.isAvailable {
                        // 블러는 창 자체에 걸려 있고(강도는 설정의 슬라이더), 여기서는 어둡게만 덮음
                        panel.fill(Color.black.opacity(0.38))
                    } else {
                        BlurBackground(cornerRadius: radius)
                        panel.fill(Color.black.opacity(0.12))
                    }
                    panel.strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                } else if WindowBlur.isAvailable {
                    // 블러는 창 자체에 걸려 있고(강도는 설정의 슬라이더), 여기서는 어둡게만 덮음
                    Color.black.opacity(0.42)
                } else {
                    BlurBackground()
                    Color.black.opacity(0.18)
                }
            }
            .frame(width: popup ? m.size.width : nil, height: popup ? m.size.height : nil)
            .scaleEffect(popup && !store.shown ? 0.96 : 1)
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
            .clipShape(panel)
            .scaleEffect(store.shown ? 1 : (popup ? 0.96 : 1.07))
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
                    // 빈 곳을 마우스로 끌어서 페이지 넘기기
                    // (팝업 모드에서는 패널 자체를 옮김)
                    DragGesture(minimumDistance: m.compact ? 3 : 8)
                        .onChanged { value in
                            if m.compact {
                                AppDelegate.shared?.dragPopupWindow()
                            } else {
                                store.mouseSwipeChanged(value.translation.width)
                            }
                        }
                        .onEnded { value in
                            guard !m.compact else { return }
                            store.mouseSwipeEnded(value.translation.width,
                                                  predicted: value.predictedEndTranslation.width)
                        }
                )
                .contextMenu { BackgroundMenu(store: store) }

            searchField
                .position(x: m.size.width / 2, y: m.searchY)

            CategoryChips(store: store, fontSize: m.compact ? 12 : 14)
                .frame(width: m.compact ? m.size.width - 40 : m.gridRect.width)
                .position(x: m.size.width / 2, y: m.chipsY)

            if store.isFiltering {
                SearchGrid(store: store)
            } else {
                AppGrid(store: store)
            }

            PageDots(store: store)
                .position(x: m.size.width / 2, y: m.dotsY)
        }
        .frame(width: m.size.width, height: m.size.height)
        .onAppear { searchFocused = true }
        .onChange(of: store.focusToken) { _, _ in searchFocused = true }
    }

    private var searchField: some View {
        let compact = store.metrics.compact
        // macOS 27 앱 보기의 검색창처럼 크고 두툼한 캡슐
        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: compact ? 18 : 20, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
            // 기본 안내 문구는 너무 흐려서 색을 직접 지정
            TextField("", text: $store.query,
                      prompt: Text("검색").foregroundStyle(Color.white.opacity(0.72)))
                .textFieldStyle(.plain)
                .font(.system(size: compact ? 18 : 20, weight: .medium))
                .foregroundStyle(.white)
                .focused($searchFocused)
        }
        .padding(.horizontal, 22)
        .frame(width: compact ? 400 : 460, height: compact ? 50 : 56)
        // 캡슐이 또렷하게 보이도록: 유리 재질 + 밝은 테두리 + 위쪽 하이라이트 + 그림자
        // 뒤 화면이 밝아도 흰 글자가 잘 보이도록 어두운 바탕을 유리 재질 위에 깔아 줌
        .background(Color.black.opacity(0.32), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.15)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.25), radius: 10, y: 4)
    }
}

/// 검색창 아래 카테고리 칩 줄. 칩을 누르면 그 카테고리의 앱만 페이지로 보여 줌
struct CategoryChips: View {
    @ObservedObject var store: LauncherStore
    var fontSize: CGFloat = 12

    var body: some View {
        HStack(spacing: fontSize * 0.5) {
            chip("전체", selected: store.selectedCategory == nil) { store.selectedCategory = nil }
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
            .foregroundStyle(Color.white.opacity(selected ? 1 : 0.8))
            .padding(.horizontal, fontSize * 0.85)
            .padding(.vertical, fontSize * 0.42)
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
    var body: some View {
        let count = store.displayPageCount
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(i == store.currentPage ? 0.95 : 0.35))
                    .frame(width: 8, height: 8)
                    .padding(5)
                    .contentShape(Rectangle())
                    .onTapGesture { store.goToPage(i) }
            }
        }
        .opacity(count > 1 ? 1 : 0)
    }
}
