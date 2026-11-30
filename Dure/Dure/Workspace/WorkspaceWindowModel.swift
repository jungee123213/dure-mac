import Foundation
import Observation
import CoreGraphics

/// 이슈 #67 — 워크스페이스 창 하나의 상태. 예전에 `DureStore` 가 "선택된 워크스페이스" 하나를 위해 쥐던
/// `context.md` 편집 상태를 창마다 따로 갖는다. 두 창의 편집이 섞이지 않는다.
///
/// 폴더 접근은 전부 `root` 를 거친다 — 테스트가 실제 `~/.dure` 를 건드리지 않게 하려는 것이다.
@MainActor
@Observable
final class WorkspaceWindowModel {
    let workspaceID: String
    /// 터미널과 대시보드를 바꿔 쓴다 (설계문서 7절).
    var showingDashboard = false
    /// 이슈 #20 — 접히기 전 페인 높이(페인 키 → 높이).
    var paneHeights: [String: CGFloat] = [:]
    /// 이 창에 새 워크스페이스 이름 시트를 띄워 달라는 요청(#67 — 이름 메뉴의 `새 워크스페이스…` · ⌘N). 화면이 받아 시트를 띄우고 내린다.
    var newWorkspaceRequested = false
    /// `context.md` 의 내용. 대시보드가 편집한다.
    var contextText: String = ""

    /// 저장을 막은 이유. 대시보드가 띄운다.
    enum ContextProblem: Equatable {
        /// 읽어온 뒤 앱 밖(Finder 로 연 편집기 등)에서 바뀌었다 (F2).
        case changedOutside
        /// 파일은 있는데 읽지 못했다 (F6). 빈 글로 덮어쓰면 문서가 사라진다.
        case unreadable
    }
    private(set) var contextProblem: ContextProblem?

    /// 읽어온(또는 마지막으로 저장한) 시점의 글. 이것과 달라야 "편집됨" 이다.
    /// **관측 대상이다** — 대시보드의 "저장 안 됨" 표시가 이 값으로 바뀐다 (최종 리뷰 F3).
    private var contextAsLoaded: String = ""
    /// 편집을 시작할 때 디스크에서 읽은 결과. 저장할 때 디스크가 **이것과 같아야만** 쓴다 (F2).
    @ObservationIgnored private var contextBase: WorkspaceFolder.ContextRead = .missing
    @ObservationIgnored private let root: URL

    /// 저장 안 된 편집이 있는가.
    var contextIsDirty: Bool { contextText != contextAsLoaded }

    /// 폴더를 만들고 `context.md` 를 읽어온다.
    init(workspaceID: String, root: URL) {
        self.workspaceID = workspaceID
        self.root = root
        do { try WorkspaceFolder.ensure(workspaceID, root: root) }
        catch { NSLog("[Dure] 워크스페이스 폴더 준비 실패: \(error)") }
        // ensure 가 실패해도 읽는다. 안 읽으면 편집창이 엉뚱한 상태로 남는다.
        reload()
    }

    /// 디스크에서 다시 읽는다. **편집 중인 글은 버려진다** — 사람이 [다시 불러오기] 를
    /// 눌렀을 때와 편집이 없을 때만 부른다.
    func reload() {
        let read = WorkspaceFolder.readContext(workspaceID, root: root)
        contextBase = read
        switch read {
        case .text(let text):
            contextText = text
            contextProblem = nil
        case .missing:
            contextText = ""
            contextProblem = nil
        case .unreadable:
            // 빈 편집창을 보여주되 저장은 막는다. 빈 글로 덮어쓰면 문서가 사라진다 (F6).
            contextText = ""
            contextProblem = .unreadable
        }
        contextAsLoaded = contextText
    }

    /// 대시보드를 열 때 부른다. 편집이 없으면 앱 밖에서 고친 글을 가져온다 (F2).
    func refreshIfUnedited() {
        guard !contextIsDirty else { return }
        reload()
    }

    /// 저장했으면 true. 충돌이거나 못 읽은 파일이면 **쓰지 않고** false (F2 · F6).
    @discardableResult
    func save() -> Bool {
        guard contextProblem == nil else { return false }
        do {
            try WorkspaceFolder.writeContext(workspaceID, contextText, expecting: contextBase, root: root)
            contextBase = .text(contextText)
            contextAsLoaded = contextText
            return true
        } catch WorkspaceFolder.ContextConflict.changedOutside {
            contextProblem = .changedOutside
            return false
        } catch {
            NSLog("[Dure] context.md 저장 실패: \(error)")
            return false
        }
    }

    /// 워크스페이스를 바꾸거나 창을 닫거나 앱을 끄기 직전에 부른다 (F3).
    ///
    /// 저장할 수 없으면(충돌·읽기 실패) 편집 버퍼를 `context.md` 옆 파일로 남긴다.
    /// 이 뒤에 버퍼가 사라지므로, 원본도 버퍼도 잃지 않는 유일한 길이다.
    /// 폴더가 없으면(삭제 직후) 아무것도 하지 않는다 — 지운 폴더를 되살리지 않는다.
    func saveBeforeLeaving() {
        guard contextIsDirty,
              FileManager.default.fileExists(atPath: WorkspaceFolder.url(for: workspaceID, root: root).path)
        else { return }
        if save() { return }
        do {
            let copy = try WorkspaceFolder.writeUnsavedCopy(workspaceID, contextText, root: root)
            NSLog("[Dure] context.md 에 저장하지 못해 편집 내용을 따로 남겼다: \(copy.path)")
        } catch {
            NSLog("[Dure] 저장 못 한 context.md 편집 내용 보존 실패: \(error)")
        }
    }
}
