import Foundation
import GRDB
import Testing
@testable import Dure

/// `DureStore` 를 테스트에서 만드는 공용 픽스처 — 메모리 DB · 임시 `home` · 가짜 출구 · 가짜 Codex 런타임.
/// 실제 DB · `~/.dure` · `~/.codex` · Preferences 를 건드리지 않는다.
@MainActor
final class StoreWorld {
    let db: DatabaseQueue
    /// MCP 소켓 경로 한도(`MCPSocketPath.maxBytes`) 안에 들게 짧다.
    let home: URL
    let settings = MemorySettings()
    let messaging = DispatcherTests.FakeMessaging()
    let launcher = CodexPaneRuntimeTests.FakeLauncher()
    let userCodexHome: URL
    lazy var store: DureStore = {
        let launcher = self.launcher, userHome = self.userCodexHome
        let deps = DureStore.Deps(
            db: db, home: home,
            messaging: { [messaging] _ in messaging },
            makeCodexRuntime: { spec in
                CodexPaneRuntime(sessionID: spec.sessionID, cwd: spec.cwd, profile: spec.profile, paths: spec.paths,
                                 launcher: launcher, threadName: spec.threadName,
                                 userCodexHome: userHome,
                                 versionOutput: { "codex-cli 0.167.0" },
                                 inventory: { _, _ in [] },
                                 connect: { _ in CodexPaneRuntimeTests.FakeConnection() },
                                 socketReady: { _ in true },
                                 socketTimeout: 0.3,
                                 shimPath: "/x/hook", mcpSocket: spec.mcpSocket,
                                 gateExecutable: "/A/Dure", isExecutable: { _ in true })
            })
        return DureStore(settings: settings, schedule: { _, _ in }, deps: deps)
    }()

    init() throws {
        db = try DatabaseQueue()
        try AppDatabase.migrator.migrate(db)
        home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("dsw-\(UUID().uuidString.prefix(8))", isDirectory: true)
        userCodexHome = home.appendingPathComponent("user-codex", isDirectory: true)
        try FileManager.default.createDirectory(at: userCodexHome, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    /// 워크스페이스와 레포를 DB 에 넣고 `load()` 한다. 레포 폴더는 `home/repos/<id>` 로 실제로 만든다(`folderExists`).
    func seed(workspaces: [String], repos: [(id: String, workspace: String)] = [],
              defaultKind: AgentKind = .claude) throws {
        try db.write { db in
            for id in workspaces {
                try Workspace(id: id, name: id, defaultAgentKind: defaultKind.rawValue).insert(db)
            }
            for r in repos {
                let dir = home.appendingPathComponent("repos/\(r.id)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Repo(id: r.id, workspaceId: r.workspace, path: dir.path, label: nil, model: nil, role: nil).insert(db)
            }
        }
        store.load()
    }

    func repo(_ id: String) -> Repo { store.repos.first { $0.id == id }! }
}

@MainActor
struct DureStoreTests {
    @Test func 주입한_DB_로_워크스페이스를_읽는다() throws {
        let w = try StoreWorld()
        try w.db.write { try Workspace(id: "w1", name: "A").insert($0); try Workspace(id: "w2", name: "B").insert($0) }
        w.store.load()
        #expect(w.store.workspaces.map(\.id).sorted() == ["w1", "w2"])
    }

    @Test func 워크스페이스_폴더는_주입한_home_아래() throws {
        let w = try StoreWorld()
        #expect(w.store.workspacesRoot == w.home.appendingPathComponent("workspaces", isDirectory: true))
    }

    @Test func 조율자_시작은_주입한_home_에_설정과_지시문을_쓴다() throws {
        let w = try StoreWorld()
        try w.db.write { try Workspace(id: "w1", name: "A").insert($0) }
        w.store.load()
        w.store.start(.orchestrator(workspaceID: "w1"))
        #expect(FileManager.default.fileExists(atPath: WorkspaceFolder.instructionsURL(for: "w1", root: w.store.workspacesRoot).path))
        #expect(FileManager.default.fileExists(atPath: SessionSettings.orchestratorURL("w1", root: w.home).path))
        #expect(w.store.hasStarted(.orchestrator(workspaceID: "w1")))
    }

    @Test func 시작_대상은_그_워크스페이스_페인만() throws {
        let w = try StoreWorld()
        try w.seed(workspaces: ["w1", "w2"], repos: [("r1", "w1"), ("r2", "w2")])
        w.store.startAll(workspaceID: "w1")
        #expect(w.store.hasStarted(.orchestrator(workspaceID: "w1")))
        #expect(w.store.panes(in: "w1").allSatisfy(w.store.hasStarted))
        #expect(!w.store.panes(in: "w2").contains(where: w.store.hasStarted))
        #expect(w.store.hasUnstartedPanes(workspaceID: "w2"))
        #expect(!w.store.hasUnstartedPanes(workspaceID: "w1"))
    }

    @Test func 레포_전부_접기는_그_워크스페이스만() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1", "w2"], repos: [("r1", "w1"), ("r2", "w2")])
        w.store.toggleAllReposCollapsed(workspaceID: "w1")
        #expect(w.store.allReposCollapsed(workspaceID: "w1"))
        #expect(!w.store.allReposCollapsed(workspaceID: "w2"))
    }

    @Test func 배분_기록은_그_워크스페이스만() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1", "w2"], repos: [("r1", "w1"), ("r2", "w2")])
        _ = try w.store.dispatcher.enqueue(workspaceID: "w1", repo: w.repo("r1"), title: nil, instruction: "x", git: .none, toolUseId: nil)
        #expect(w.store.dispatchHistory(workspaceID: "w1").count == 1)
        #expect(w.store.dispatchHistory(workspaceID: "w2").isEmpty)
    }

    @Test func 세션으로_워크스페이스를_찾는다() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1", "w2"], repos: [("r2", "w2")])
        w.store.start(.repo(w.repo("r2")))
        let s = w.store.sessionID(for: .repo(w.repo("r2")))
        #expect(w.store.workspaceID(forSession: s) == "w2")
        #expect(w.store.workspaceID(forSession: "모름") == nil)
    }

    @Test func 워크스페이스를_만들어도_다른_상태는_그대로() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1"], repos: [])
        let made = w.store.addWorkspace(name: "새것")
        #expect(made != nil && w.store.workspace(made!.id)?.name == "새것")
        #expect(FileManager.default.fileExists(atPath: WorkspaceFolder.url(for: made!.id, root: w.store.workspacesRoot).path))
    }

    // MARK: - 워크스페이스 닫기 (Task 4)

    @Test func 실행_중_페인_수는_그_워크스페이스만_센다() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1", "w2"], repos: [("r1", "w1"), ("r2", "w2")])
        w.store.startAll(workspaceID: "w1"); w.store.start(.orchestrator(workspaceID: "w2"))
        #expect(w.store.runningPaneCount(in: "w1") == 2)
        #expect(w.store.runningPaneCount(in: "w2") == 1)
        let summary = w.store.runningPaneSummary()
        #expect(summary.panes == 3 && summary.workspaces == 2)
    }

    @Test func 닫기는_그_워크스페이스_페인만_끝낸다() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1", "w2"], repos: [("r1", "w1"), ("r2", "w2")])
        w.store.startAll(workspaceID: "w1"); w.store.startAll(workspaceID: "w2")
        w.store.closeWorkspace("w1")
        #expect(w.store.runningPaneCount(in: "w1") == 0)
        #expect(!w.store.panes(in: "w1").contains(where: w.store.hasStarted))
        #expect(w.store.runningPaneCount(in: "w2") == 2)
        #expect(w.store.panes(in: "w2").allSatisfy(w.store.hasStarted))
    }

    /// 레포 · 조율자 서버가 뜨고(비동기 — 버전 확인 await), 배분 하나를 전달된 상태로 만든다.
    private func codexWorldWithDelivered() async throws -> StoreWorld {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1"], repos: [("r1", "w1")], defaultKind: .codex)
        w.store.startAll(workspaceID: "w1")
        let deadline = Date().addingTimeInterval(5)
        while w.launcher.scripts.count < 2 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        _ = try w.store.dispatcher.enqueue(workspaceID: "w1", repo: w.repo("r1"), title: nil, instruction: "x", git: .none, toolUseId: nil)
        // 페인 상태가 아직 nil 이라 큐에 머문다 — 전달된 상태로 바꿔 "열린 배분" 을 만든다.
        try await w.db.write { try $0.execute(sql: "UPDATE dispatch SET state = ?", arguments: [DispatchState.delivered.rawValue]) }
        return w
    }

    @Test func 닫기는_Codex_서버를_끄고_열린_배분을_실패로_닫는다() async throws {
        let w = try await codexWorldWithDelivered()
        #expect(w.launcher.scripts.count == 2)                       // 레포 · 조율자 서버
        w.store.closeWorkspace("w1")
        #expect(w.launcher.handle.terminateCount == 2)               // FakeLauncher 는 핸들 하나를 공유한다
        let row = try await w.db.read { try Dispatch.fetchOne($0) }
        #expect(row?.state == .failed)
    }

    @Test func 두_번_닫아도_정리는_한_번() async throws {
        let w = try await codexWorldWithDelivered()
        w.store.closeWorkspace("w1")
        let relays = try await w.db.read { try Relay.filter(Column("kind") == RelayKind.failure.rawValue).fetchCount($0) }
        w.store.closeWorkspace("w1")
        let again = try await w.db.read { try Relay.filter(Column("kind") == RelayKind.failure.rawValue).fetchCount($0) }
        #expect(again == relays)
        #expect(relays == 1)
        #expect(w.launcher.handle.terminateCount == 2)
    }

    @Test func 닫은_뒤_다시_시작하면_새_세션() throws {
        let w = try StoreWorld(); try w.seed(workspaces: ["w1"], repos: [])
        let orch = PaneTarget.orchestrator(workspaceID: "w1")
        w.store.start(orch)
        let first = w.store.sessionID(for: orch)
        #expect(!first.isEmpty)
        w.store.closeWorkspace("w1")
        #expect(!w.store.hasStarted(orch))
        w.store.start(orch)
        #expect(w.store.hasStarted(orch))
        #expect(w.store.sessionID(for: orch) != first)
    }
}
