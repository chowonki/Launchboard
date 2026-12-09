//
//  AppGrid.swift
//  Launchboard
//

import AppKit
import SwiftUI

struct AppGrid: View {
    @ObservedObject var store: LauncherStore
    /// 그릴 범위·끌기 위치. 스크롤·페이지 넘김 자체는 격자 레이어를 옮기므로 여기를 다시 계산하지 않음
    @ObservedObject private var motion: MotionState

    init(store: LauncherStore) {
        self.store = store
        self.motion = store.motion
    }

    var body: some View {
        let m = store.metrics
        let entries = store.visibleGridEntries()
        TimelineView(.animation(minimumInterval: nil, paused: !store.wiggling)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack(alignment: .topLeading) {
                ForEach(entries) { entry in
                    let isDragged = store.draggingID == entry.item.id
                    GridItemView(store: store, item: entry.item, iconSize: m.iconSize, width: m.cellW)
                        .rotationEffect(.degrees(wiggleAngle(t: t, index: entry.index, active: store.wiggling && !isDragged)))
                        // 끄는 동안은 격자 밖(DragGhost)에 그려서 페이지가 넘어가도 커서 아래에 있게 함.
                        // 놓는 순간 바로 보이며 그 자리에서 제 칸으로 미끄러져 들어감
                        .opacity(isDragged ? 0.001 : 1)
                        .animation(nil, value: isDragged)
                        .scaleEffect(isDragged ? 1.12 : 1)
                        .position(store.position(for: entry))
                        .zIndex(isDragged ? 10 : 0)
                        // 페이지를 넘길 때 화면 밖에서 들어오고 빠지는 아이콘에 나타남·사라짐 애니메이션을 붙이지 않음
                        .transition(.identity)
                }
            }
            .frame(width: m.size.width, height: m.size.height, alignment: .topLeading)
        }
    }

    private func wiggleAngle(t: Double, index: Int, active: Bool) -> Double {
        guard active else { return 0 }
        return wiggleRotation(time: t, index: index)
    }
}

/// 끌고 있는 아이콘. 격자 레이어 밖에 그려서 페이지가 넘어가는 동안에도 커서를 따라감
struct DragGhost: View {
    @ObservedObject var store: LauncherStore
    @ObservedObject private var motion: MotionState

    init(store: LauncherStore) {
        self.store = store
        self.motion = store.motion
    }

    var body: some View {
        let m = store.metrics
        if let id = store.draggingID, let item = store.layout.first(where: { $0.id == id }) {
            GridItemView(store: store, item: item, iconSize: m.iconSize, width: m.cellW)
                .scaleEffect(1.12)
                .position(motion.dragLocation)
                .allowsHitTesting(false)
                .transition(.asymmetric(insertion: .scale(scale: 1 / 1.12), removal: .identity))
        }
    }
}

struct GridItemView: View {
    @ObservedObject var store: LauncherStore
    let item: LaunchItem
    let iconSize: CGFloat
    let width: CGFloat

    var body: some View {
        let isDragged = store.draggingID == item.id
        let isMergeTarget = store.mergeTargetID == item.id
        VStack(spacing: 6) {
            icon(isMergeTarget: isMergeTarget)
                .frame(width: iconSize, height: iconSize)
                .overlay(alignment: .topLeading) { deleteBadge(isDragged: isDragged) }
            Text(store.displayName(item))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width - 8)
                .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                .opacity(isDragged ? 0 : 1)
        }
        .frame(width: width, height: iconSize + labelOffset * 2)
        .contentShape(Rectangle())
        .onTapGesture { store.activate(item) }
        .simultaneousGesture(
            // 길게 누르면 흔들림 모드 (움직이면 취소되고 드래그로 넘어감)
            LongPressGesture(minimumDuration: Config.longPressDuration, maximumDistance: 3)
                .onEnded { _ in store.enterEditing() }
        )
        .gesture(
            DragGesture(minimumDistance: Config.dragThreshold, coordinateSpace: .named("grid"))
                .onChanged { value in
                    // 격자 레이어 안 좌표를 화면 좌표로 바꿔 넘김
                    store.dragChanged(id: item.id, location: store.gridToRoot(value.location),
                                      start: store.gridToRoot(value.startLocation))
                }
                .onEnded { _ in store.dragEnded() }
        )
        .contextMenu { menu }
    }

    @ViewBuilder
    private func deleteBadge(isDragged: Bool) -> some View {
        if case .app(let path) = item, store.wiggling, !isDragged,
           store.draggingID == nil, store.isDeletable(path) {
            DeleteBadge(size: max(18, iconSize * 0.24)) { store.requestDelete(path) }
                .offset(x: -iconSize * 0.06, y: -iconSize * 0.06)
                .transition(.scale.combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func icon(isMergeTarget: Bool) -> some View {
        switch item {
        case .app(let path):
            ZStack {
                if isMergeTarget {
                    RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous)
                        .fill(Color.white.opacity(0.3))
                        .frame(width: iconSize * 1.2, height: iconSize * 1.2)
                }
                Image(nsImage: store.icon(for: path))
                    .resizable()
                    .interpolation(.high)
                    .scaleEffect(isMergeTarget ? 0.85 : 1)
            }
        case .folder(let folder):
            FolderIcon(store: store, folder: folder, size: iconSize, highlighted: isMergeTarget)
                .scaleEffect(isMergeTarget ? 1.15 : 1)
        }
    }

    @ViewBuilder private var menu: some View {
        switch item {
        case .app(let path):
            Button("열기") { store.launch(path) }
            Button("Finder에서 보기") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            Button("AppsPad에서 숨기기") { store.hideFromList(path) }
            Divider()
            Button("새 폴더 만들기") { store.createFolder(with: path) }
            if !store.folders.isEmpty {
                Menu("폴더로 이동") {
                    ForEach(store.folders) { folder in
                        Button(folder.name) { store.addToFolder(path, folderID: folder.id) }
                    }
                }
            }
            if store.isDeletable(path) {
                Divider()
                Button("휴지통으로 이동") { store.requestDelete(path) }
            }
        case .folder(let folder):
            Button("열기") { store.openFolder(folder.id) }
            Button("폴더 해제") { store.ungroup(folder.id) }
        }
    }
}

struct FolderIcon: View {
    @ObservedObject var store: LauncherStore
    let folder: Folder
    let size: CGFloat
    let highlighted: Bool

    var body: some View {
        // 앱 아이콘은 이미지 안에 여백이 있어 실제 그림이 칸의 약 82%만 차지함.
        // 폴더 판도 같은 비율로 줄여야 옆 아이콘과 크기가 맞아 보임
        let size = self.size * 0.82
        let mini = size * 0.22
        let gap = size * 0.06
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Color.white.opacity(highlighted ? 0.4 : 0.22))
            .frame(width: size, height: size)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: gap) {
                            ForEach(0..<3, id: \.self) { col in
                                miniIcon(at: row * 3 + col, size: mini)
                            }
                        }
                    }
                }
                .padding(size * 0.11)
            }
            .frame(width: self.size, height: self.size)
    }

    @ViewBuilder
    private func miniIcon(at index: Int, size: CGFloat) -> some View {
        if index < folder.apps.count {
            Image(nsImage: store.icon(for: folder.apps[index]))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }
}

/// Launchpad 흔들림 모드의 ⓧ 삭제 버튼
struct DeleteBadge: View {
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(white: 0.82))
                .shadow(color: Color.black.opacity(0.35), radius: 2, y: 1)
            Image(systemName: "xmark")
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(Color(white: 0.25))
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .onTapGesture { action() }
    }
}
