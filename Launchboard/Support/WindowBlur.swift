//
//  WindowBlur.swift
//  Launchboard
//

import AppKit

/// 창 뒤 화면을 원하는 반경으로 흐리게 함.
/// 공개 API(NSVisualEffectView, Liquid Glass)는 블러 강도를 바꿀 수 없어서 윈도 서버 함수를 직접 호출해요.
/// 함수를 찾지 못하면 `isAvailable`이 false가 되고, 그때는 고정 강도의 기본 블러를 씁니다.
enum WindowBlur {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias SetRadiusFn = @convention(c) (Int32, UInt32, Int32) -> Int32

    private static let functions: (connection: ConnectionFn, setRadius: SetRadiusFn)? = {
        guard let handle = dlopen(nil, RTLD_NOW),
              let connection = dlsym(handle, "CGSMainConnectionID"),
              let setRadius = dlsym(handle, "CGSSetWindowBackgroundBlurRadius") else { return nil }
        return (unsafeBitCast(connection, to: ConnectionFn.self),
                unsafeBitCast(setRadius, to: SetRadiusFn.self))
    }()

    static var isAvailable: Bool { functions != nil }

    /// radius 0이면 블러 없음
    static func set(radius: Double, for window: NSWindow) {
        guard let f = functions, window.windowNumber > 0 else { return }
        _ = f.setRadius(f.connection(), UInt32(window.windowNumber), Int32(max(0, radius.rounded())))
    }
}
