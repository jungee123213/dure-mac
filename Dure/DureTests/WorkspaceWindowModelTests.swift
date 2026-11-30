import Foundation
import Testing
@testable import Dure

/// 이슈 #67 · 창 단위 `context.md` 편집 — 스토어에 있던 F2 · F3 · F6 동작을 창 상태로 고정한다.
/// 임시 폴더만 쓴다(실제 `~/.dure` 를 건드리지 않는다).
@MainActor
struct WorkspaceWindowModelTests {

    private func contextFile(_ id: String, _ root: URL) -> URL { WorkspaceFolder.contextURL(for: id, root: root) }

    @Test func 열면_폴더를_만들고_context_를_읽는다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let model = WorkspaceWindowModel(workspaceID: "w1", root: root)

        #expect(FileManager.default.fileExists(atPath: WorkspaceFolder.url(for: "w1", root: root).path))
        // 씨앗은 private 이라 디스크에 놓인 글과 같은지로 본다.
        #expect(!model.contextText.isEmpty)
        #expect(WorkspaceFolder.readContext("w1", root: root) == .text(model.contextText))
        #expect(!model.contextIsDirty)
        #expect(model.contextProblem == nil)
    }

    @Test func 저장하면_디스크에_쓰고_깨끗해진다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceWindowModel(workspaceID: "w1", root: root)

        model.contextText = "x"
        #expect(model.contextIsDirty)
        #expect(model.save() == true)

        #expect(WorkspaceFolder.readContext("w1", root: root) == .text("x"))
        #expect(!model.contextIsDirty)
    }

    @Test func 밖에서_고쳤으면_저장을_거부한다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceWindowModel(workspaceID: "w1", root: root)

        model.contextText = "내 편집"
        try Data("밖에서 고침".utf8).write(to: contextFile("w1", root))

        #expect(model.save() == false)
        #expect(model.contextProblem == .changedOutside)
        #expect(WorkspaceFolder.readContext("w1", root: root) == .text("밖에서 고침"))
    }

    @Test func 떠나기_전_저장이_충돌이면_옆_파일로_남긴다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceWindowModel(workspaceID: "w1", root: root)
        model.contextText = "내 편집"
        try Data("밖에서 고침".utf8).write(to: contextFile("w1", root))

        model.saveBeforeLeaving()

        let folder = WorkspaceFolder.url(for: "w1", root: root)
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("context.unsaved-") }
        #expect(copies.count == 1)
        let body = try String(contentsOf: folder.appendingPathComponent(copies[0]), encoding: .utf8)
        #expect(body == "내 편집")
        #expect(WorkspaceFolder.readContext("w1", root: root) == .text("밖에서 고침"))
    }

    @Test func 폴더가_지워졌으면_떠나기_전_저장은_아무것도_안_한다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceWindowModel(workspaceID: "w1", root: root)
        model.contextText = "내 편집"
        try FileManager.default.removeItem(at: WorkspaceFolder.url(for: "w1", root: root))

        model.saveBeforeLeaving()

        #expect(!FileManager.default.fileExists(atPath: WorkspaceFolder.url(for: "w1", root: root).path))
    }

    @Test func 두_창의_편집은_섞이지_않는다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let w1 = WorkspaceWindowModel(workspaceID: "w1", root: root)
        let w2 = WorkspaceWindowModel(workspaceID: "w2", root: root)

        w1.contextText = "첫째 글"
        w2.contextText = "둘째 글"
        #expect(w1.save())
        #expect(w2.save())

        #expect(WorkspaceFolder.readContext("w1", root: root) == .text("첫째 글"))
        #expect(WorkspaceFolder.readContext("w2", root: root) == .text("둘째 글"))
    }

    @Test func 편집_중이_아니면_앱_밖의_수정을_가져오고_편집_중이면_손대지_않는다() throws {
        let root = try WorkspaceFolderTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceWindowModel(workspaceID: "w1", root: root)

        try Data("밖 1".utf8).write(to: contextFile("w1", root))
        model.refreshIfUnedited()
        #expect(model.contextText == "밖 1")

        model.contextText = "편집"
        try Data("밖 2".utf8).write(to: contextFile("w1", root))
        model.refreshIfUnedited()
        #expect(model.contextText == "편집")

        model.reload()
        #expect(model.contextText == "밖 2")
        #expect(model.contextProblem == nil)
    }
}
