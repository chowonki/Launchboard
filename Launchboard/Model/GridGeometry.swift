//
//  GridGeometry.swift
//  Launchboard
//

import SwiftUI

// MARK: - 격자 계산

struct GridMetrics: Equatable {
    var size: CGSize
    var insets: EdgeInsets
    /// 팝업 모드: 화면 전체가 아니라 가운데 작은 패널 안에 배치
    var compact: Bool
    let cols = Config.columns
    /// 팝업은 macOS 27 앱 보기처럼 한 화면에 4줄
    let rows: Int
    /// 세로 스크롤 방식: 페이지 없이 모든 줄을 위아래로 이어 배치하고,
    /// 스크롤 양(scrollOffset, 아래로 내릴수록 음수)만큼 위로 올려 그림
    var vertical: Bool
    /// 맨 위에 최근·자주 사용 앱 줄을 고정해 둠 (격자는 그 아래 한 줄부터)
    var pinned: Bool

    init(size: CGSize = CGSize(width: 1440, height: 900), insets: EdgeInsets = EdgeInsets(),
         compact: Bool = false, vertical: Bool = false, pinned: Bool = false) {
        self.size = size
        self.insets = insets
        self.compact = compact
        self.vertical = vertical
        self.pinned = pinned
        // 고정 줄이 있으면 창 크기는 그대로 두고 격자를 한 줄 줄임 (칸 크기는 그대로)
        self.rows = (compact ? 4 : Config.rows) - (pinned ? 1 : 0)
    }

    /// 팝업 패널의 모서리 반경
    static let popupCornerRadius: CGFloat = 36
    /// 유리 재질 위에 까는 어두운 막의 진하기 (팝업 패널 / 전체 화면)
    static let panelDim: Double = 0.3
    static let fullScreenDim: Double = 0.3
    /// 팝업이 나타날 때 시작 배율과 걸리는 시간 (macOS 27 앱 보기 녹화 실측: 약 1.12배에서 0.12초 동안 줄어듦)
    static let popupAppearScale: CGFloat = 1.12
    static let popupAppearDuration: Double = 0.2
    static let popupAppearBounce: CGFloat = 0.3
    static let popupAppearFadeDuration: Double = 0.08
    /// 팝업 패널 둘레에 그림자를 그릴 여백 (창은 패널보다 이만큼 큼)
    static let popupShadowMargin: CGFloat = 60

    /// 화면의 사용 가능 영역에 맞춘 팝업 크기 (위쪽 검색창 줄 + 앱 목록 패널).
    /// macOS 27 앱 보기 실측: 패널 약 844×518pt, 검색창 520×86pt, 둘 사이 12pt
    static func popupSize(in visible: CGSize) -> CGSize {
        CGSize(width: min(844, visible.width - 80), height: min(616, visible.height - 80))
    }

    /// 팝업 모드에서 앱 목록 패널이 시작하는 위치.
    /// macOS 27 앱 보기처럼 검색창은 그 위에 따로 떠 있고, 패널은 그 아래부터 그림
    var panelTop: CGFloat { compact ? Self.searchSize.height + 12 : 0 }
    /// 검색창 크기 (macOS 27 앱 보기와 비슷하게)
    static let searchSize = CGSize(width: 520, height: 86)

    var searchY: CGFloat { compact ? Self.searchSize.height / 2 : insets.top + 67 }
    /// 검색창 아래 카테고리 칩 줄 위치
    var chipsY: CGFloat { compact ? panelTop + 32 : insets.top + 140 }
    var dotsY: CGFloat { compact ? size.height - 22 : size.height - insets.bottom - 34 }

    var perPage: Int { cols * rows }

    /// 고정 줄이 있으면 그 줄의 높이 (격자 한 칸 높이와 같음)
    private var pinnedRowH: CGFloat { pinned ? baseGridRect.height / CGFloat(rows + 1) : 0 }
    /// 고정 줄 가운데 높이
    var pinnedY: CGFloat { baseGridRect.minY + pinnedRowH / 2 }

    var gridRect: CGRect {
        let base = baseGridRect
        let h = pinnedRowH
        return CGRect(x: base.minX, y: base.minY + h, width: base.width, height: base.height - h)
    }

    /// 고정 줄을 포함한 앱 영역
    private var baseGridRect: CGRect {
        if compact {
            let top: CGFloat = panelTop + 48, bottom: CGFloat = 44, side: CGFloat = 28
            return CGRect(x: side, y: top,
                          width: max(300, size.width - side * 2),
                          height: max(250, size.height - top - bottom))
        }
        let top = insets.top + 168
        let bottom = insets.bottom + 70
        let side = max(insets.leading, insets.trailing) + max(50, size.width * 0.09)
        return CGRect(x: side, y: top,
                      width: max(300, size.width - side * 2),
                      height: max(250, size.height - top - bottom))
    }

    var cellW: CGFloat { gridRect.width / CGFloat(cols) }
    var cellH: CGFloat { gridRect.height / CGFloat(rows) }
    var iconSize: CGFloat {
        // 팝업: 순정 앱 보기의 아이콘(그림 여백 포함 약 74pt, 보이는 크기 약 60pt)에 맞춤
        compact ? min(cellW * 0.66, cellH * 0.7, 74) : min(min(cellW * 0.66, cellH * 0.64), 128)
    }

    /// 세로 스크롤에서 앱이 보이는 영역 (격자 맨 윗줄부터 패널 아래 가장자리까지; 이 밖은 잘라냄)
    var scrollClip: CGRect {
        let top = gridRect.minY - 6
        let bottom = compact ? size.height - 10 : size.height - insets.bottom - 20
        return CGRect(x: 0, y: top, width: size.width, height: bottom - top)
    }

    /// 세로 스크롤에서 잘림 영역 위아래 가장자리를 흐리게 하는 높이
    var scrollFade: CGFloat { min(24, scrollClip.height * 0.1) }

    /// 세로 스크롤에서 줄 수가 count개일 때 내릴 수 있는 최대 양 (0 이상)
    func maxScroll(count: Int) -> CGFloat {
        let rowsTotal = (count + cols - 1) / cols
        // 마지막 줄이 아래 흐림 막 위에서 끝날 때까지 (끝까지 내렸을 때 이름이 흐려지지 않게)
        return max(0, gridRect.minY + CGFloat(rowsTotal) * cellH - (scrollClip.maxY - scrollFade))
    }

    func center(index: Int, currentPage: Int, offset: CGFloat) -> CGPoint {
        if vertical {
            let col = index % cols
            let row = index / cols
            return CGPoint(x: gridRect.minX + (CGFloat(col) + 0.5) * cellW,
                           y: gridRect.minY + (CGFloat(row) + 0.5) * cellH + offset)
        }
        let page = index / perPage
        let slot = index % perPage
        let col = slot % cols
        let row = slot / cols
        let x = gridRect.minX + (CGFloat(col) + 0.5) * cellW + CGFloat(page - currentPage) * size.width + offset
        let y = gridRect.minY + (CGFloat(row) + 0.5) * cellH
        return CGPoint(x: x, y: y)
    }

    /// 페이지 방식: 현재 페이지 안의 칸 번호. 세로 스크롤: offset을 반영한 전체 칸 번호
    func slot(at p: CGPoint, offset: CGFloat = 0) -> Int? {
        if vertical {
            guard scrollClip.contains(p), p.x >= gridRect.minX, p.x <= gridRect.maxX else { return nil }
            let col = min(cols - 1, max(0, Int((p.x - gridRect.minX) / cellW)))
            let row = max(0, Int((p.y - gridRect.minY - offset) / cellH))
            return row * cols + col
        }
        guard gridRect.contains(p) else { return nil }
        let col = min(cols - 1, max(0, Int((p.x - gridRect.minX) / cellW)))
        let row = min(rows - 1, max(0, Int((p.y - gridRect.minY) / cellH)))
        return row * cols + col
    }
}

struct FolderGeometry {
    static let header: CGFloat = 76
    static let pad: CGFloat = 24
    let rect: CGRect
    let cols: Int
    let cellW: CGFloat
    let cellH: CGFloat
    let iconSize: CGFloat

    init(count: Int, metrics m: GridMetrics) {
        cols = m.cols
        // 팝업처럼 좁은 패널에서는 폴더가 패널 밖으로 나가지 않게 폭을 줄임
        let w = min(m.cellW * CGFloat(m.cols) + FolderGeometry.pad * 2, m.size.width - 16)
        cellW = (w - FolderGeometry.pad * 2) / CGFloat(m.cols)
        let rows = max(1, (count + m.cols - 1) / m.cols)
        let available = m.size.height - m.insets.top - m.insets.bottom - (m.compact ? 40 : 120)
        cellH = max(60, min(m.cellH, (available - FolderGeometry.header - FolderGeometry.pad) / CGFloat(rows)))
        iconSize = min(m.iconSize, cellH * 0.64)
        let h = FolderGeometry.header + cellH * CGFloat(rows) + FolderGeometry.pad
        rect = CGRect(x: (m.size.width - w) / 2,
                      y: max(m.compact ? 8 : m.insets.top + 40, (m.size.height - h) / 2),
                      width: w, height: h)
    }

    func center(_ i: Int) -> CGPoint {
        let col = i % cols
        let row = i / cols
        return CGPoint(x: rect.minX + FolderGeometry.pad + (CGFloat(col) + 0.5) * cellW,
                       y: rect.minY + FolderGeometry.header + (CGFloat(row) + 0.5) * cellH)
    }

    func slot(at p: CGPoint) -> Int? {
        let inner = CGRect(x: rect.minX + FolderGeometry.pad,
                           y: rect.minY + FolderGeometry.header,
                           width: cellW * CGFloat(cols),
                           height: rect.height - FolderGeometry.header - FolderGeometry.pad)
        guard inner.contains(p) else { return nil }
        let col = min(cols - 1, max(0, Int((p.x - inner.minX) / cellW)))
        let row = max(0, Int((p.y - inner.minY) / cellH))
        return row * cols + col
    }
}
