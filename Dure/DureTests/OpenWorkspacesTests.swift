import Foundation
import Testing
@testable import Dure

/// 이슈 #67 — 앱을 다시 켜면 열려 있던 워크스페이스 창을 전부 되살린다(#38 의 마지막 하나를 대체).
/// `DureStore` 는 실제 DB 에 묶여 있어 테스트 호스트에서 못 띄운다(#29). 그래서 고르기 · 저장 판단만 여기서 고정한다.
struct OpenWorkspacesTests {
    @Test func 저장한_순서대로_열고_마지막_키_창을_맨_뒤에() {
        #expect(OpenWorkspaces.restore(saved: ["w1", "w2", "w3"], lastKey: "w1", legacy: nil, available: ["w1", "w2", "w3"]) == ["w2", "w3", "w1"])
    }
    @Test func 지운_워크스페이스는_건너뛰고_다_지워졌으면_첫_번째() {
        #expect(OpenWorkspaces.restore(saved: ["gone", "w2"], lastKey: "gone", legacy: nil, available: ["w1", "w2"]) == ["w2"])
        #expect(OpenWorkspaces.restore(saved: ["gone"], lastKey: nil, legacy: nil, available: ["w1", "w2"]) == ["w1"])
    }
    @Test func 새_목록이_없으면_옛_마지막_워크스페이스_하나() {
        #expect(OpenWorkspaces.restore(saved: nil, lastKey: nil, legacy: "w2", available: ["w1", "w2"]) == ["w2"])
    }
    @Test func 옛_값이_지워졌거나_처음_실행이면_첫_번째() {
        #expect(OpenWorkspaces.restore(saved: nil, lastKey: nil, legacy: "gone", available: ["w1", "w2"]) == ["w1"])
        #expect(OpenWorkspaces.restore(saved: nil, lastKey: nil, legacy: nil, available: ["w1", "w2"]) == ["w1"])
    }
    @Test func 빈_목록을_저장했으면_첫_번째_하나() {
        #expect(OpenWorkspaces.restore(saved: [], lastKey: nil, legacy: "w2", available: ["w1", "w2"]) == ["w1"])
    }
    @Test func 워크스페이스가_없으면_아무것도_안_연다() {
        #expect(OpenWorkspaces.restore(saved: ["w1"], lastKey: nil, legacy: nil, available: []) == [])
        #expect(OpenWorkspaces.restore(saved: nil, lastKey: nil, legacy: "w1", available: []) == [])
    }
    @Test func 저장_목록의_중복은_하나로() {
        #expect(OpenWorkspaces.restore(saved: ["w1", "w2", "w1"], lastKey: nil, legacy: nil, available: ["w1", "w2"]) == ["w1", "w2"])
    }
    @Test func 사람이_닫으면_목록에서_뺀다() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w2"); l.closedByPerson("w1")
        #expect(l.ids == ["w2"])
    }
    @Test func 종료_중에_닫힌_창은_목록에서_빼지_않는다() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w2"); l.beginTerminating()
        l.closedByPerson("w1"); l.closedByPerson("w2")
        #expect(l.ids == ["w1", "w2"])
    }
    @Test func 같은_워크스페이스를_두_번_열어도_하나() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w1"); #expect(l.ids == ["w1"])
    }
    @Test func 지운_워크스페이스는_종료_중에도_목록과_키_창에서_뺀다() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w2"); l.becameKey("w2"); l.beginTerminating()
        l.workspaceDeleted("w2")
        #expect(l.ids == ["w1"] && l.lastKey == nil)
    }
    @Test func 저장하고_다시_읽는다() {
        let s = MemorySettings(); var l = OpenWorkspaceList(); l.opened("w1"); l.becameKey("w1"); l.save(to: s)
        let r = OpenWorkspaces.load(from: s); #expect(r.list == ["w1"] && r.lastKey == "w1")
    }
    @Test func 아무것도_저장하지_않았으면_모두_nil() {
        let r = OpenWorkspaces.load(from: MemorySettings())
        #expect(r.list == nil && r.lastKey == nil && r.legacy == nil)
    }
    @Test func 옛_키는_읽기만_한다() {
        let s = MemorySettings(); s.set("w2", forKey: OpenWorkspaces.legacyKey)
        var l = OpenWorkspaceList(); l.opened("w1"); l.save(to: s)
        #expect(OpenWorkspaces.load(from: s).legacy == "w2")
        #expect(s.object(forKey: OpenWorkspaces.legacyKey) as? String == "w2")
    }
    // MARK: - 이 창에서 열기 (D-53)

    @Test func 이_창에서_열면_그_자리를_새_워크스페이스가_잇는다() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w2"); l.becameKey("w1")
        l.replaced("w1", with: "w3")
        #expect(l.ids == ["w3", "w2"])
        #expect(l.lastKey == "w3")
    }
    @Test func 키_창이_아니던_창을_바꾸면_키_창은_그대로() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w2"); l.becameKey("w2")
        l.replaced("w1", with: "w3")
        #expect(l.ids == ["w3", "w2"] && l.lastKey == "w2")
    }
    @Test func 바꿀_워크스페이스가_이미_목록에_있으면_옛것만_뺀다() {
        var l = OpenWorkspaceList(); l.opened("w1"); l.opened("w2")
        l.replaced("w1", with: "w2")
        #expect(l.ids == ["w2"])
    }
    @Test func 목록에_없던_창을_바꾸면_뒤에_넣는다() {
        var l = OpenWorkspaceList(); l.opened("w1")
        l.replaced("gone", with: "w3")
        #expect(l.ids == ["w1", "w3"])
    }

    @Test func 떠_있는_워크스페이스는_묻지_않고_앞으로() {
        #expect(OpenChoice.route(targetOpen: true, hasHost: true) == .bringForward)
        #expect(OpenChoice.route(targetOpen: true, hasHost: false) == .bringForward)
    }
    @Test func 고른_창이_없으면_묻지_않고_새_창() {
        #expect(OpenChoice.route(targetOpen: false, hasHost: false) == .newWindow)
    }
    @Test func 창에서_고르면_어디서_열지_묻는다() {
        #expect(OpenChoice.route(targetOpen: false, hasHost: true) == .ask)
    }
    @Test func 묻는_문구() {
        #expect(OpenChoice.question(name: "부키") == "‘부키’ 워크스페이스를 어디서 열까요?")
        #expect(OpenChoice.detail(currentName: "두레", runningPanes: 0)
                == "이 창에서 열면 ‘두레’ 워크스페이스는 닫힙니다.")
        #expect(OpenChoice.detail(currentName: "두레", runningPanes: 3)
                == "이 창에서 열면 ‘두레’ 워크스페이스는 닫히고 실행 중인 페인 3개가 종료됩니다.")
    }

    @Test func Dock_다시_열기는_마지막_키_창_지워졌으면_첫_번째() {
        #expect(OpenWorkspaces.reopenTarget(lastKey: "w2", available: ["w1", "w2"]) == "w2")
        #expect(OpenWorkspaces.reopenTarget(lastKey: "gone", available: ["w1"]) == "w1")
        #expect(OpenWorkspaces.reopenTarget(lastKey: nil, available: []) == nil)
    }
}
