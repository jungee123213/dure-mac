import AppKit

/// 이슈 #67 · D-52 — 앱 수준 기동과 종료. 스토어 · 감시자 · 수집기 · 창 관리자를 앱에 하나씩 쥔다.
///
/// 예전에는 메인 창 화면(`ContentView.onAppear`)이 이 일을 했다 — 창을 하나 더 열면 스토어가 둘이 돼 이벤트를 두 번 먹고
/// 배분기도 둘이 됐다. 여기로 옮겨 **앱 기동 때 한 번만** 돈다. 창은 몇 개든 이 스토어 하나를 본다.
/// 테스트 호스트에서는 `DureApp` 이 뜨지 않으므로 이 대리자도 만들어지지 않는다(#29, `DureMain`).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 이슈 #23 — 감시자. 워크스페이스 창과 감시자 창이 같은 것을 본다.
    let observer: ObserverStore
    let store: DureStore
    let windows: WorkspaceWindows
    /// Step 4 — 훅이 떨어뜨린 이벤트를 소비해 매핑 테이블을 갱신한다.
    private let ingestor = EventIngestor()
    private var launched = false
    /// ⌘Q 확인 시트가 떠 있나 — 그 사이 또 ⌘Q 가 와도 시트를 하나 더 띄우지 않는다.
    private var quitSheetShowing = false
    /// 앱이 알림 클릭으로 켜지면 기동이 끝나기 전에 클릭이 온다 — 창을 되살린 뒤에 연다.
    private var pendingNotificationSession: String?

    override init() {
        observer = ObserverStore()
        store = DureStore()
        windows = WorkspaceWindows(store: store, observer: observer, settings: UserDefaults.standard)
        super.init()
        // 이슈 #69 — macOS 창 복원을 쓰지 않는다. 워크스페이스 창은 `OpenWorkspaces` 가 직접 되살리고, 감시자 · 작업 흐름 창은
        // 메뉴(⌘⇧O)로만 연다. 복원을 두면 지난번에 열려 있던 SwiftUI 장면 창(감시자)이 기동 때 다시 뜬다 —
        // 실측: `willFinishLaunching` 뒤 · `didFinishLaunching` 전에 복원이 감시자 창을 만들고 다음 차례에 띄웠다.
        // `NSQuitAlwaysKeepsWindows` false 로는 못 막는다(그 값이 false 여도 앞선 실행이 정상 종료되지 않으면 — Xcode 재실행 · 강제 종료 · 크래시 — 복원이 돈다).
        // `ApplePersistenceIgnoreState` 는 Xcode "상태 복원 없이 실행" 과 같은 값으로, 기동 때 저장된 창 상태를 읽지 않는다.
        // 복원은 `willFinishLaunching` 뒤에 판단하므로 대리자가 만들어지는 여기서 등록하면 된다. 등록 기본값이라 실행 인자로 덮을 수 있다.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        // 알림 클릭으로 앱이 켜질 때 대리자가 먼저 부를 수 있어 기동 전에 걸어 둔다(`launched` 로 미룬다).
        Notifier.onOpenSession = { [weak self] session in self?.openWorkspace(forSession: session) }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        startUp()
    }

    /// 앱 수준 기동. **`willFinishLaunching` 에서 부른다**(이슈 #69) — 기동 때 macOS 의 "앱 열기" 이벤트는 `didFinishLaunching`
    /// 전에 처리되고, 그때 창이 하나도 없으면 SwiftUI 가 첫 장면(감시자)을 띄운다(실측 호출 경로: `_doOpenUntitled` →
    /// SwiftUI `applicationOpenUntitledFile` → `showInitial`). 그 전에 워크스페이스 창을 되살려 둔다.
    private func startUp() {
        guard !launched else { return }
        launched = true
        store.load()
        // 이슈 #23 — 감시자.
        store.observer = observer
        observer.start()
        // 단계 4 — 지난번 앱이 꺼질 때 전달 중이던 배분은 Stop 을 영영 못 본다. 실패로 닫고 조율자에게 알린다.
        store.dispatcher.recoverOnLaunch()
        // 이슈 #56 — 지난 실행이 정리 없이 끝나며(Xcode 재실행 · 강제 종료 · 크래시) 남긴 Codex 서버를 끈다.
        // 블로킹(최대 3초)이라 메인 밖에서. 떠 있는 서버는 부모가 감시 셸이라 고르지 않으므로 페인 시작과 겹쳐도 된다.
        Task.detached(priority: .utility) { CodexOrphanReaper.reapAtLaunch() }
        // 빈 DB 면 하나 만든다 — 그래야 기동 때 창이 늘 하나는 뜬다(되살리기는 맨 끝).
        if store.workspaces.isEmpty {
            store.addWorkspace(name: "기본 워크스페이스")
        }
        // 터미널을 띄우기 전에 시작한다. 밀린 이벤트를 먼저 훑고 감시를 건다.
        ingestor.start(store: store)
        // 앱이 꺼져 있던 동안 붙은 트랜스크립트 분량을 따라잡는다 (커서가 있어 증분이다).
        store.ingestTranscripts()
        // F8 — 페인이 아직 안 떴어도 브랜치는 보여야 한다.
        store.refreshAllGit()
        // 조율자가 읽을 폴더와 문서를 **모든 워크스페이스**에 준비한다 (설계문서 4절, #16).
        store.prepareAllWorkspaceFolders()
        // 훅이 놓치는 "사람이 앱 밖에서 한 커밋" 을 메운다 (D-13).
        store.startGitPolling()
        // 열려 있던 워크스페이스 창을 되살린다(#67). 마지막이 키 창.
        windows.restoreAtLaunch()
        if let session = pendingNotificationSession {
            pendingNotificationSession = nil
            openWorkspace(forSession: session)
        }
    }

    /// 알림 배너 클릭 — 그 세션의 워크스페이스 창을 앞으로. 닫혀 있으면 열기만 한다(페인은 시작하지 않는다).
    private func openWorkspace(forSession session: String) {
        guard launched else { pendingNotificationSession = session; return }
        guard let id = store.workspaceID(forSession: session) else { return }
        NSApp.activate()
        windows.open(id)
    }

    /// Dock 아이콘 — 보이는 워크스페이스 창이 없으면 마지막 키 창(없으면 첫 번째)을 연다.
    /// 감시자 창만 떠 있어 `hasVisibleWindows` 가 true 여도 워크스페이스 창이 하나도 없으면 연다.
    /// false 를 돌려 시스템 기본 처리(SwiftUI 장면 창 열기)가 덧붙지 않게 한다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || windows.openIDs.isEmpty, let id = windows.reopenTargetID() {
            windows.open(id)
        }
        return false
    }

    /// 이슈 #30 — iTerm 에서 직접 닫은 창은 두레로 돌아올 때 `열기` 로 되돌린다. 폴링하지 않는다.
    func applicationDidBecomeActive(_ notification: Notification) {
        store.shells.refresh()
    }

    /// 마지막 창을 닫아도 앱은 남는다(스펙 9절 — 감시자 수집 · 머지 감시가 계속 돈다).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// ⌘Q. 실행 중인 페인이 있으면 먼저 묻는다. "끝나는 중" 표시(`beginTerminating`)는 **종료를 고른 뒤에만** 세운다 —
    /// 앱 종료로 창이 닫힐 때(스파이크 — 창마다 `windowWillClose` 가 온다) 열린 목록을 지키는 장치라, 취소하면 목록 · 창이 그대로여야 한다.
    /// 키 창이 있으면 그 창의 시트(`.terminateLater` → `reply`), 없으면 `runModal`.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 시트가 떠 있는 동안 또 온 ⌘Q — 답을 기다리는 중이라고 다시 알린다(시트가 답을 준다).
        if quitSheetShowing { return .terminateLater }
        let summary = store.runningPaneSummary()
        guard let message = QuitPrompt.message(panes: summary.panes, workspaces: summary.workspaces) else {
            windows.beginTerminating()
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.addButton(withTitle: "종료").hasDestructiveAction = true
        alert.addButton(withTitle: "취소")

        if let host = windows.quitSheetHost {
            quitSheetShowing = true
            alert.beginSheetModal(for: host) { [weak self] response in
                guard let self else { return }
                self.quitSheetShowing = false
                let quit = response == .alertFirstButtonReturn
                if quit { self.windows.beginTerminating() }
                NSApp.reply(toApplicationShouldTerminate: quit)
            }
            return .terminateLater
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        windows.beginTerminating()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 최종 리뷰 F3 — 저장을 안 누르고 끄면 context.md 편집이 사라진다. 창마다 같은 충돌 검사(F2)를 거쳐 저장하고,
        // 저장할 수 없으면 옆 파일로 남긴다. `applicationShouldTerminate` 를 거치지 않는 종료도 있어 여기서도 부른다(한 번만 돈다).
        windows.beginTerminating()
        // Codex 페인의 전용 서버는 두레가 띄운 `Process` 라 PTY 와 함께 닫히지 않는다.
        store.stopAllCodexServers()
    }
}
