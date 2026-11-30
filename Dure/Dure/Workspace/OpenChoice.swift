import Foundation

/// D-53 — 다른 워크스페이스를 고르면 어디서 열지 정한다(인텔리제이의 "This Window / New Window").
/// 창 하나 = 워크스페이스 하나(D-52)라 "이 창에서" 열면 지금 워크스페이스는 닫힌다.
nonisolated enum OpenChoice {
    enum Route: Equatable {
        /// 이미 다른 창에 떠 있다 — 묻지 않고 그 창을 앞으로.
        case bringForward
        /// 고른 창이 없다(창이 하나도 없을 때의 메뉴 등) — 묻지 않고 새 창.
        case newWindow
        /// 이 창에서 / 새 창에서 를 묻는다.
        case ask
    }

    static func route(targetOpen: Bool, hasHost: Bool) -> Route {
        if targetOpen { return .bringForward }
        return hasHost ? .ask : .newWindow
    }

    static func question(name: String) -> String {
        "‘\(name)’ 워크스페이스를 어디서 열까요?"
    }

    /// 이 창에서 열면 무엇이 닫히는지. 실행 중인 페인이 있으면 그 수를 함께 적는다(확인을 한 번 더 받지 않는다).
    static func detail(currentName: String, runningPanes: Int) -> String {
        guard runningPanes > 0 else { return "이 창에서 열면 ‘\(currentName)’ 워크스페이스는 닫힙니다." }
        return "이 창에서 열면 ‘\(currentName)’ 워크스페이스는 닫히고 실행 중인 페인 \(runningPanes)개가 종료됩니다."
    }
}
