import SwiftUI
import UniformTypeIdentifiers

/// 이슈 #67 — 워크스페이스 창에 넘기는 동작. 화면은 창 관리자(`WorkspaceWindows`)를 직접 모른다.
struct WorkspaceWindowActions {
    /// 이 창에서 다른 워크스페이스를 골랐다(D-53). 떠 있으면 그 창을 앞으로, 아니면 이 창에서 / 새 창에서 를 묻는다.
    var choose: (String) -> Void
    /// 이 창에 새 워크스페이스 이름 시트를 띄운다.
    var newWorkspace: () -> Void
    /// 이 창을 확인 없이 닫는다(삭제 뒤 — 실행 중인 페인이 없다).
    var closeThis: () -> Void
    /// 그 워크스페이스 창이 떠 있나. 관측되는 값을 읽으므로 다른 창이 열리고 닫히면 다시 그려진다.
    var isOpen: (String) -> Bool
}

/// 이슈 #67 · D-52 — 워크스페이스 창 하나의 화면. 앱 스토어 하나(`store`)와 이 창의 상태(`window`)를 받는다.
/// 숨은 층(D-27)은 없다 — 이 창의 워크스페이스 페인만 그린다. 창이 닫히면 창 관리자가 페인을 먼저 끝낸다.
struct WorkspaceWindowView: View {
    let store: DureStore
    @Bindable var window: WorkspaceWindowModel
    let actions: WorkspaceWindowActions

    /// 이슈 #12 — 워크스페이스 관리.
    @State private var workspaceSheet: WorkspaceSheet.Mode?
    @State private var pendingDelete: Workspace?
    @State private var deleteRefusal: String?
    /// 이슈 #30 — iTerm 열기 · 닫기 실패. 스토어의 값은 앱에 하나라 **누른 창에만** 띄우려고 여기로 옮겨 받는다.
    @State private var shellProblem: String?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                modeToggle
                ZStack {
                    // 대시보드를 띄워도 터미널은 트리에 남긴다 — 빠지면 SwiftTerm 이 PTY 를 닫아 claude 가 끊긴다(D-27).
                    // 대시보드가 불투명하게 덮고, 키 입력은 `isActive` 가 꺼지면서 TerminalPane 이 놓는다.
                    terminalStack
                    if window.showingDashboard {
                        DashboardView(store: store, window: window)
                            .background(Color(nsColor: .windowBackgroundColor))
                    }
                }
            }
        }
        // `새 워크스페이스…` · ⌘N 은 사이드바가 접혀 있어도 눌린다 — 시트 · 확인창은 늘 있는 분할 뷰 루트에 둔다(사이드바 List 에 달면 접힌 동안 뜨지 않는다).
        // `새 워크스페이스…` · ⌘N 이 창 상태에 남긴 요청을 시트로 바꾼다.
        .onChange(of: window.newWorkspaceRequested, initial: true) { _, requested in
            guard requested else { return }
            window.newWorkspaceRequested = false
            workspaceSheet = .create
        }
        .sheet(item: $workspaceSheet) { mode in
            WorkspaceSheet(mode: mode) { name, kind in
                switch mode {
                case .create:
                    // 만들면 다른 워크스페이스를 고를 때처럼 이 창에서 / 새 창에서 를 묻는다(D-53).
                    // 시트가 내려간 다음 차례에 — 시트가 붙은 채 묻기 시트를 띄우거나 다른 창을 키로 만들지 않는다.
                    if let made = store.addWorkspace(name: name, defaultAgentKind: kind) {
                        let choose = actions.choose
                        DispatchQueue.main.async { choose(made.id) }
                    }
                case .rename(let w): store.renameWorkspace(w.id, to: name)
                }
            }
        }
        .confirmationDialog("워크스페이스를 삭제할까요?",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDelete) { w in
            Button("삭제", role: .destructive) { performDelete(w) }
            Button("취소", role: .cancel) {}
        } message: { w in
            Text(deleteMessage(for: w))
        }
        .alert("삭제할 수 없습니다",
               isPresented: Binding(get: { deleteRefusal != nil },
                                    set: { if !$0 { deleteRefusal = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(deleteRefusal ?? "")
        }
        .alert("터미널을 열 수 없습니다",
               isPresented: Binding(get: { shellProblem != nil },
                                    set: { if !$0 { shellProblem = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(shellProblem ?? "")
        }
    }

    // MARK: - 이 창의 워크스페이스에서 파생하는 값

    private var workspaceID: String { window.workspaceID }

    private var showingDashboard: Bool { window.showingDashboard }

    private var currentWorkspace: Workspace? { store.workspace(workspaceID) }

    private var visibleRepos: [Repo] { store.repos(in: workspaceID) }

    private var allReposCollapsed: Bool { store.allReposCollapsed(workspaceID: workspaceID) }

    private var hasUnstartedPanes: Bool { store.hasUnstartedPanes(workspaceID: workspaceID) }

    /// 이름 메뉴의 목록 — 이 창의 것은 뺀다.
    private var otherWorkspaces: [Workspace] { store.workspaces.filter { $0.id != workspaceID } }

    // MARK: - 사이드바 (F1 워크스페이스)

    private var sidebar: some View {
        List {
            Section("워크스페이스") {
                HStack(spacing: 4) {
                    // D-53 — 이름을 누르면 다른 워크스페이스 목록. 고르면 이 창에서 / 새 창에서 를 묻는다(인텔리제이처럼).
                    Menu {
                        if otherWorkspaces.isEmpty {
                            Text("다른 워크스페이스가 없습니다")
                        }
                        ForEach(otherWorkspaces) { w in
                            // 이미 창이 떠 있는 것은 체크 표시. 누르면 묻지 않고 그 창을 앞으로.
                            Toggle(WorkspaceSummary.label(name: w.name, store.summary(for: w.id)),
                                   isOn: Binding(get: { actions.isOpen(w.id) },
                                                 set: { _ in actions.choose(w.id) }))
                        }
                        Divider()
                        Button("새 워크스페이스…") { actions.newWorkspace() }
                    } label: {
                        HStack(spacing: 3) {
                            Text(currentWorkspace?.name ?? "")
                                .font(.body.bold())
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("다른 워크스페이스 열기 · 새 워크스페이스")
                    Spacer(minLength: 0)

                    Menu {
                        Button("이름 바꾸기…") {
                            if let w = currentWorkspace { workspaceSheet = .rename(w) }
                        }
                        Button("Finder 에서 열기") { revealWorkspaceFolder() }
                        Divider()
                        Button("삭제…", role: .destructive) { requestDelete() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("워크스페이스 관리")
                }

                Picker("기본 CLI", selection: Binding(
                    get: { AgentKind(rawValue: currentWorkspace?.defaultAgentKind ?? "claude") ?? .claude },
                    set: { store.setDefaultAgentKind($0, workspaceID: workspaceID) }
                )) {
                    ForEach(AgentKind.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.menu)
                .font(.caption)
                // 바꾸면 이 워크스페이스에서 새로 시작하는 페인이 이 CLI 로 뜬다. 이번 실행에 이미 세션이 있는 페인은 그 CLI 그대로(`DureStore.start`).
                .help("새로 시작하는 페인부터 적용합니다.")
            }

            Section("레포") {
                if visibleRepos.isEmpty {
                    Text("레포를 추가하면 그 아래로 터미널이 쌓입니다. 조율자는 레포 없이도 띄울 수 있습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(visibleRepos) { repo in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(repo.displayName).font(.body)
                            Spacer(minLength: 0)
                            StateChip(state: store.state(for: .repo(repo)))
                        }
                        GitChip(status: store.git[repo.id])
                        RoleField(repo: repo) { store.setRole($0, for: repo) }
                        HStack(spacing: 4) {
                            if !repo.folderExists { MissingFolderChip() }
                            Text(repo.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    .contextMenu {
                        Button("제거", role: .destructive) { store.removeRepo(repo) }
                    }
                }
                Button("레포 폴더 추가…") { pickRepoFolder() }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 240)
    }

    // MARK: - 터미널 (F16, ADR-13 세로 스택 N-페인)

    private var terminalStack: some View {
        VStack(spacing: 0) {
            // 조율자가 늘 있으므로 시작 바도 늘 보인다 (레포가 없어도 조율자는 띄운다).
            startBar
            // 대시보드가 덮고 있으면 키 입력을 놓는다(지금까지의 보이는 층과 같다).
            paneStack(workspaceID: workspaceID, isActive: !showingDashboard)
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    /// 한 워크스페이스의 페인들. 세로 스택이면 **조율자가 맨 위**, 2열이면 왼쪽 위(스펙 6절 · D-51).
    /// 크기 균등 고정. 탭 바 없음, 스플리터 없음, 재배치 없음 (ADR-13).
    ///
    /// 이슈 #63 — 세로 ↔ 2열은 `AnyLayout` 만 바꾼다. `if` 로 가르면 자식이 새로 만들어져 PTY 가 닫힌다(D-27).
    private func paneStack(workspaceID: String, isActive: Bool) -> some View {
        let grid = store.paneArrangement == .grid
        let layout = grid ? AnyLayout(PaneGridLayout(spacing: 1)) : AnyLayout(VStackLayout(spacing: 1))
        let panes = store.panes(in: workspaceID)
        return VStack(spacing: 0) {
            layout {
                ForEach(panes) { target in
                    // 이슈 #20 — 접힌 페인은 헤더만 남는다. 세로는 펼쳐진 페인끼리 남은 높이를 나누고,
                    // 2열은 제자리에 칸을 두고 행이 전부 접힐 때만 줄인다(`PaneGrid`).
                    let collapsed = store.isCollapsed(target)
                    VStack(spacing: 0) {
                        paneHeader(for: target)
                        paneBody(target, isActive: isActive && !collapsed)
                            // 펼쳐진 동안의 높이를 기억한다. 접힌 동안 아래 `frame(height:)` 가 이 값으로 터미널을
                            // 고정하므로 SwiftTerm 은 리사이즈를 보지 않는다(PTY 행 수 그대로, SIGWINCH 없음).
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                if !collapsed, h > 0 { window.paneHeights[target.key] = h }
                            }
                            .frame(height: collapsed ? (window.paneHeights[target.key] ?? 240) : nil)
                            // 터미널을 트리에서 빼면 SwiftTerm 이 PTY 를 닫는다(D-27). 바깥 틀만 0 으로 하고
                            // 위쪽을 남긴 채 잘라낸다. 키 입력은 `isActive` 가 꺼지면서 TerminalPane 이 놓는다.
                            .frame(maxHeight: collapsed ? 0 : .infinity, alignment: .top)
                            .clipped()
                            // AppKit 뷰는 macOS 14 부터 기본이 clipsToBounds = false 라 clip 이 안 먹을 수 있다.
                            // 숨긴 층(D-27)과 같은 방식으로 아예 그리지 않는다.
                            .opacity(collapsed ? 0 : 1)
                            .allowsHitTesting(!collapsed)
                            .accessibilityHidden(collapsed)
                    }
                    // 2열에서 접힌 칸은 칸을 채운 채 헤더를 위에 둔다. 세로에선 헤더 높이로 줄어든다.
                    .frame(maxWidth: .infinity, maxHeight: collapsed && !grid ? nil : .infinity, alignment: .top)
                    .background(Color(nsColor: .textBackgroundColor))
                    .layoutValue(key: PaneGridLayout.Collapsed.self, value: collapsed)
                }
                // 홀수면 마지막 페인 옆 빈칸(D-51). 세로에선 없다 — ForEach 뒤라 페인 정체성에 영향이 없다.
                if grid && PaneGrid.needsFiller(paneCount: panes.count) {
                    Color(nsColor: .textBackgroundColor)
                }
            }
            if store.allPanesCollapsed(in: workspaceID) {
                // 전부 접히면 헤더 줄만 쌓이고 아래가 빈다. 깨진 게 아니라는 안내 한 줄.
                Text("모두 접혀 있습니다 — 헤더를 누르면 펼칩니다")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .background(Color(nsColor: .separatorColor))
    }

    /// 페인의 몸통 — 터미널 또는 시작 대기 화면. 접힘 처리는 호출부가 한다.
    @ViewBuilder
    private func paneBody(_ target: PaneTarget, isActive: Bool) -> some View {
        if store.hasStarted(target) {
            // `sessionID` 는 출발할 때 처음 만들어진다. 훅이 발화하기 전에
            // agent 행이 있어야 하므로 스폰 직전인 여기가 맞다 (ADR-17).
            // 조율자는 `start(_:)` 가 설정·CLAUDE.md 를 쓴 뒤에만 이 가지에 온다.
            let sessionID = store.sessionID(for: target)
            TerminalPane(script: store.launchScript(for: target, sessionID: sessionID),
                         isActive: isActive,
                         onExit: { _ in store.markDead(sessionID) },
                         stillStarted: { [weak store] in store?.hasStarted(target) ?? false },
                         terminateRequested: store.isTerminalEndRequested(target))
        } else {
            waitingToStart(target)
        }
    }

    private var modeToggle: some View {
        HStack {
            Picker("", selection: Binding(get: { showingDashboard },
                                              set: { window.showingDashboard = $0 })) {
                Text("터미널").tag(false)
                Text("대시보드").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// D-30 — 브리핑 칸은 뺐다. 할 일은 조율자에게 말한다. 한 번에 띄우는 버튼만 남긴다.
    private var startBar: some View {
        HStack(spacing: 8) {
            // 이슈 #20 — 레포 페인만 일괄로 접고 편다. 조율자는 그대로(사람이 말을 거는 곳).
            Button(allReposCollapsed ? "레포 전부 펼치기" : "레포 전부 접기") {
                store.toggleAllReposCollapsed(workspaceID: workspaceID)
            }
            // 대시보드가 덮고 있으면 보이지 않는 채로 바뀐다 — `전체 시작` 과 같은 이유로 잠근다.
            .disabled(visibleRepos.isEmpty || showingDashboard)
            // 이슈 #63 — 세로 ↔ 2열. 마지막 선택을 기억한다(D-51).
            Button {
                store.togglePaneArrangement()
            } label: {
                Label(store.paneArrangement == .grid ? "세로로" : "2열로",
                      systemImage: store.paneArrangement == .grid ? "rectangle.split.1x2" : "square.grid.2x2")
            }
            .help(store.paneArrangement == .grid ? "페인을 세로로 쌓습니다" : "페인을 2열로 놓습니다 — 조율자가 왼쪽 위")
            .disabled(showingDashboard)
            Spacer()
            Button("전체 시작") { store.startAll(workspaceID: workspaceID) }
                .keyboardShortcut(.return, modifiers: .command)
                // 최종 리뷰 F1 — 대시보드가 덮고 있어도 이 버튼은 트리에 있어 ⌘↩ 가 먹는다.
                // 그때 뜬 페인은 안 보이는 채로 출발한다. 터미널이 보일 때만 출발시킨다.
                .disabled(!hasUnstartedPanes || showingDashboard)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// 아직 안 뜬 페인. **자동 기동을 하지 않는다** — 어떤 페인을 언제 띄울지는 사람이 정한다 (D-30).
    private func waitingToStart(_ target: PaneTarget) -> some View {
        VStack(spacing: 10) {
            switch target {
            case .orchestrator:
                Text("조율자 — 시작 대기")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("워크스페이스 문서와 레포들을 읽고 작업을 상의합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .repo(let repo):
                if repo.folderExists {
                    Text("시작 대기")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    // dispatchHistory() 는 최신이 먼저라 큐의 첫 항목은 last.
                    if let hint = DispatchPresentation.waitingHint(
                        queueCount: store.queueCount(for: target),
                        firstSeq: store.dispatchHistory(workspaceID: repo.workspaceId).last { $0.repoId == repo.id && $0.state == .queued }?.seq) {
                        Text(hint).font(.caption).foregroundStyle(.orange)
                    }
                } else {
                    // 이슈 #10 — 왜 못 띄우는지와 어떻게 하면 되는지를 같이 준다.
                    Text("레포 폴더를 찾을 수 없습니다")
                        .font(.callout)
                        .foregroundStyle(.red)
                    Text(repo.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("폴더를 되돌리거나, 사이드바에서 이 레포를 제거하고 다시 추가하세요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let problem = store.paneProblems[target.key] {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            Button("이 페인만 시작") { store.start(target) }
                .disabled(!store.canStart(target))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// 페인이 여러 개 쌓이므로 무엇인지와 지금 상태를 한 줄로 보여준다.
    /// 탭·스플리터를 두지 않는다는 결정(ADR-13)과 별개로, 이름표는 있어야 구분된다.
    private func paneHeader(for target: PaneTarget) -> some View {
        HStack(spacing: 8) {
            // 이슈 #20 — 접힘 표시. 헤더 전체가 토글이라 버튼이 아니라 글자로 둔다.
            Image(systemName: store.isCollapsed(target) ? "chevron.right" : "chevron.down")
                .font(.caption2)
                .foregroundStyle(.secondary)
            switch target {
            case .orchestrator:
                Label("조율자", systemImage: "person.3").font(.caption).bold()
                StateChip(state: store.state(for: target))
            case .repo(let repo):
                Text(repo.displayName).font(.caption).bold()
                StateChip(state: store.state(for: target))
                if !repo.folderExists { MissingFolderChip() }
                GitChip(status: store.git[repo.id])
                // 조율자가 넘긴 일이 큐에 있다는 표시. 큐가 비면 보이지 않는다.
                if store.queueCount(for: target) > 0 {
                    Text("대기 \(store.queueCount(for: target))")
                        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.18), in: Capsule()).foregroundStyle(.orange)
                        .help("조율자가 넘긴 일이 큐에 있습니다. 페인이 놀 때 전달됩니다.")
                }
            }
            if store.hasStarted(target), let kind = store.agentKind(for: target) {
                Text(kind.rawValue).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if case .repo(let repo) = target { shellButton(for: repo) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
        // 빈 자리를 눌러도 접히게. 헤더 안의 칩들은 버튼이 아니라 탭이 그대로 올라온다.
        .contentShape(Rectangle())
        .onTapGesture { store.toggleCollapsed(target) }
        .help(store.isCollapsed(target) ? "눌러서 펼치기" : "눌러서 접기 — 접어도 에이전트는 계속 돕니다")
    }

    /// 이슈 #30 — 레포 경로로 iTerm 창 하나를 열고 닫는다. 커밋 · push 는 사람이 거기서 한다(ADR-4).
    /// 헤더 전체가 접기 토글이지만 버튼은 탭을 먼저 가져간다.
    private func shellButton(for repo: Repo) -> some View {
        let isOpen = store.shells.isOpen(repo)
        let app = store.shells.appName(for: repo)
        return Button {
            store.shells.toggle(repo)
            // 실패 이유는 앱에 하나인 스토어 값이다. 누른 이 창이 가져와 띄운다 — 모든 창에 같은 알림이 뜨지 않게.
            if let problem = store.shells.problem {
                store.shells.problem = nil
                shellProblem = problem
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "apple.terminal")
                Text(isOpen ? "닫기" : "열기")
                if isOpen { Circle().fill(.green).frame(width: 6, height: 6) }
            }
            .font(.caption2)
        }
        .buttonStyle(.borderless)
        .disabled(!isOpen && !repo.folderExists)
        .help(isOpen ? "이 레포의 \(app) 창을 닫습니다"
                     : "이 레포 경로에서 \(app) 창을 엽니다 — 에이전트는 띄우지 않습니다")
    }

    // MARK: - 워크스페이스 관리 (이슈 #12)

    /// 막을 이유가 있으면 확인창 대신 이유를 보여준다. 확인창까지 갔다가 거절당하면 헷갈린다.
    private func requestDelete() {
        guard let w = currentWorkspace else { return }
        if let refusal = store.deletionRefusal(for: w.id) {
            deleteRefusal = refusal.message
        } else {
            pendingDelete = w
        }
    }

    private func performDelete(_ w: Workspace) {
        do {
            try store.deleteWorkspace(w.id)
            // 지운 워크스페이스의 창은 닫는다(스펙 8절). 실행 중이면 삭제가 막히므로 확인 없이.
            // 열린 목록에서 빼는 것(`workspaceDeleted`)은 창 관리자가 닫힐 때 한다.
            // 확인창이 내려간 다음 차례에 — 시트가 붙은 채 창을 닫지 않는다.
            let closeThis = actions.closeThis
            DispatchQueue.main.async { closeThis() }
        } catch let refusal as WorkspaceOps.Refusal {
            deleteRefusal = refusal.message
        } catch {
            deleteRefusal = "삭제하지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// D-26 — 무엇이 사라지고 무엇이 남는지 적는다. **레포 폴더가 지워진다고 오해하기 쉽다.**
    private func deleteMessage(for w: Workspace) -> String {
        let impact = store.deletionImpact(of: w.id)
        let repos = impact?.repos ?? 0
        let sessions = impact?.sessions ?? 0
        let dispatches = impact?.dispatches ?? 0
        return """
        ‘\(w.name)’ 의 레포 등록 \(repos)개와 에이전트 기록 \(sessions)건(토큰·툴 사용량 포함), 배분 기록 \(dispatches)건이 Dure 에서 삭제됩니다.
        레포 폴더와 코드는 삭제되지 않습니다.
        워크스페이스 폴더(context.md 포함)는 휴지통으로 이동합니다.
        """
    }

    /// `~/.dure` 는 숨김 폴더라 Finder 에서 찾기 어렵다.
    private func revealWorkspaceFolder() {
        try? WorkspaceFolder.ensure(workspaceID, root: store.workspacesRoot)
        NSWorkspace.shared.activateFileViewerSelecting([WorkspaceFolder.url(for: workspaceID, root: store.workspacesRoot)])
    }

    // MARK: - 폴더 선택

    private func pickRepoFolder() {
        let wsID = workspaceID
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "추가"
        panel.message = "에이전트를 띄울 레포 폴더를 고르세요."
        if panel.runModal() == .OK {
            for url in panel.urls {
                store.addRepo(path: url.path, to: wsID)
            }
        }
    }
}

/// 레포 역할 입력란. 조율자가 읽는 한 줄 설명이다 (workspace.md).
///
/// 최종 리뷰 F8 — **키 입력마다 저장하지 않는다.** 저장은 DB 쓰기 → load() → 목록 재생성 →
/// workspace.md 쓰기로 이어지는데, 한글 조합 중에 바인딩 값이 DB 를 돌아 다시 들어오면
/// 조합이 깨진다. 편집은 로컬 상태에 두고 Enter 나 포커스를 잃을 때 한 번 넘긴다.
struct RoleField: View {
    let repo: Repo
    let commit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("역할 (예: API 서버)", text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            .focused($focused)
            .onSubmit(save)
            // ⚠️ 포커스 해제·사라짐은 **SwiftUI 가 화면을 갱신하는 도중에** 온다(예: 페인 시작으로
            // 새 터미널이 포커스를 가져갈 때). 거기서 바로 저장하면 `load()` 가 레포 목록을 통째로
            // 바꿔 레이아웃 계산 중에 데이터가 바뀌고, AttributeGraph 순환 끝에 크래시가 난다.
            // 그래서 갱신이 끝난 다음 차례로 미룬다. 값은 지금 붙잡아 둔다.
            .onChange(of: focused) { _, isFocused in
                if !isFocused { saveLater() }
            }
            .onAppear { text = repo.role ?? "" }
            // 입력 중에 워크스페이스를 바꾸면 포커스 해제보다 뷰가 먼저 사라질 수 있다.
            .onDisappear(perform: saveLater)
            // 다른 경로로 바뀌면 따라간다. 편집 중이면 사람이 치는 글을 덮지 않는다.
            .onChange(of: repo.role) { _, role in
                if !focused { text = role ?? "" }
            }
    }

    private func save() {
        // 바뀐 것이 없으면 DB·문서를 건드리지 않는다.
        guard text != (repo.role ?? "") else { return }
        commit(text)
    }

    /// 화면 갱신 도중에 불리는 경로용. 위 `onChange` 주석 참고.
    private func saveLater() {
        let value = text
        guard value != (repo.role ?? "") else { return }
        DispatchQueue.main.async { commit(value) }
    }
}

/// 이슈 #10 — 등록 뒤 옮겨지거나 지워진 레포 폴더. 이 레포는 시작할 수 없다.
struct MissingFolderChip: View {
    var body: some View {
        Text("폴더 없음")
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.red.opacity(0.18), in: Capsule())
            .foregroundStyle(.red)
    }
}

/// F4 — 상태를 한눈에. `대기중`(사람 답을 기다림)만 눈에 띄게 한다.
struct StateChip: View {
    let state: AgentState?

    var body: some View {
        if let state {
            Text(state.label)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.18), in: Capsule())
                .foregroundStyle(color)
        }
    }

    private var color: Color {
        switch state {
        case .waiting: .orange     // 사람이 붙어야 하는 유일한 상태
        case .running: .blue
        case .done:    .green
        case .dead:    .secondary
        default:       .secondary
        }
    }
}

/// F8 — 브랜치명과 변경 파일 수. **읽기만 한다** (ADR-4).
///
/// 값이 없으면 아무것도 그리지 않는다. 못 읽은 것을 `clean` 으로 보이면 거짓말이다 (D-13).
struct GitChip: View {
    let status: GitStatus?

    var body: some View {
        if let status {
            HStack(spacing: 4) {
                Image(systemName: status.isDetached ? "arrow.triangle.branch" : "arrow.branch")
                    .font(.caption2)
                Text(status.isDetached ? "detached" : status.branch)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !status.isClean {
                    // dirty 는 개수만. 파일 이름도 diff 도 보여주지 않는다 (ADR-15).
                    Text("●\(status.dirtyCount)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .foregroundStyle(status.isClean ? .secondary : .primary)
        }
    }
}
