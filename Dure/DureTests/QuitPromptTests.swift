import Testing
@testable import Dure

struct QuitPromptTests {
    @Test func 실행_중인_페인이_없으면_묻지_않는다() { #expect(QuitPrompt.message(panes: 0, workspaces: 0) == nil) }
    @Test func 페인과_워크스페이스_수를_적는다() { #expect(QuitPrompt.message(panes: 3, workspaces: 2) == "실행 중인 페인 3개(워크스페이스 2개)가 종료됩니다") }
}
