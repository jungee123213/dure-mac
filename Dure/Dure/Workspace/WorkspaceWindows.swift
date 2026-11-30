import AppKit
import Observation
import SwiftUI

/// 이슈 #67 · D-52 — 워크스페이스마다 AppKit 창 하나. 앱에 하나(`AppDelegate` 가 쥔다).
///
/// SwiftUI 장면 창(워크스페이스 ID 별 창 묶음)이 아니라 직접 `NSWindow` 를 쥐는 이유는 스펙 "방식 비교" 1′ — macOS 14 에서 시스템 창 복원을
/// 끌 수 없고, 닫기 직전 신호(`windowShouldClose`)를 확실히 가로채야 페인을 먼저 끝낼 수 있다.
///
/// 소유 관계: 이 관리자가 창과 창 상태를 쥔다. 창 → 호스팅 뷰 → 화면 → 동작 클로저는 관리자 · 창 상태를 **약하게** 잡는다.
@MainActor
@Observable
final class WorkspaceWindows: NSObject, NSWindowDelegate {

    /// 창 하나와 그 상태. 표의 값.
    private final class Slot {
        let window: NSWindow
        let model: WorkspaceWindowModel
        /// `saveBeforeLeaving` 을 이미 했나 — 저장이 막히면 옆 파일을 쓰므로 두 번 부르면 옆 파일이 둘 생긴다.
        var left = false
        /// 제목 관측 사슬의 표지. 같은 워크스페이스 창을 닫았다 다시 열면 옛 사슬이 스스로 멈춘다.
        let titleToken = UUID()
        init(window: NSWindow, model: WorkspaceWindowModel) {
            self.window = window
            self.model = model
        }
    }

    /// 열린 워크스페이스 ID, 연 순서. 사이드바 "다른 워크스페이스 열기" 의 체크 표시가 이 값을 관측한다.
    private(set) var openIDs: [String] = []

    @ObservationIgnored private var slots: [String: Slot] = [:]
    @ObservationIgnored private var list = OpenWorkspaceList()
    @ObservationIgnored private let store: DureStore
    @ObservationIgnored private let observer: ObserverStore
    @ObservationIgnored private let settings: SettingsStore

    /// 처음 여는 워크스페이스의 창 크기(스펙 5절).
    static let defaultContentSize = NSSize(width: 1100, height: 800)
    /// 터미널 칸 최소 720×480(`terminalStack`) + 사이드바 240.
    static let minContentSize = NSSize(width: 720 + 240, height: 480)

    init(store: DureStore, observer: ObserverStore, settings: SettingsStore) {
        self.store = store
        self.observer = observer
        self.settings = settings
        super.init()
    }

    // MARK: - 열기 · 닫기

    var keyWorkspaceID: String? {
        NSApp.keyWindow.flatMap(workspaceID(of:)) ?? NSApp.mainWindow.flatMap(workspaceID(of:))
    }

    /// 관측되는 `openIDs` 로 답한다 — 화면이 이 값으로 체크 표시를 그린다.
    func isOpen(_ workspaceID: String) -> Bool { openIDs.contains(workspaceID) }

    /// 있으면 앞으로, 없으면 만든다. 같은 워크스페이스 창은 표 구조로 하나다.
    func open(_ workspaceID: String) {
        if let slot = slots[workspaceID] {
            if slot.window.isMiniaturized { slot.window.deminiaturize(nil) }
            slot.window.makeKeyAndOrderFront(nil)
            return
        }
        guard let workspace = store.workspace(workspaceID) else { return }
        let model = prepareModel(workspaceID)

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // 탭은 비목표(스펙) — 창 하나 = 워크스페이스 하나.
        window.tabbingMode = .disallowed
        window.title = workspace.name
        window.contentMinSize = Self.minContentSize
        window.contentView = hostingView(workspaceID, model: model)

        // 지난 위치 · 크기가 있으면 그대로(AppKit autosave). 없으면 기본 크기로 앞 창에서 계단식.
        let name = Self.frameName(workspaceID)
        if !window.setFrameUsingName(name) {
            if let front = frontWindow() {
                let next = window.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY))
                window.cascadeTopLeft(from: next)
            } else {
                window.center()
            }
        }
        if !window.setFrameAutosaveName(name) {
            NSLog("[Dure] 창 프레임 이름을 쓸 수 없다(이미 쓰는 창이 있다): \(name)")
        }
        window.delegate = self

        let slot = Slot(window: window, model: model)
        slots[workspaceID] = slot
        openIDs.append(workspaceID)
        list.opened(workspaceID)
        list.save(to: settings)
        trackTitle(workspaceID, token: slot.titleToken)

        window.makeKeyAndOrderFront(nil)
    }

    /// D-53 — 창(`hostID`)에서 다른 워크스페이스를 골랐다. 떠 있으면 앞으로, 고른 창이 없으면 새 창,
    /// 아니면 그 창에 "이 창에서 / 새 창에서" 를 묻는다. 사이드바 이름 메뉴 · 새 워크스페이스 · 메뉴 막대가 쓴다.
    /// 알림 · Dock 은 묻지 않는다(`open`).
    func choose(_ workspaceID: String, from hostID: String?) {
        guard let target = store.workspace(workspaceID) else { return }
        let host = hostID.flatMap { id in slots[id].map { (id, $0) } }
        switch OpenChoice.route(targetOpen: slots[workspaceID] != nil,
                                hasHost: host != nil && hostID != workspaceID) {
        case .bringForward, .newWindow:
            open(workspaceID)
        case .ask:
            guard let (hostID, slot) = host else { return }
            let window = slot.window
            // 시트가 이미 붙어 있으면(내려가는 중인 이름 시트 등) AppKit 이 그 뒤에 줄 세운다 — 막으면 새로 만든 워크스페이스가 안 열린다.
            let running = store.runningPaneCount(in: hostID)
            let alert = NSAlert()
            alert.messageText = OpenChoice.question(name: target.name)
            alert.informativeText = OpenChoice.detail(currentName: store.workspace(hostID)?.name ?? "",
                                                      runningPanes: running)
            // 기본(⏎)은 아무것도 닫지 않는 쪽.
            alert.addButton(withTitle: "새 창에서")
            alert.addButton(withTitle: "이 창에서").hasDestructiveAction = running > 0
            alert.addButton(withTitle: "취소")
            window.makeKeyAndOrderFront(nil)
            alert.beginSheetModal(for: window) { [weak self] response in
                // 시트가 다 내려간 다음 차례에 — 시트가 붙은 채 다른 창을 키로 만들거나 화면을 갈지 않는다.
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch response {
                    case .alertFirstButtonReturn: self.open(workspaceID)
                    case .alertSecondButtonReturn: self.replace(hostID, with: workspaceID)
                    default: break
                    }
                }
            }
        }
    }

    /// D-53 — 이 창에서 열기. 지금 워크스페이스를 창을 닫을 때처럼 정리하고(편집 저장 · 페인 종료), 창은 그대로 둔 채
    /// 화면만 새 워크스페이스로 간다. 창 위치 · 크기는 이어 쓰고 새 워크스페이스 이름으로 기억한다.
    private func replace(_ hostID: String, with workspaceID: String) {
        guard let old = slots[hostID], store.workspace(workspaceID) != nil else { return }
        // 고르는 사이 다른 길(메뉴 등)로 이미 떴으면 그 창을 앞으로 — 같은 워크스페이스 창은 하나다.
        if slots[workspaceID] != nil { open(workspaceID); return }
        let window = old.window

        // 화면을 갈기 전에 동기로 끝낸다 — 터미널 뷰가 걷힐 때 `stillStarted` 가 거짓이어야 PTY 를 끝낸다(D-52).
        leave(old)
        store.closeWorkspace(hostID)

        let frame = window.frame
        window.saveFrame(usingName: Self.frameName(hostID))
        window.setFrameAutosaveName("")
        let model = prepareModel(workspaceID)
        let slot = Slot(window: window, model: model)
        slots[hostID] = nil
        slots[workspaceID] = slot
        if let i = openIDs.firstIndex(of: hostID) { openIDs[i] = workspaceID } else { openIDs.append(workspaceID) }
        list.replaced(hostID, with: workspaceID)
        list.save(to: settings)

        // 옛 화면이 여기서 풀리며 그 터미널이 끝난다.
        window.contentView = hostingView(workspaceID, model: model)
        // 이 창의 위치 · 크기를 그대로 이어 쓴다 — 새 이름에 저장된 프레임이 있어도 덮는다.
        if !window.setFrameAutosaveName(Self.frameName(workspaceID)) {
            NSLog("[Dure] 창 프레임 이름을 쓸 수 없다(이미 쓰는 창이 있다): \(Self.frameName(workspaceID))")
        }
        if window.frame != frame { window.setFrame(frame, display: true) }
        window.saveFrame(usingName: Self.frameName(workspaceID))

        window.title = store.workspace(workspaceID)?.name ?? ""
        trackTitle(workspaceID, token: slot.titleToken)
        window.makeKeyAndOrderFront(nil)
    }

    /// 확인 없이 닫는다(삭제 뒤 등). 페인을 먼저 끝낸다.
    func close(_ workspaceID: String) {
        guard let slot = slots[workspaceID] else { return }
        leave(slot)
        store.closeWorkspace(workspaceID)
        slot.window.close()
    }

    /// 기동 때 한 번. 마지막이 키 창이 되도록 `OpenWorkspaces.restore` 순서대로 연다.
    func restoreAtLaunch() {
        let saved = OpenWorkspaces.load(from: settings)
        let ids = OpenWorkspaces.restore(saved: saved.list, lastKey: saved.lastKey, legacy: saved.legacy,
                                         available: store.workspaces.map(\.id))
        for id in ids { open(id) }
        // 앱이 아직 활성이 아니면 `windowDidBecomeKey` 가 늦다. 저장 전에 키 창을 비워 두지 않는다.
        if let last = ids.last {
            list.becameKey(last)
            list.save(to: settings)
        }
    }

    /// 앱이 끝난다. ⌘Q 확인(`AppDelegate`)에서 사람이 종료를 고른 **뒤에만** 부른다 — 취소하면 목록이 그대로여야 한다. 이 뒤에 오는 `windowWillClose`(스파이크 — 종료 때도 창마다 온다)는 목록을 고치지 않는다.
    /// 두 번 불려도 한 번만 한다(`applicationShouldTerminate` · `willTerminate` 둘 다 부른다).
    func beginTerminating() {
        guard !list.terminating else { return }
        list.beginTerminating()
        for slot in slots.values { leave(slot) }
        list.save(to: settings)
    }

    /// 그 창에 새 워크스페이스 이름 시트를 띄운다 — 사이드바 이름 메뉴의 `새 워크스페이스…`(⌘N 도 키 창으로 여기를 부른다).
    func showNewWorkspaceSheet(in workspaceID: String) {
        guard let slot = slots[workspaceID] else { return }
        slot.window.makeKeyAndOrderFront(nil)
        slot.model.newWorkspaceRequested = true
    }

    /// ⌘N — 키 워크스페이스 창에 이름 시트. 키 창이 없으면(마지막 창을 닫은 뒤 · 감시자 창만 앞일 때) Dock 다시 열기와 같은
    /// 대상(`reopenTarget`)의 창을 열고 거기에 시트를 띄운다 — 시트를 얹을 창이 있어야 해서 작은 별도 창을 두지 않는다.
    func newWorkspaceFromMenu() {
        let target = keyWorkspaceID ?? reopenTargetID()
        guard let target else { NSSound.beep(); return }
        open(target)
        showNewWorkspaceSheet(in: target)
    }

    /// 메뉴 막대 "워크스페이스 열기" — 키 워크스페이스 창에서 고른 것으로 본다(없으면 묻지 않고 새 창).
    func chooseFromMenu(_ workspaceID: String) {
        choose(workspaceID, from: keyWorkspaceID)
    }

    /// Dock 다시 열기 · 알림 · ⌘N 이 쓰는 "다시 열 워크스페이스".
    func reopenTargetID() -> String? {
        OpenWorkspaces.reopenTarget(lastKey: list.lastKey, available: store.workspaces.map(\.id))
    }

    /// ⌘Q 확인을 시트로 띄울 창 — 키 창이고 이미 시트가 없을 때만.
    var quitSheetHost: NSWindow? {
        guard let w = NSApp.keyWindow, w.isVisible, w.attachedSheet == nil else { return nil }
        return w
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let id = workspaceID(of: sender), let slot = slots[id] else { return true }
        let running = store.runningPaneCount(in: id)
        guard running > 0 else { return true }
        // 이미 시트가 떠 있으면(확인창 · 이름 시트) 하나 더 띄우지 않는다.
        guard sender.attachedSheet == nil else { NSSound.beep(); return false }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "실행 중인 페인 \(running)개가 종료됩니다"
        alert.addButton(withTitle: "닫기").hasDestructiveAction = true
        alert.addButton(withTitle: "취소")
        alert.beginSheetModal(for: sender) { [weak self, weak slot] response in
            guard response == .alertFirstButtonReturn, let self, let slot else { return }
            // 창이 걷히기 전에 동기로 끝낸다 — 뷰 해제로 PTY 가 닫히는 길은 `onExit` 를 부르지 않아 정리가 빠진다(스펙 5절).
            self.leave(slot)
            self.store.closeWorkspace(id)
            slot.window.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = workspaceID(of: window), let slot = slots[id] else { return }
        if list.terminating {
            // 앱 종료로 닫힘 — 목록 · 프레임 이름은 그대로 둔다(다음 기동에 되살린다). 저장은 `beginTerminating` 이 했다.
            return
        }
        // 편집 중인 context.md 는 어느 쪽 닫힘이든 지금 저장한다(페인이 없던 창도).
        leave(slot)
        slots[id] = nil
        openIDs.removeAll { $0 == id }

        // 이름을 놓는다 — 닫힌 창이 늦게 해제되면 같은 워크스페이스를 다시 열 때 이름이 겹친다.
        // 자동 저장 이름을 먼저 비워야 아래 저장 · 삭제를 닫히는 창이 되덮지 않는다.
        window.setFrameAutosaveName("")
        window.delegate = nil
        let deleted = store.workspace(id) == nil
        if deleted {
            // 지운 워크스페이스의 프레임 기본값을 남기지 않는다.
            NSWindow.removeFrame(usingName: Self.frameName(id))
            list.workspaceDeleted(id)
        } else {
            window.saveFrame(usingName: Self.frameName(id))
            list.closedByPerson(id)
        }
        // 목록은 동기로 고친다 — 종료로 닫히는 창은 위 `list.terminating` 에서 이미 돌아갔다.
        // "끝나는 중" 은 `applicationShouldTerminate` 가 창이 닫히기 전에 세우므로 순서 문제가 없다.
        list.save(to: settings)

        // 나머지는 다음 차례에. 호스팅 뷰를 걷는 일 — 닫히는 도중에 화면을 해제하지 않는다.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.list.terminating else { return }
            // 대부분은 이미 끝냈다(확인 시트 · `close`). 다른 길로 닫혔을 때의 안전망 — 두 번 불러도 무해하다.
            // 호스팅 뷰를 걷기 전이라 터미널이 풀리기 전에 정리가 끝난다.
            self.store.closeWorkspace(id)
            // 터미널 뷰가 여기서 풀린다.
            window.contentView = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = workspaceID(of: window) else { return }
        list.becameKey(id)
        list.save(to: settings)
    }

    // MARK: - 내부

    static func frameName(_ workspaceID: String) -> String { "workspace-\(workspaceID)" }

    private func workspaceID(of window: NSWindow) -> String? {
        slots.first { $0.value.window === window }?.key
    }

    /// 계단식 기준 — 키 창이 우리 창이면 그것, 아니면 가장 최근에 연 창.
    private func frontWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, workspaceID(of: key) != nil { return key }
        return openIDs.last.flatMap { slots[$0]?.window }
    }

    /// 폴더 · 지도를 준비하고(예전 선택이 하던 일) 창 상태를 만든다. 창 상태는 `context.md` 를 읽어 둔다.
    private func prepareModel(_ workspaceID: String) -> WorkspaceWindowModel {
        store.openWorkspaceFolder(workspaceID)
        // 브랜치 표시가 늦지 않게 이 워크스페이스 레포만 한 번 읽는다(예전 선택 때의 `refreshAllGit` 자리).
        for repo in store.repos(in: workspaceID) { store.refreshGit(for: repo) }
        return WorkspaceWindowModel(workspaceID: workspaceID, root: store.workspacesRoot)
    }

    private func hostingView(_ workspaceID: String, model: WorkspaceWindowModel) -> NSView {
        let hosting = NSHostingView(rootView: WorkspaceWindowView(
            store: store, window: model, actions: actions(for: workspaceID)))
        // 최소 크기만 화면에서 받는다. 내용 크기로 창을 맞추게 두면 autosave 된 프레임을 덮을 수 있다.
        hosting.sizingOptions = [.minSize]
        // 사이드바 토글 같은 툴바는 SwiftUI 가 창에 올리게 두고(`.toolbars`), 제목은 관리자가 쥔다(`.title` 을 빼 — `trackTitle`).
        // 기본값에 기대지 않으려 명시한다(macOS 14).
        hosting.sceneBridgingOptions = [.toolbars]
        return hosting
    }

    /// 편집 중인 `context.md` 를 한 번만 저장한다(창마다).
    private func leave(_ slot: Slot) {
        guard !slot.left else { return }
        slot.left = true
        slot.model.saveBeforeLeaving()
    }

    /// 창 제목 = 워크스페이스 이름. 이름을 바꾸면 따라간다.
    private func trackTitle(_ workspaceID: String, token: UUID) {
        guard let slot = slots[workspaceID], slot.titleToken == token else { return }
        let name = withObservationTracking {
            store.workspace(workspaceID)?.name
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.trackTitle(workspaceID, token: token) }
        }
        if let name, slot.window.title != name { slot.window.title = name }
    }

    private func actions(for workspaceID: String) -> WorkspaceWindowActions {
        WorkspaceWindowActions(
            choose: { [weak self] id in self?.choose(id, from: workspaceID) },
            newWorkspace: { [weak self] in self?.showNewWorkspaceSheet(in: workspaceID) },
            closeThis: { [weak self] in self?.close(workspaceID) },
            isOpen: { [weak self] id in self?.isOpen(id) ?? false })
    }
}
