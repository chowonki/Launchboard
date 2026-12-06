//
//  LegacyMigration.swift
//  Launchboard
//

import Foundation

/// 예전 이름(Launchboard, 번들 ID local.launchboard)으로 쓰던 설정·배치를 처음 실행할 때 한 번 가져옴.
/// 이미 있는 값은 덮어쓰지 않아요.
enum LegacyMigration {
    static let oldBundleID = "local.launchboard"
    private static let doneKey = "migratedFromLaunchboard"

    static func migrateIfNeeded() {
        let defaults = UserDefaults.standard
        guard Bundle.main.bundleIdentifier != oldBundleID,
              !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let old = defaults.persistentDomain(forName: oldBundleID) else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }
}
