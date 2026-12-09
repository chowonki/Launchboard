//
//  SearchGrid.swift
//  Launchboard
//

import AppKit
import SwiftUI

struct SearchGrid: View {
    @ObservedObject var store: LauncherStore
    @ObservedObject private var motion: MotionState

    init(store: LauncherStore) {
        self.store = store
        self.motion = store.motion
    }

    var body: some View {
        let m = store.metrics
        let entries = store.visibleSearchEntries()
        // 스크롤·페이지 넘김은 격자 레이어를 통째로 옮김 (GridHost)
        ZStack(alignment: .topLeading) {
            ForEach(entries) { entry in
                SearchItemView(store: store, app: entry.app, iconSize: m.iconSize, width: m.cellW,
                               selected: store.isSearching && entry.index == store.searchSelection)
                    .position(m.center(index: entry.index, currentPage: 0, offset: 0))
                    .transition(.identity)
            }
        }
        .frame(width: m.size.width, height: m.size.height, alignment: .topLeading)
    }
}

struct SearchItemView: View {
    @ObservedObject var store: LauncherStore
    let app: AppInfo
    let iconSize: CGFloat
    let width: CGFloat
    let selected: Bool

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
                .frame(width: width - 8)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.2 : 0))
        )
        .frame(width: width, height: iconSize + labelOffset * 2)
        .contentShape(Rectangle())
        .onTapGesture { store.launch(app.path) }
    }
}
