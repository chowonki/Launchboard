//
//  LauncherStore.swift
//  Launchboard
//

import AppKit
import SwiftUI

// MARK: - 움직임 상태

/// 스크롤·페이지·끌기 위치처럼 매 프레임 바뀌는 값.
/// 스토어와 따로 두어, 이 값이 바뀔 때 아이콘 뷰 전체가 다시 그려지지 않게 함
/// (격자는 통째로 옮기고 끌던 아이콘만 따라 움직여서 ProMotion 120Hz에서도 끊기지 않게)
@MainActor
final class MotionState: ObservableObject {
    @Published var page = 0
    @Published var dragLocation: CGPoint = .zero
    /// 그릴 범위 (페이지 방식: 페이지 번호, 세로 스크롤: 줄 번호). 이 값이 바뀔 때만 격자를 다시 계산
    @Published var span: ClosedRange<Int> = -1...1
    /// 스크롤 양. SwiftUI를 거치지 않고 onShift로 격자 레이어를 바로 옮김(Core Animation → 120Hz)
    var offset: CGFloat = 0
    /// 격자 레이어를 옮기는 곳 (옮길 양, 스프링 애니메이션이면 그 값)
    var onShift: ((CGSize, ShiftSpring?) -> Void)?
}

/// 격자 레이어를 옮길 때 쓰는 스프링 (SwiftUI spring(response:dampingFraction:)과 같은 뜻)
struct ShiftSpring {
    let response: Double
    let damping: Double
    /// 시작 속도 (옮김 양 기준 pt/초). nil이면 지금 움직이던 속도를 이어받음
    var velocity: CGVector? = nil
    /// 시작 속도 상한
    var maxSpeed: Double = .infinity

    /// 끝에서 튕김: 살짝 넘어갔다가 되돌아옴
    static let bounce = ShiftSpring(response: 0.42, damping: 0.62)
}

// MARK: - 상태 저장소

@MainActor
final class LauncherStore: ObservableObject {
    let motion = MotionState()
    @Published private(set) var apps: [String: AppInfo] = [:]
    @Published var layout: [LaunchItem] = []
    @Published private(set) var searchResults: [AppInfo] = []
    /// 맨 위 고정 줄에 보여 줄 앱 (최근 사용 또는 자주 사용)
    @Published private(set) var pinnedApps: [AppInfo] = []
    private var pinnedToken = 0
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            let wasEmpty = oldValue.trimmingCharacters(in: .whitespaces).isEmpty
            filterChanged(wasFiltering: !wasEmpty || selectedCategory != nil)
        }
    }
    /// 카테고리별 보기에서 고른 카테고리 (nil = 전체, 원래 배치 그대로)
    @Published var selectedCategory: AppCategory? {
        didSet {
            guard selectedCategory != oldValue else { return }
            filterChanged(wasFiltering: oldValue != nil || isSearching)
        }
    }
    /// 앱이 하나라도 있는 카테고리 (칩으로 표시)
    @Published private(set) var availableCategories: [AppCategory] = []
    private var categoryCache: [String: AppCategory] = [:]
    @Published var searchSelection = 0
    var currentPage: Int {
        get { motion.page }
        set {
            if motion.page != newValue { motion.page = newValue }
            shiftChanged()
        }
    }
    var scrollOffset: CGFloat {
        get { motion.offset }
        set {
            motion.offset = newValue
            shiftChanged()
        }
    }
    private var shiftBatch = 0
    private var pendingSpring: ShiftSpring?
    private var shiftGeneration = 0

    /// 페이지·스크롤이 바뀌면 그릴 범위를 맞추고 격자 레이어를 옮김
    private func shiftChanged() {
        guard shiftBatch == 0 else { return }
        refreshSpan(keepPrevious: pendingSpring != nil)
        shiftGeneration += 1
        motion.onShift?(gridShift, pendingSpring)
    }

    /// body 안의 페이지·스크롤 변경을 한 번의 스프링 애니메이션으로 옮김
    private func animateShift(_ spring: ShiftSpring, _ body: () -> Void) {
        shiftBatch += 1
        body()
        shiftBatch -= 1
        pendingSpring = spring
        shiftChanged()
        pendingSpring = nil
    }

    /// 격자 레이어 애니메이션이 끝나면 지나온 페이지는 그리지 않음
    func shiftSettled() {
        refreshSpan(keepPrevious: false)
    }

    private func computeSpan() -> ClosedRange<Int> {
        let m = metrics
        if m.vertical {
            let firstRow = Int(max(0, -scrollOffset) / max(1, m.cellH))
            let step = max(1, m.rows / 2)
            let base = firstRow / step * step
            return (base - m.rows)...(base + m.rows * 2 + step)
        }
        return (currentPage - 1)...(currentPage + 1)
    }

    /// 애니메이션 중에는 출발 범위도 남겨 둬서, 여러 페이지를 건너뛸 때도 빠져나가는 페이지가 보이게 함
    private func refreshSpan(keepPrevious: Bool) {
        var s = computeSpan()
        if keepPrevious {
            s = min(s.lowerBound, motion.span.lowerBound)...max(s.upperBound, motion.span.upperBound)
        }
        if s != motion.span { motion.span = s }
    }

    /// 격자 레이어 안 좌표 → 화면(root) 좌표
    func gridToRoot(_ p: CGPoint) -> CGPoint {
        let s = gridShift
        return CGPoint(x: p.x + s.width, y: p.y + s.height)
    }

    /// 격자 레이어 안 좌표(p)가 앱 칸 위인지. 아니면 클릭이 뒤의 빈 곳으로 가게 함
    func gridHits(_ p: CGPoint) -> Bool {
        let m = metrics
        let count = isFiltering ? searchResults.count : layout.count
        guard count > 0, m.cellW > 0, m.cellH > 0 else { return false }
        let root = gridToRoot(p)
        let index: Int
        if m.vertical {
            guard m.scrollClip.contains(root), p.x >= m.gridRect.minX, p.x < m.gridRect.maxX,
                  p.y >= m.gridRect.minY else { return false }
            let col = Int((p.x - m.gridRect.minX) / m.cellW)
            let row = Int((p.y - m.gridRect.minY) / m.cellH)
            index = row * m.cols + col
        } else {
            guard m.size.width > 0, p.x >= 0 else { return false }
            let page = Int(p.x / m.size.width)
            let local = CGPoint(x: p.x - CGFloat(page) * m.size.width, y: p.y)
            guard let slot = m.slot(at: local) else { return false }
            index = page * m.perPage + slot
        }
        guard index >= 0, index < count else { return false }
        let c = m.center(index: index, currentPage: 0, offset: 0)
        return abs(p.x - c.x) <= m.cellW / 2 && abs(p.y - c.y) <= m.iconSize / 2 + labelOffset + 4
    }

    @Published var metrics = GridMetrics() {
        didSet { refreshSpan(keepPrevious: false) }
    }
    @Published var openFolderID: UUID?
    @Published var editing = false
    @Published var shown = false
    /// 팝업 창을 끌어 옮기는 중이면 true. 이동하는 동안 앱 목록 패널을 접어 둠
    @Published var movingWindow = false
    @Published var focusToken = 0

    // 메인 격자 드래그
    @Published var draggingID: String?
    var dragLocation: CGPoint {
        get { motion.dragLocation }
        set { motion.dragLocation = newValue }
    }
    @Published var mergeTargetID: String?
    // 폴더 안 드래그
    @Published var folderDragPath: String?
    @Published var folderDragOutside = false

    var onLaunch: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onAppTrashed: (() -> Void)?

    private var pageBeforeSearch = 0
    private var scrollBeforeSearch: CGFloat = 0
    /// 세로 스크롤: 빈 곳을 끌기 시작할 때의 스크롤 위치
    private var swipeStartOffset: CGFloat?
    private var iconCache: [String: NSImage] = [:]
    private var grabOffset: CGSize = .zero
    private var lastCursor: CGPoint = .zero
    private var mergeCandidateID: String?
    private var mergeTask: Task<Void, Never>?
    /// 자리 바꾸기는 그 칸에 잠깐 머물렀을 때만 함. 지나가는 길에 바로 바꾸면
    /// 옆 아이콘 위로 가서 폴더를 만들기 전에 그 아이콘이 먼저 비켜나 버림
    private var reorderTask: Task<Void, Never>?
    private var reorderTarget: Int?
    private static let reorderDelay: UInt64 = 200_000_000
    private var edgeTask: Task<Void, Never>?
    private var edgeDirection = 0
    private var lastWheelFlip = Date.distantPast
    /// 마지막으로 끝에서 튕긴 시각 (튕기는 동안 남은 관성·휠 입력은 무시)
    private var bouncedAt = Date.distantPast
    private var bouncing: Bool { Date().timeIntervalSince(bouncedAt) < 0.5 }
    /// 이번 트랙패드 제스처(관성 포함)에서 이미 끝에서 튕겼는지
    private var gestureBounced = false
    /// 부드러운 휠 스크롤로 끝을 넘어 굴린 양 (저항을 주기 전 값). 0이면 범위 안
    private var wheelOverscroll: CGFloat = 0
    private var wheelReleaseWork: DispatchWorkItem?
    private let layoutKey = "layout.v2"

    init() {
        loadLayout()
        reload()
    }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    /// 검색 중이거나 카테고리를 골라서, 원래 배치 대신 걸러낸 목록을 보여 주는 중인지
    var isFiltering: Bool { isSearching || selectedCategory != nil }

    /// 검색어·카테고리가 바뀌면 목록을 다시 만들고 첫 페이지로. 필터가 다 풀리면 보던 페이지로 복귀
    private func filterChanged(wasFiltering: Bool) {
        updateSearchResults()
        searchSelection = 0
        if isFiltering && !wasFiltering { scrollBeforeSearch = scrollOffset }
        scrollOffset = 0
        if isFiltering {
            if !wasFiltering { pageBeforeSearch = currentPage }
            currentPage = 0
        } else {
            currentPage = min(pageBeforeSearch, pageCount - 1)
            if metrics.vertical { scrollOffset = clampedScroll(scrollBeforeSearch) }
        }
    }

    func category(of path: String) -> AppCategory {
        if let cached = categoryCache[path] { return cached }
        let category = AppCategory.forApp(at: path)
        categoryCache[path] = category
        return category
    }
    var wiggling: Bool { editing }
    /// 드래그 때문에 임시로 켜진 흔들림인지 (길게 눌러서 켠 경우 false)
    private var editingFromDrag = false

    var pageCount: Int {
        if metrics.vertical { return 1 }
        let n = isFiltering ? searchResults.count : layout.count
        return max(1, (n + metrics.perPage - 1) / metrics.perPage)
    }

    var displayPageCount: Int { max(pageCount, currentPage + 1) }

    // MARK: 앱 목록

    func reload() {
        let discovered = Self.scanApplications()
        let modernSiri = Self.modernSiriPath(in: discovered)
        // An existing saved layout refers to the old bundle path. Preserve its page
        // position (and folder membership) instead of appending the new icon at the end.
        if let modernSiri {
            migrateLegacySiri(to: modernSiri)
        }
        let userHidden = hiddenAppPaths
        apps = discovered.filter { !userHidden.contains($0.key) }
        iconCache.removeAll()
        reconcile()
        categoryCache = categoryCache.filter { apps[$0.key] != nil }
        let used = Set(apps.keys.map { category(of: $0) })
        availableCategories = AppCategory.allCases.filter { used.contains($0) }
        if let selected = selectedCategory, !used.contains(selected) { selectedCategory = nil }
        updateSearchResults()
        refreshPinned()
        if currentPage > pageCount - 1 { currentPage = pageCount - 1 }
        if metrics.vertical { scrollOffset = clampedScroll(scrollOffset) }
    }

    /// 고정 줄의 앱을 macOS Spotlight 사용 기록(마지막 사용일, 최근 사용한 날 수)으로 고름.
    /// Dock이나 Finder로 연 앱도 기록되므로 AppsPad에서 연 앱만 세는 것보다 정확함
    func refreshPinned() {
        let mode = AppSettings.shared.pinnedRow
        guard mode != .off else { pinnedApps = []; return }
        pinnedToken += 1
        let token = pinnedToken
        // 다른 위치에 있는 AppsPad 자신은 빼고 고름
        let selfID = Bundle.main.bundleIdentifier
        let candidates = apps.values.filter { Bundle(path: $0.path)?.bundleIdentifier != selfID }
        let limit = metrics.cols
        DispatchQueue.global(qos: .userInitiated).async {
            let monthAgo = Date().addingTimeInterval(-30 * 86400)
            var scored: [(app: AppInfo, key: [Double])] = []
            for app in candidates {
                guard let item = MDItemCreateWithURL(nil, URL(fileURLWithPath: app.path) as CFURL) else { continue }
                let last = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
                switch mode {
                case .recent:
                    if let last { scored.append((app, [last.timeIntervalSinceReferenceDate])) }
                case .frequent:
                    let days = (MDItemCopyAttribute(item, "kMDItemUsedDates" as CFString) as? [Date] ?? [])
                        .filter { $0 >= monthAgo }.count
                    let uses = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.doubleValue ?? 0
                    if days > 0 || uses > 0 {
                        // 최근 30일 중 쓴 날 수 → 전체 사용 횟수 → 마지막 사용일 순
                        scored.append((app, [Double(days), uses, last?.timeIntervalSinceReferenceDate ?? 0]))
                    }
                case .off:
                    break
                }
            }
            let picked = scored.sorted { $0.key.lexicographicallyPrecedes($1.key, by: >) }.prefix(limit).map(\.app)
            DispatchQueue.main.async {
                guard token == self.pinnedToken else { return }
                if picked != self.pinnedApps { self.pinnedApps = picked }
            }
        }
    }

    /// 고정 줄의 앱 클릭
    func activatePinned(_ path: String) {
        if editing {
            withAnimation { editing = false }
        } else {
            launch(path)
        }
    }

    private func migrateLegacySiri(to modern: String) {
        let old = ((modern as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent("Siri.app")
        guard old != modern else { return }

        var changed = false
        var seen = Set<String>()
        layout = layout.map { item in
            switch item {
            case .app(let path):
                let target = path == old ? modern : path
                if path != target { changed = true }
                if seen.insert(target).inserted { return .app(target) }
                changed = true
                return .app("")
            case .folder(var folder):
                let oldApps = folder.apps
                folder.apps = folder.apps.map { $0 == old ? modern : $0 }
                    .filter { seen.insert($0).inserted }
                if folder.apps != oldApps { changed = true }
                return .folder(folder)
            }
        }.filter {
            if case .app(let path) = $0 { return !path.isEmpty }
            return true
        }
        if changed { saveLayout() }

        // Retain the user's explicit decision to hide Siri after its bundle moved.
        var hidden = hiddenAppPaths
        if hidden.remove(old) != nil {
            hidden.insert(modern)
            UserDefaults.standard.set(Array(hidden), forKey: hiddenKey)
        }
    }

    static func scanApplications() -> [String: AppInfo] {
        let fm = FileManager.default
        let selfPath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let home = fm.homeDirectoryForCurrentUser.path
        var result: [String: AppInfo] = [:]

        func scan(_ dir: String, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names where !name.hasPrefix(".") && name != "__MACOSX" {
                let full = (dir as NSString).appendingPathComponent(name)
                // Finder에서 숨김 처리된 항목(숨김 속성)은 Launchpad처럼 표시하지 않음
                if isHidden(full) { continue }
                if name.hasSuffix(".app") {
                    let resolved = URL(fileURLWithPath: full).resolvingSymlinksInPath().path
                    if resolved == selfPath || result[resolved] != nil || isHidden(resolved) { continue }
                    // Archive metadata can contain empty .app directories. Only list
                    // application bundles with an executable, not just an .app suffix.
                    guard let bundle = Bundle(path: resolved),
                          bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                          let executable = bundle.executableURL,
                          fm.isExecutableFile(atPath: executable.path) else { continue }
                    var display = fm.displayName(atPath: full)
                    if display.hasSuffix(".app") { display = String(display.dropLast(4)) }
                    let source: AppSource
                    if full.hasPrefix("/System/Applications/Utilities") {
                        source = .utility
                    } else if full.hasPrefix("/System/Applications") {
                        source = .system
                    } else {
                        source = .user
                    }
                    let deletable = source == .user && !resolved.hasPrefix("/System")
                    result[resolved] = AppInfo(path: resolved, name: display,
                                               fileName: String(name.dropLast(4)), source: source,
                                               deletable: deletable)
                } else if depth < 2 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                        scan(full, depth: depth + 1)
                    }
                }
            }
        }

        for root in ["/System/Applications", "/Applications", home + "/Applications"] {
            scan(root, depth: 0)
        }
        return removingSameNameTwins(removingDuplicates(result))
    }

    /// Tahoe can ship Siri.app and Siri AI.app side by side, both displayed as "Siri".
    /// The legacy path must not steal the icon/launch action from the modern Siri app.
    /// Only prefer the new bundle if the actual app was discovered on this Mac.
    private static func modernSiriPath(in apps: [String: AppInfo]) -> String? {
        apps.values.first { app in
            guard app.source == .system,
                  app.path == "/System/Applications/Siri AI.app",
                  let bundle = Bundle(path: app.path),
                  bundle.bundleIdentifier == "com.apple.campo",
                  let executable = bundle.executableURL else { return false }
            return FileManager.default.isExecutableFile(atPath: executable.path)
        }?.path
    }

    private static func isLegacySiri(_ app: AppInfo, replacingWith modern: String) -> Bool {
        guard app.source == .system,
              app.fileName.caseInsensitiveCompare("Siri") == .orderedSame else { return false }
        // Do not override similarly named third-party apps in /Applications.
        return (app.path as NSString).deletingLastPathComponent
            == (modern as NSString).deletingLastPathComponent
    }

    /// 같은 폴더에 같은 표시 이름을 갖는 앱이 둘 이상이면 실제 실행 대상에 맞는
    /// 번들을 우선합니다. 일반 앱은 이전처럼 파일 이름이 표시 이름과 일치하는 쪽을 유지합니다.
    private static func removingSameNameTwins(_ apps: [String: AppInfo]) -> [String: AppInfo] {
        let modernSiri = modernSiriPath(in: apps)
        var groups: [String: [AppInfo]] = [:]
        for app in apps.values {
            let dir = (app.path as NSString).deletingLastPathComponent
            groups[dir + "|" + app.name.lowercased(), default: []].append(app)
        }
        var result: [String: AppInfo] = [:]
        for group in groups.values {
            let candidates = group.filter { app in
                guard let modernSiri else { return true }
                return !isLegacySiri(app, replacingWith: modernSiri)
            }
            guard !candidates.isEmpty else { continue }
            let keep = candidates.first { $0.path == modernSiri }
                ?? candidates.first { $0.fileName.caseInsensitiveCompare($0.name) == .orderedSame }
                ?? candidates.min { ($0.fileName.count, $0.path) < ($1.fileName.count, $1.path) }!
            result[keep.path] = keep
        }
        return result
    }

    /// Finder에서 보이지 않는 항목인지. macOS가 항목을 숨기는 방법을 모두 확인해요.
    ///  1) 이름이 '.'으로 시작   2) chflags hidden (UF_HIDDEN)
    ///  3) Finder 정보의 '보이지 않음' 비트 (SetFile -a V)   4) 시스템이 보고하는 숨김 값
    private static func isHidden(_ path: String) -> Bool {
        // A visible symlink can point into a hidden directory. Check ancestors too.
        var url = URL(fileURLWithPath: path).standardizedFileURL
        while url.path != "/" {
            if isHiddenItem(url.path) { return true }
            url.deleteLastPathComponent()
        }
        return false
    }

    private static func isHiddenItem(_ path: String) -> Bool {
        if (path as NSString).lastPathComponent.hasPrefix(".") { return true }

        // 2) UF_HIDDEN 플래그 (심볼릭 링크는 링크 자체와 대상 모두 확인)
        var st = stat()
        if lstat(path, &st) == 0, st.st_flags & UInt32(UF_HIDDEN) != 0 { return true }
        if stat(path, &st) == 0, st.st_flags & UInt32(UF_HIDDEN) != 0 { return true }

        // 3) com.apple.FinderInfo 의 kIsInvisible(0x4000) 비트: 9번째 바이트의 0x40
        var info = [UInt8](repeating: 0, count: 32)
        let n = getxattr(path, "com.apple.FinderInfo", &info, 32, 0, 0)
        if n >= 9, info[8] & 0x40 != 0 { return true }

        // 4) 시스템 판단
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [.isHiddenKey]), values.isHidden == true {
            return true
        }
        return false
    }

    /// 같은 앱(번들 ID가 같은 앱)이 여러 위치에 있으면 하나만 남깁니다.
    /// 시스템 앱 > 유틸리티 > 그 외 순으로, 같으면 경로가 짧은 쪽을 남겨요.
    private static func removingDuplicates(_ apps: [String: AppInfo]) -> [String: AppInfo] {
        func priority(_ app: AppInfo) -> Int {
            switch app.source {
            case .system: return 0
            case .utility: return 1
            case .user: return 2
            }
        }
        let modernSiri = modernSiriPath(in: apps)
        var result: [String: AppInfo] = [:]
        var chosen: [String: AppInfo] = [:]   // 번들 ID → 남길 앱
        for app in apps.values {
            guard let bundleID = Bundle(path: app.path)?.bundleIdentifier else {
                result[app.path] = app
                continue
            }
            if let current = chosen[bundleID] {
                // When both Siri bundles share an identifier, the usual shortest-path
                // tie-breaker would discard Siri AI before the visible-name check.
                let isModernSiri = app.path == modernSiri
                let wasModernSiri = current.path == modernSiri
                let better = isModernSiri != wasModernSiri
                    ? isModernSiri
                    : (priority(app), app.path.count, app.path) < (priority(current), current.path.count, current.path)
                if better { chosen[bundleID] = app }
            } else {
                chosen[bundleID] = app
            }
        }
        for app in chosen.values { result[app.path] = app }
        return result
    }

    private static let systemOrder = [
        "App Store", "Safari", "Mail", "Messages", "FaceTime", "Phone", "Maps", "Photos",
        "Contacts", "Calendar", "Reminders", "Notes", "Freeform", "Music", "Podcasts", "TV",
        "News", "Books", "Stocks", "Weather", "Clock", "Home", "Find My", "Photo Booth",
        "Preview", "Journal", "Passwords", "Games", "iPhone Mirroring", "System Settings",
    ]

    private func byName(_ a: AppInfo, _ b: AppInfo) -> Bool {
        a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    /// 처음 실행 시 Launchpad 기본 배치와 비슷하게: Apple 앱 → '기타' 폴더(유틸리티) → 나머지 앱
    private func defaultLayout() -> [LaunchItem] {
        let all = Array(apps.values)
        func rank(_ a: AppInfo) -> Int { Self.systemOrder.firstIndex(of: a.fileName) ?? Int.max }
        let primary = all
            .filter { $0.source == .system || rank($0) != Int.max }
            .sorted { a, b in
                let ra = rank(a), rb = rank(b)
                if ra != rb { return ra < rb }
                return byName(a, b)
            }
        let utilities = all.filter { $0.source == .utility }.sorted(by: byName)
        let others = all.filter { $0.source == .user && rank($0) == Int.max }.sorted(by: byName)

        var items = primary.map { LaunchItem.app($0.path) }
        if !utilities.isEmpty {
            items.append(.folder(Folder(name: "기타", apps: utilities.map { $0.path })))
        }
        items.append(contentsOf: others.map { LaunchItem.app($0.path) })
        return items
    }

    private func reconcile() {
        if layout.isEmpty {
            layout = defaultLayout()
            saveLayout()
            return
        }
        var seen = Set<String>()
        var newLayout: [LaunchItem] = []
        for item in layout {
            switch item {
            case .app(let path):
                if apps[path] != nil && seen.insert(path).inserted { newLayout.append(item) }
            case .folder(var folder):
                folder.apps = folder.apps.filter { apps[$0] != nil && seen.insert($0).inserted }
                if folder.apps.count >= 2 {
                    newLayout.append(.folder(folder))
                } else if let only = folder.apps.first {
                    newLayout.append(.app(only))
                }
            }
        }
        let newcomers = apps.values.filter { !seen.contains($0.path) }.sorted(by: byName)
        newLayout.append(contentsOf: newcomers.map { LaunchItem.app($0.path) })
        if newLayout != layout {
            layout = newLayout
            saveLayout()
        }
    }

    private func loadLayout() {
        guard let data = UserDefaults.standard.data(forKey: layoutKey),
              let items = try? JSONDecoder().decode([LaunchItem].self, from: data) else { return }
        layout = items
    }

    func saveLayout() {
        if let data = try? JSONEncoder().encode(layout) {
            UserDefaults.standard.set(data, forKey: layoutKey)
        }
    }

    // MARK: 조회

    func icon(for path: String) -> NSImage {
        if let cached = iconCache[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        iconCache[path] = image
        return image
    }

    func folder(_ id: UUID) -> Folder? {
        for case .folder(let f) in layout where f.id == id { return f }
        return nil
    }

    var folders: [Folder] {
        layout.compactMap { item -> Folder? in
            if case .folder(let f) = item { return f }
            return nil
        }
    }

    func displayName(_ item: LaunchItem) -> String {
        switch item {
        case .app(let path): return apps[path]?.name ?? ""
        case .folder(let folder): return folder.name
        }
    }

    /// 격자를 통째로 옮기는 양 (페이지 방식: 가로, 세로 스크롤: 세로)
    var gridShift: CGSize {
        metrics.vertical
            ? CGSize(width: 0, height: scrollOffset)
            : CGSize(width: -CGFloat(currentPage) * metrics.size.width + scrollOffset, height: 0)
    }

    /// 통째로 옮기기 전 격자 안에서의 위치. 끌던 아이콘은 화면의 커서 자리에 오도록 옮김 양을 빼서 둠
    func position(for entry: GridEntry) -> CGPoint {
        if entry.item.id == draggingID {
            let shift = gridShift
            return CGPoint(x: dragLocation.x - shift.width, y: dragLocation.y - shift.height)
        }
        return metrics.center(index: entry.index, currentPage: 0, offset: 0)
    }

    /// 현재 페이지와 양옆 페이지만 그립니다
    func visibleGridEntries() -> [GridEntry] {
        let (lo, hi) = visibleRange(count: layout.count)
        var result: [GridEntry] = []
        if lo < hi {
            for i in lo..<hi { result.append(GridEntry(index: i, item: layout[i])) }
        }
        if let d = draggingID, let di = layout.firstIndex(where: { $0.id == d }), di < lo || di >= hi {
            result.append(GridEntry(index: di, item: layout[di]))
        }
        return result
    }

    /// 그릴 칸 범위. 페이지 방식은 현재 페이지와 양옆, 세로 스크롤은 보이는 줄과 위아래 한 화면씩
    /// (motion.span을 따르므로 스크롤할 때마다가 아니라 범위가 바뀔 때만 다시 계산됨)
    private func visibleRange(count: Int) -> (Int, Int) {
        let m = metrics
        let span = motion.span
        let unit = m.vertical ? m.cols : m.perPage
        return (min(count, max(0, span.lowerBound * unit)), min(count, max(0, (span.upperBound + 1) * unit)))
    }

    func visibleSearchEntries() -> [SearchEntry] {
        let (lo, hi) = visibleRange(count: searchResults.count)
        guard lo < hi else { return [] }
        return (lo..<hi).map { SearchEntry(index: $0, app: searchResults[$0]) }
    }

    private func updateSearchResults() {
        let q = query.trimmingCharacters(in: .whitespaces)
        var pool = Array(apps.values)
        if let selected = selectedCategory { pool = pool.filter { category(of: $0.path) == selected } }
        guard !q.isEmpty else {
            // 검색어 없이 카테고리만 고른 경우: 그 카테고리의 앱을 이름순으로
            searchResults = selectedCategory == nil ? [] : pool.sorted(by: byName)
            return
        }
        let lowered = q.lowercased()
        let matches = pool.filter { app in
            app.name.localizedCaseInsensitiveContains(q) || choseongString(app.name).contains(q)
        }
        searchResults = matches.sorted { a, b in
            let ap = a.name.lowercased().hasPrefix(lowered) || choseongString(a.name).hasPrefix(q)
            let bp = b.name.lowercased().hasPrefix(lowered) || choseongString(b.name).hasPrefix(q)
            if ap != bp { return ap }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    // MARK: 실행 / 열기

    func launch(_ path: String) {
        // Launchboard closes without restoring focus to the previous app.
        // Otherwise its delayed fade-out can push Siri behind another window.
        onLaunch?()

        // A click queued before reload may still carry the legacy Siri path.
        let targetPath = path == "/System/Applications/Siri.app"
            ? Self.modernSiriPath(in: apps) ?? path
            : path
        let url = URL(fileURLWithPath: targetPath)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.hides = false
        // Respect the selected bundle's actual path even when two Siri apps
        // share a bundle identifier or one is already running.
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, _ in
            guard let app else { return }
            DispatchQueue.main.async {
                if app.isHidden { _ = app.unhide() }
                _ = app.activate(options: [.activateAllWindows])
            }
        }
    }

    func activate(_ item: LaunchItem) {
        switch item {
        case .app(let path):
            // Launchpad처럼 흔들림 모드에서는 앱을 클릭해도 실행하지 않음
            if !editing { launch(path) }
        case .folder(let folder):
            openFolder(folder.id)
        }
    }

    /// 폴더 안 앱 클릭
    func activateInFolder(_ path: String) {
        if !editing { launch(path) }
    }

    /// 아이콘을 길게 눌러 흔들림 모드 시작
    func enterEditing() {
        guard !editing else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        editingFromDrag = false
        withAnimation(.easeOut(duration: 0.15)) { editing = true }
    }

    private func beginDragEditing() {
        if !editing { editingFromDrag = true }
        editing = true
    }

    private func endDragEditing() {
        if editingFromDrag && !Config.dragKeepsEditing {
            editingFromDrag = false
            withAnimation(.easeOut(duration: 0.2)) { editing = false }
        }
    }

    func launchSelection() {
        guard searchSelection < searchResults.count else { return }
        launch(searchResults[searchSelection].path)
    }

    func openFolder(_ id: UUID) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { openFolderID = id }
    }

    func closeFolder() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { openFolderID = nil }
        focusToken += 1
    }

    func backgroundClicked() {
        if editing {
            withAnimation { editing = false }
        } else {
            onDismiss?()
        }
    }

    /// reloadNow가 false면 앱 목록 다시 읽기(폴더 훑기·아이콘 캐시 비우기)는 부르는 쪽이 나중에 함
    func prepareForShow(reloadNow: Bool = true) {
        query = ""
        selectedCategory = nil
        openFolderID = nil
        editing = false
        draggingID = nil
        folderDragPath = nil
        scrollOffset = 0
        if reloadNow { reload() }
        focusToken += 1
    }

    /// Esc. 처리했으면 true, 창을 닫아야 하면 false
    func handleEscape() -> Bool {
        if draggingID != nil || folderDragPath != nil { return true }
        if openFolderID != nil { closeFolder(); return true }
        if editing { withAnimation { editing = false }; return true }
        if !query.isEmpty { query = ""; return true }
        if selectedCategory != nil { selectedCategory = nil; return true }
        return false
    }

    /// 방향키. 처리했으면 true
    func arrow(dx: Int, dy: Int) -> Bool {
        if openFolderID != nil { return false }
        if isSearching {
            guard !searchResults.isEmpty else { return true }
            let next = searchSelection + dx + dy * metrics.cols
            searchSelection = min(max(0, next), searchResults.count - 1)
            if metrics.vertical {
                scrollToShow(index: searchSelection)
                return true
            }
            let page = searchSelection / metrics.perPage
            if page != currentPage { goToPage(page) }
            return true
        }
        if metrics.vertical {
            // 세로 스크롤: 위아래 방향키로 한 줄씩
            if dy != 0 { scrollTo(scrollOffset - CGFloat(dy) * metrics.cellH); return true }
            return false
        }
        if dx != 0 { goToPage(currentPage + dx); return true }
        return false
    }

    // MARK: 세로 스크롤

    /// 지금 목록(검색 결과 또는 배치)에서 내릴 수 있는 최대 양
    private var maxScroll: CGFloat {
        metrics.maxScroll(count: isFiltering ? searchResults.count : layout.count)
    }

    /// 스크롤 위치를 허용 범위(0 ~ -maxScroll)로 맞춤
    func clampedScroll(_ value: CGFloat) -> CGFloat {
        min(0, max(-maxScroll, value))
    }

    /// 범위를 벗어난 만큼은 저항을 줘서 늘어나듯 움직임 (트랙패드·끌기)
    private func rubberBanded(_ value: CGFloat) -> CGFloat {
        let c = clampedScroll(value)
        return c + (value - c) * 0.3
    }

    func scrollTo(_ value: CGFloat, animated: Bool = true) {
        let target = clampedScroll(value)
        if animated {
            animateShift(ShiftSpring(response: 0.35, damping: 0.9)) { scrollOffset = target }
        } else {
            scrollOffset = target
        }
    }

    /// 끝에서 튕김: 끝 자리로 스프링을 걸되, 바깥쪽 속도(velocity, 스크롤 값 기준 pt/초)를 줘서
    /// 살짝 넘어갔다가 돌아옴. velocity가 nil이면 지금 움직이던 속도를 그대로 씀 (관성으로 닿았을 때)
    private func bounceAtEdge(velocity: CGFloat? = nil) {
        var spring = ShiftSpring.bounce
        spring.maxSpeed = 2200
        if let velocity {
            spring.velocity = metrics.vertical ? CGVector(dx: 0, dy: velocity) : CGVector(dx: velocity, dy: 0)
        }
        bouncedAt = Date()
        animateShift(spring) {
            scrollOffset = metrics.vertical ? clampedScroll(scrollOffset) : 0
        }
    }

    /// 끝(edge)에서 overscroll만큼 넘겼을 때 보여 줄 위치. 넘길수록 점점 덜 늘어남 (macOS 스크롤 뷰와 같은 곡선)
    private func elasticOffset(edge: CGFloat, overscroll: CGFloat) -> CGFloat {
        let d = metrics.cellH * 1.2
        let s = (1 - 1 / (abs(overscroll) * 0.55 / d + 1)) * d
        return edge + (overscroll < 0 ? -s : s)
    }

    /// 부드러운 휠 스크롤(제스처 단계 없음): 끝에서 더 굴리면 저항을 주며 늘어나고, 굴리기를 멈추면 되돌아옴
    private func smoothWheel(_ dy: CGFloat) {
        let next = scrollOffset + dy
        if wheelOverscroll == 0 && next == clampedScroll(next) {
            scrollOffset = next
            return
        }
        let edge = wheelOverscroll == 0 ? clampedScroll(next) : clampedScroll(scrollOffset)
        let over = wheelOverscroll == 0 ? next - edge : wheelOverscroll + dy
        wheelReleaseWork?.cancel()
        if over == 0 || clampedScroll(edge + over) != edge {
            // 반대로 굴려 범위 안으로 돌아옴
            wheelOverscroll = 0
            scrollOffset = clampedScroll(edge + over)
            return
        }
        wheelOverscroll = over
        scrollOffset = elasticOffset(edge: edge, overscroll: over)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wheelOverscroll = 0
            self.bouncedAt = Date()
            self.animateShift(ShiftSpring(response: 0.4, damping: 0.8)) {
                self.scrollOffset = self.clampedScroll(self.scrollOffset)
            }
        }
        wheelReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    /// index 칸이 보이도록 필요한 만큼만 스크롤
    private func scrollToShow(index: Int) {
        let m = metrics
        let rowTop = m.gridRect.minY + CGFloat(index / m.cols) * m.cellH
        let visibleTop = m.scrollClip.minY + 6
        let visibleBottom = m.scrollClip.maxY
        if rowTop + scrollOffset < visibleTop {
            scrollTo(visibleTop - rowTop)
        } else if rowTop + m.cellH + scrollOffset > visibleBottom {
            scrollTo(visibleBottom - rowTop - m.cellH)
        }
    }

    /// 세로 스크롤 표시줄: (보이는 비율, 위치 0~1). 내릴 게 없으면 nil
    func scrollIndicator(offset: CGFloat) -> (fraction: CGFloat, position: CGFloat)? {
        guard metrics.vertical else { return nil }
        let maxS = maxScroll
        guard maxS > 1 else { return nil }
        let visible = metrics.scrollClip.height
        return (visible / (visible + maxS), min(1, max(0, -offset / maxS)))
    }

    // MARK: 페이지

    func goToPage(_ page: Int) {
        if metrics.vertical { currentPage = 0; return }
        let maxPage = draggingID != nil ? pageCount : pageCount - 1
        let target = min(max(0, page), maxPage)
        animateShift(ShiftSpring(response: 0.38, damping: 0.86)) {
            currentPage = target
            scrollOffset = 0
        }
    }

    // MARK: 마우스로 빈 곳을 끌어서 페이지 넘기기

    func mouseSwipeChanged(_ translation: CGSize) {
        guard openFolderID == nil, draggingID == nil else { return }
        if metrics.vertical {
            if swipeStartOffset == nil { swipeStartOffset = scrollOffset }
            scrollOffset = rubberBanded((swipeStartOffset ?? 0) + translation.height)
            return
        }
        let translation = translation.width
        let atStart = currentPage == 0 && translation > 0
        let atEnd = currentPage >= pageCount - 1 && translation < 0
        scrollOffset = (atStart || atEnd) ? translation * 0.3 : translation
    }

    func mouseSwipeEnded(_ translation: CGSize, predicted: CGSize) {
        guard openFolderID == nil, draggingID == nil else { return }
        if metrics.vertical {
            // 놓은 뒤에도 관성만큼 조금 더 미끄러짐
            let start = swipeStartOffset ?? scrollOffset
            swipeStartOffset = nil
            let target = start + translation.height + (predicted.height - translation.height) * 0.6
            if target != clampedScroll(target) {
                bounceAtEdge()
            } else {
                scrollTo(target)
            }
            return
        }
        let translation = translation.width, predicted = predicted.width
        let threshold = metrics.size.width * 0.12
        // 짧게 휙 넘긴 경우도 인정 (관성 예측값 사용)
        let decisive = abs(predicted) > abs(translation) * 1.5 ? predicted : translation
        if decisive < -threshold {
            goToPage(currentPage + 1)
        } else if decisive > threshold {
            goToPage(currentPage - 1)
        } else {
            goToPage(currentPage)
        }
    }

    // MARK: 목록에서 숨기기 (파일은 그대로 둠)

    private let hiddenKey = "hiddenApps"

    var hiddenAppPaths: Set<String> {
        Set((UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []).map {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
        })
    }

    func hideFromList(_ path: String) {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        var set = hiddenAppPaths
        set.insert(resolved)
        UserDefaults.standard.set(Array(set), forKey: hiddenKey)
        removeFromLayout(resolved)
    }

    func showAllHiddenApps() {
        UserDefaults.standard.removeObject(forKey: hiddenKey)
        reload()
    }

    // MARK: 앱 삭제 (휴지통으로 이동)

    func isDeletable(_ path: String) -> Bool { apps[path]?.deletable ?? false }

    func requestDelete(_ path: String) {
        guard let app = apps[path], app.deletable else { return }
        let url = URL(fileURLWithPath: path)

        let confirm = NSAlert()
        confirm.messageText = "‘\(app.name)’을(를) 삭제하겠습니까?"
        confirm.informativeText = "앱이 휴지통으로 이동됩니다."
        confirm.icon = icon(for: path)
        confirm.addButton(withTitle: "삭제")
        confirm.addButton(withTitle: "취소")
        confirm.buttons[0].hasDestructiveAction = true
        guard confirm.runModalAboveLauncher() == .alertFirstButtonReturn else { return }

        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().path == path
        }
        Task { [weak self] in
            guard let self else { return }
            if !running.isEmpty {
                let ask = NSAlert()
                ask.messageText = "‘\(app.name)’이(가) 실행 중입니다."
                ask.informativeText = "앱을 종료한 뒤 삭제할까요?"
                ask.addButton(withTitle: "종료 후 삭제")
                ask.addButton(withTitle: "취소")
                guard ask.runModalAboveLauncher() == .alertFirstButtonReturn else { return }
                running.forEach { $0.terminate() }
                for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if running.contains(where: { !$0.isTerminated }) {
                    self.showDeleteError(app.name, reason: "앱이 종료되지 않았어요. 직접 종료한 뒤 다시 시도해 주세요.")
                    return
                }
            }
            if self.moveToTrash(url) {
                self.onAppTrashed?()
                self.removeFromLayout(path)
            } else {
                self.showDeleteError(app.name, reason: "권한이 없거나 시스템이 보호하는 앱일 수 있어요.")
            }
        }
    }

    private func moveToTrash(_ url: URL) -> Bool {
        // 1) 일반 권한으로 시도
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil { return true }
        // 2) 관리자 권한이 필요한 앱(App Store 앱 등)은 Finder에게 맡깁니다 — Finder가 암호를 물어봐요
        let escaped = url.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "tell application \"Finder\" to delete (POSIX file \"\(escaped)\" as alias)"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        return !FileManager.default.fileExists(atPath: url.path)
    }

    private func removeFromLayout(_ path: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            var newLayout: [LaunchItem] = []
            for item in layout {
                switch item {
                case .app(let p):
                    if p != path { newLayout.append(item) }
                case .folder(var f):
                    f.apps.removeAll { $0 == path }
                    if f.apps.count >= 2 {
                        newLayout.append(.folder(f))
                    } else if let only = f.apps.first {
                        newLayout.append(.app(only))
                        if openFolderID == f.id { openFolderID = nil }
                    }
                }
            }
            layout = newLayout
        }
        iconCache[path] = nil
        saveLayout()
        reload()
    }

    private func showDeleteError(_ name: String, reason: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "‘\(name)’을(를) 삭제할 수 없습니다."
        alert.informativeText = reason
        alert.runModalAboveLauncher()
    }

    func handleScroll(_ event: NSEvent) {
        guard openFolderID == nil, shown else { return }
        if metrics.vertical { handleVerticalScroll(event); return }
        if event.momentumPhase != [] { return }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy

        if event.hasPreciseScrollingDeltas && event.phase != [] {
            // 트랙패드: 손가락을 따라 움직이다가 놓으면 페이지에 맞춤
            if event.phase.contains(.began) || event.phase.contains(.changed) {
                let atStart = currentPage == 0 && scrollOffset + delta > 0
                let atEnd = currentPage >= pageCount - 1 && scrollOffset + delta < 0
                scrollOffset += (atStart || atEnd) ? delta * 0.3 : delta
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                let threshold = metrics.size.width * 0.1
                if scrollOffset < -threshold {
                    goToPage(currentPage + 1)
                } else if scrollOffset > threshold {
                    goToPage(currentPage - 1)
                } else {
                    goToPage(currentPage)
                }
            }
        } else {
            // 마우스 휠: 한 번에 한 페이지
            guard abs(delta) > 0.5, Date().timeIntervalSince(lastWheelFlip) > 0.35 else { return }
            lastWheelFlip = Date()
            let next = currentPage + (delta < 0 ? 1 : -1)
            if next < 0 || next > pageCount - 1 {
                bounceAtEdge(velocity: delta < 0 ? -900 : 900)
            } else {
                goToPage(next)
            }
        }
    }

    /// 세로 스크롤: 트랙패드는 손가락·관성을 그대로 따라가고, 마우스 휠은 한 칸에 반 줄씩
    private func handleVerticalScroll(_ event: NSEvent) {
        guard draggingID == nil else { return }
        let dy = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas && event.phase == [] && event.momentumPhase == [] {
            // 제스처 단계가 없는 정밀 스크롤 (Logi Options+ 등의 부드러운 휠 스크롤): 값만큼 바로 이동,
            // 끝에서 더 굴리면 늘어났다가 되돌아옴
            smoothWheel(dy)
        } else if event.hasPreciseScrollingDeltas {
            if event.momentumPhase != [] {
                // 이번 제스처에서 이미 튕겼으면 남은 관성은 버림
                if gestureBounced { return }
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    scrollTo(scrollOffset)
                    return
                }
                let next = scrollOffset + dy
                if next != clampedScroll(next) {
                    // 관성으로 끝에 닿음: 지금 속도를 이어받아 살짝 넘어갔다가 돌아옴
                    scrollOffset = clampedScroll(next)
                    gestureBounced = true
                    bounceAtEdge()
                } else {
                    scrollOffset = next
                }
                return
            }
            if event.phase.contains(.began) { gestureBounced = false }
            if event.phase.contains(.began) || event.phase.contains(.changed) {
                let raw = clampedScroll(scrollOffset) + (scrollOffset - clampedScroll(scrollOffset)) / 0.3
                scrollOffset = rubberBanded(raw + dy)
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                // 범위 밖으로 늘어났으면 되돌아감. 이어지는 관성은 버려서 되돌아가는 움직임이 끊기지 않게 함
                if scrollOffset != clampedScroll(scrollOffset) {
                    gestureBounced = true
                    bouncedAt = Date()
                    scrollTo(scrollOffset)
                }
            }
        } else {
            guard abs(dy) > 0.01 else { return }
            let next = scrollOffset + dy * metrics.cellH * 0.5
            if next != clampedScroll(next) {
                // 마우스 휠로 끝을 넘김: 이미 끝이면 그 방향으로 살짝 튕기고, 아니면 끝까지 가며 살짝 넘어갔다 돌아옴
                guard !bouncing else { return }
                let atEdge = abs(scrollOffset - clampedScroll(next)) < 1
                bounceAtEdge(velocity: atEdge ? (dy > 0 ? 1000 : -1000) : nil)
            } else {
                scrollTo(next)
            }
        }
    }

    // MARK: 메인 격자 드래그

    func dragChanged(id: String, location: CGPoint, start: CGPoint) {
        if draggingID == nil {
            guard let idx = layout.firstIndex(where: { $0.id == id }) else { return }
            let c = metrics.center(index: idx, currentPage: currentPage, offset: scrollOffset)
            grabOffset = CGSize(width: start.x - c.x, height: start.y - c.y)
            dragLocation = c
            withAnimation(.easeOut(duration: 0.15)) {
                draggingID = id
                beginDragEditing()
            }
        }
        lastCursor = location
        dragLocation = CGPoint(x: location.x - grabOffset.width, y: location.y - grabOffset.height)
        updateDragTarget()
    }

    private func updateDragTarget() {
        guard let id = draggingID, let from = layout.firstIndex(where: { $0.id == id }) else { return }
        let m = metrics

        // 화면 가장자리에 머물면 페이지 넘김 (세로 스크롤은 위아래 가장자리에서 스크롤)
        let edge: CGFloat = 40
        let dir: Int
        if m.vertical {
            let clip = m.scrollClip
            if lastCursor.y < clip.minY + edge { dir = -1 } else if lastCursor.y > clip.maxY - edge { dir = 1 } else { dir = 0 }
        } else if lastCursor.x < edge { dir = -1 } else if lastCursor.x > m.size.width - edge { dir = 1 } else { dir = 0 }
        if dir != edgeDirection {
            edgeDirection = dir
            edgeTask?.cancel()
            edgeTask = nil
            if dir != 0 {
                let vertical = m.vertical
                edgeTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: vertical ? 250_000_000 : 650_000_000)
                        guard !Task.isCancelled, let self else { return }
                        if vertical {
                            self.scrollTo(self.scrollOffset - CGFloat(dir) * self.metrics.cellH * 0.5)
                        } else {
                            self.goToPage(self.currentPage + dir)
                        }
                        self.updateDragTarget()
                    }
                }
            }
        }
        // 페이지 방식은 넘기는 동안 자리를 바꾸지 않음. 세로 스크롤은 스크롤되는 동안에도
        // 손가락 아래 칸으로 계속 옮겨, 놓은 자리에 그대로 들어가게 함 (폴더 만들기만 막음)
        if dir != 0 { clearMerge(); if !m.vertical { cancelReorder(); return } }

        let probe = CGPoint(x: dragLocation.x, y: dragLocation.y - labelOffset)
        guard let slot = m.slot(at: probe, offset: scrollOffset), !layout.isEmpty else {
            clearMerge(); cancelReorder(); return
        }
        let target = min(m.vertical ? slot : currentPage * m.perPage + slot, layout.count - 1)
        guard target != from else { clearMerge(); cancelReorder(); return }

        // 아이콘 한가운데 위 → 폴더 만들기 후보
        let tc = m.center(index: target, currentPage: currentPage, offset: m.vertical ? scrollOffset : 0)
        let dist = hypot(probe.x - tc.x, probe.y - (tc.y - labelOffset))
        var draggingApp = false
        if case .app = layout[from] { draggingApp = true }
        if draggingApp && dir == 0 && dist < m.iconSize * 0.42 && (m.vertical || target / m.perPage == currentPage) {
            cancelReorder()
            let tid = layout[target].id
            if mergeCandidateID != tid {
                clearMerge()
                mergeCandidateID = tid
                mergeTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled, let self, self.mergeCandidateID == tid else { return }
                    withAnimation(.easeOut(duration: 0.15)) { self.mergeTargetID = tid }
                }
            }
            return
        }

        // 아이콘 사이 → 그 칸에 잠깐 머물면 자리 바꾸기
        clearMerge()
        guard reorderTarget != target else { return }
        reorderTarget = target
        reorderTask?.cancel()
        reorderTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.reorderDelay)
            guard !Task.isCancelled, let self, self.reorderTarget == target else { return }
            self.applyReorder()
        }
    }

    /// 기다리던 자리 바꾸기를 지금 적용
    private func applyReorder() {
        reorderTask?.cancel()
        reorderTask = nil
        defer { reorderTarget = nil }
        guard let id = draggingID, let target = reorderTarget,
              let from = layout.firstIndex(where: { $0.id == id }),
              target != from, target < layout.count else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            layout.move(fromOffsets: IndexSet(integer: from), toOffset: target > from ? target + 1 : target)
        }
    }

    private func cancelReorder() {
        reorderTask?.cancel()
        reorderTask = nil
        reorderTarget = nil
    }

    private func clearMerge() {
        mergeTask?.cancel()
        mergeTask = nil
        mergeCandidateID = nil
        if mergeTargetID != nil {
            withAnimation(.easeOut(duration: 0.15)) { mergeTargetID = nil }
        }
    }

    func dragEnded() {
        edgeTask?.cancel()
        edgeTask = nil
        edgeDirection = 0
        mergeTask?.cancel()
        mergeTask = nil
        if let id = draggingID, let target = mergeTargetID {
            cancelReorder()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { merge(id, into: target) }
        } else if reorderTarget != nil {
            // 머무를 시간이 차기 전에 놓아도 놓은 칸으로 들어가게
            applyReorder()
        }
        mergeTargetID = nil
        mergeCandidateID = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { draggingID = nil }
        endDragEditing()
        if currentPage > pageCount - 1 { goToPage(pageCount - 1) }
        if metrics.vertical { scrollTo(scrollOffset) }
        saveLayout()
    }

    private func merge(_ dragID: String, into targetID: String) {
        guard let from = layout.firstIndex(where: { $0.id == dragID }),
              case .app(let path) = layout[from],
              let ti = layout.firstIndex(where: { $0.id == targetID }), ti != from else { return }
        switch layout[ti] {
        case .folder(var folder):
            folder.apps.append(path)
            layout[ti] = .folder(folder)
        case .app(let other):
            let name = categoryName(forAppAt: other) ?? categoryName(forAppAt: path) ?? "폴더"
            layout[ti] = .folder(Folder(name: name, apps: [other, path]))
        }
        layout.remove(at: from)
    }

    // MARK: 폴더 안 드래그

    func folderDragChanged(folderID: UUID, path: String, location: CGPoint, start: CGPoint) {
        guard var f = folder(folderID) else { return }
        let g = FolderGeometry(count: f.apps.count, metrics: metrics)
        if folderDragPath == nil {
            guard let idx = f.apps.firstIndex(of: path) else { return }
            let c = g.center(idx)
            grabOffset = CGSize(width: start.x - c.x, height: start.y - c.y)
            dragLocation = c
            withAnimation(.easeOut(duration: 0.15)) {
                folderDragPath = path
                beginDragEditing()
            }
        }
        dragLocation = CGPoint(x: location.x - grabOffset.width, y: location.y - grabOffset.height)

        let outside = !g.rect.insetBy(dx: -8, dy: -8).contains(location)
        if outside != folderDragOutside {
            withAnimation(.easeOut(duration: 0.15)) { folderDragOutside = outside }
        }
        let probe = CGPoint(x: dragLocation.x, y: dragLocation.y - labelOffset)
        guard !outside, let slot = g.slot(at: probe), let from = f.apps.firstIndex(of: path) else { return }
        let target = min(slot, f.apps.count - 1)
        guard target != from else { return }
        f.apps.move(fromOffsets: IndexSet(integer: from), toOffset: target > from ? target + 1 : target)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { replaceFolder(f) }
    }

    func folderDragEnded(folderID: UUID) {
        guard let path = folderDragPath else { return }
        let takeOut = folderDragOutside
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            folderDragPath = nil
            folderDragOutside = false
        }
        endDragEditing()
        if takeOut {
            removeFromFolder(path, folderID: folderID)
            closeFolder()
        }
        saveLayout()
    }

    // MARK: 폴더 편집

    private func replaceFolder(_ folder: Folder) {
        let key = "folder:" + folder.id.uuidString
        guard let i = layout.firstIndex(where: { $0.id == key }) else { return }
        layout[i] = .folder(folder)
    }

    func createFolder(with path: String) {
        guard let i = layout.firstIndex(of: .app(path)) else { return }
        let name = categoryName(forAppAt: path) ?? "새 폴더"
        let folder = Folder(name: name, apps: [path])
        layout[i] = .folder(folder)
        saveLayout()
        openFolder(folder.id)
    }

    func addToFolder(_ path: String, folderID: UUID) {
        guard var f = folder(folderID) else { return }
        layout.removeAll { $0 == .app(path) }
        f.apps.append(path)
        replaceFolder(f)
        saveLayout()
    }

    func removeFromFolder(_ path: String, folderID: UUID) {
        let key = "folder:" + folderID.uuidString
        guard let i = layout.firstIndex(where: { $0.id == key }),
              case .folder(var folder) = layout[i] else { return }
        folder.apps.removeAll { $0 == path }
        var replacement: [LaunchItem] = []
        if folder.apps.count >= 2 {
            replacement.append(.folder(folder))
        } else {
            // Launchpad처럼 앱이 하나만 남으면 폴더를 없앱니다
            replacement.append(contentsOf: folder.apps.map { LaunchItem.app($0) })
            if openFolderID == folderID { openFolderID = nil }
        }
        replacement.append(.app(path))
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            layout.replaceSubrange(i...i, with: replacement)
        }
        saveLayout()
    }

    func ungroup(_ id: UUID) {
        let key = "folder:" + id.uuidString
        guard let i = layout.firstIndex(where: { $0.id == key }),
              case .folder(let folder) = layout[i] else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            layout.replaceSubrange(i...i, with: folder.apps.map { LaunchItem.app($0) })
        }
        if openFolderID == id { openFolderID = nil }
        saveLayout()
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var f = folder(id), f.name != trimmed else { return }
        f.name = trimmed
        replaceFolder(f)
        saveLayout()
    }

    func sortByName() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            layout.sort { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
        }
        saveLayout()
    }

    func resetLayout() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            layout = defaultLayout()
            currentPage = 0
        }
        openFolderID = nil
        saveLayout()
    }
}
