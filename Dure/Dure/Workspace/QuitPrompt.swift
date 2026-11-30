import Foundation

/// 이슈 #67 · D-52 — ⌘Q 확인창 문구. 실행 중인 페인이 없으면 묻지 않는다.
nonisolated enum QuitPrompt {
    /// nil 이면 묻지 않는다.
    static func message(panes: Int, workspaces: Int) -> String? {
        guard panes > 0 else { return nil }
        return "실행 중인 페인 \(panes)개(워크스페이스 \(workspaces)개)가 종료됩니다"
    }
}
