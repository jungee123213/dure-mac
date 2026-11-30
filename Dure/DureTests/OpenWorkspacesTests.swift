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
    @Test func Dock_다시_열기는_마지막_키_창_지워졌으면_첫_번째() {
        #expect(OpenWorkspaces.reopenTarget(lastKey: "w2", available: ["w1", "w2"]) == "w2")
        #expect(OpenWorkspaces.reopenTarget(lastKey: "gone", available: ["w1"]) == "w1")
        #expect(OpenWorkspaces.reopenTarget(lastKey: nil, available: []) == nil)
    }
}
