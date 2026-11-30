import Foundation

/// 이슈 #67 — 열려 있던 워크스페이스 창을 기억해 앱을 다시 켜면 전부 되살린다(#38 의 마지막 하나를 대체).
/// 화면 상태라 DB 가 아니라 설정에 둔다. 페인은 기억하지 않는다 — 다시 켜면 전부 시작 안 한 상태다.
nonisolated enum OpenWorkspaces {
    /// 열린 순서.
    static let listKey = "openWorkspaceIDs"
    /// 마지막 키 창.
    static let lastKeyKey = "lastKeyWorkspaceID"
    /// #38 옛 키 — 읽기만 한다.
    static let legacyKey = "lastWorkspaceID"

    /// 기동 때 열 순서. 마지막 원소가 키 창이 된다.
    /// 지운 워크스페이스는 건너뛰고, 열 게 하나도 안 남으면(저장 없음 · 빈 목록 · 다 지워짐) 첫 번째 하나.
    /// 새 목록이 없을 때만(`saved == nil`) 옛 키를 쓴다.
    static func restore(saved: [String]?, lastKey: String?, legacy: String?, available: [String]) -> [String] {
        guard let first = available.first else { return [] }
        var list: [String] = []
        if let saved {
            for id in saved where available.contains(id) && !list.contains(id) { list.append(id) }
        } else if let legacy, available.contains(legacy) {
            list = [legacy]
        }
        if list.isEmpty { return [first] }
        if let lastKey, let i = list.firstIndex(of: lastKey) {
            list.append(list.remove(at: i))
        }
        return list
    }

    /// Dock 다시 열기 — 마지막 키 창이던 것, 지워졌으면 첫 번째, 없으면 nil.
    static func reopenTarget(lastKey: String?, available: [String]) -> String? {
        if let lastKey, available.contains(lastKey) { return lastKey }
        return available.first
    }

    static func load(from settings: SettingsStore) -> (list: [String]?, lastKey: String?, legacy: String?) {
        (settings.object(forKey: listKey) as? [String],
         settings.object(forKey: lastKeyKey) as? String,
         settings.object(forKey: legacyKey) as? String)
    }
}

/// 열린 목록을 고치는 판단. 창 관리자가 쥔다.
nonisolated struct OpenWorkspaceList: Equatable {
    private(set) var ids: [String] = []
    private(set) var lastKey: String?
    private(set) var terminating = false

    /// 없으면 뒤에 넣는다. 있으면 그대로.
    mutating func opened(_ id: String) {
        if !ids.contains(id) { ids.append(id) }
    }

    mutating func becameKey(_ id: String) { lastKey = id }

    /// D-53 — 한 창에서 다른 워크스페이스를 "이 창에서" 열었다. 새 것이 옛 것의 자리(되살릴 순서)를 잇고,
    /// 옛 것이 키 창이었으면 키 창도 잇는다. 새 것이 이미 목록에 있으면 옛 것만 뺀다.
    mutating func replaced(_ old: String, with new: String) {
        if ids.contains(new) {
            ids.removeAll { $0 == old }
        } else if let i = ids.firstIndex(of: old) {
            ids[i] = new
        } else {
            ids.append(new)
        }
        if lastKey == old { lastKey = new }
    }

    /// 종료 중에 창이 닫히는 건 사람이 닫은 게 아니다 — 목록을 지키려고 아무것도 안 한다.
    mutating func closedByPerson(_ id: String) {
        guard !terminating else { return }
        ids.removeAll { $0 == id }
    }

    mutating func beginTerminating() { terminating = true }

    /// 목록 · 키 창에서 뺀다. 종료 중이어도 지운 워크스페이스는 되살릴 수 없다.
    mutating func workspaceDeleted(_ id: String) {
        ids.removeAll { $0 == id }
        if lastKey == id { lastKey = nil }
    }

    func save(to settings: SettingsStore) {
        settings.set(ids, forKey: OpenWorkspaces.listKey)
        settings.set(lastKey, forKey: OpenWorkspaces.lastKeyKey)
    }
}
