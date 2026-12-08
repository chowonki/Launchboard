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
    let rows = Config.rows

    init(size: CGSize = CGSize(width: 1440, height: 900), insets: EdgeInsets = EdgeInsets(),
         compact: Bool = false) {
        self.size = size
        self.insets = insets
        self.compact = compact
    }

    /// 팝업 패널의 모서리 반경
    static let popupCornerRadius: CGFloat = 26
    /// 팝업 패널 둘레에 그림자를 그릴 여백 (창은 패널보다 이만큼 큼)
    static let popupShadowMargin: CGFloat = 60

    /// 화면의 사용 가능 영역에 맞춘 팝업 패널 크기
    static func popupSize(in visible: CGSize) -> CGSize {
        CGSize(width: min(920, visible.width - 80), height: min(770, visible.height - 80))
    }

    /// 팝업 모드에서 앱 목록 패널이 시작하는 위치.
    /// macOS 27 앱 보기처럼 검색창은 그 위에 따로 떠 있고, 패널은 그 아래부터 그림
    var panelTop: CGFloat { compact ? 94 : 0 }
    /// 검색창 크기 (macOS 27 앱 보기와 비슷하게)
    static let searchSize = CGSize(width: 516, height: 80)

    var searchY: CGFloat { compact ? 40 : insets.top + 64 }
    /// 검색창 아래 카테고리 칩 줄 위치
    var chipsY: CGFloat { compact ? panelTop + 28 : insets.top + 136 }
    var dotsY: CGFloat { compact ? size.height - 22 : size.height - insets.bottom - 34 }

    var perPage: Int { cols * rows }

    var gridRect: CGRect {
        if compact {
            let top: CGFloat = panelTop + 56, bottom: CGFloat = 40, side: CGFloat = 26
            return CGRect(x: side, y: top,
                          width: max(300, size.width - side * 2),
                          height: max(250, size.height - top - bottom))
        }
        let top = insets.top + 164
        let bottom = insets.bottom + 70
        let side = max(insets.leading, insets.trailing) + max(50, size.width * 0.09)
        return CGRect(x: side, y: top,
                      width: max(300, size.width - side * 2),
                      height: max(250, size.height - top - bottom))
    }

    var cellW: CGFloat { gridRect.width / CGFloat(cols) }
    var cellH: CGFloat { gridRect.height / CGFloat(rows) }
    var iconSize: CGFloat { min(min(cellW * 0.66, cellH * 0.64), 128) }

    func center(index: Int, currentPage: Int, offset: CGFloat) -> CGPoint {
        let page = index / perPage
        let slot = index % perPage
        let col = slot % cols
        let row = slot / cols
        let x = gridRect.minX + (CGFloat(col) + 0.5) * cellW + CGFloat(page - currentPage) * size.width + offset
        let y = gridRect.minY + (CGFloat(row) + 0.5) * cellH
        return CGPoint(x: x, y: y)
    }

    func slot(at p: CGPoint) -> Int? {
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
