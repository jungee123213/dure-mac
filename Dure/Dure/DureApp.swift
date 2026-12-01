import SwiftUI

/// 진입점. 이슈 #29 — 유닛 테스트 호스트로 뜨면 앱 본체를 시작하지 않는다.
/// 본체가 뜨면 실제 DB 를 열어 마이그레이션하고, `~/.dure/events` 의 훅 이벤트를 읽고 지워 실행 중인 진짜 두레가 놓치고,
/// 워크스페이스 폴더 · 훅 shim 을 쓴다. 곳곳에 "테스트면 건너뛰기" 를 붙이지 않고 여기 한 곳에서 막는다.
@main
enum DureMain {
    static func main() {
        // Codex PreToolUse 게이트 — UI · DB 를 만들기 전에, 테스트 호스트 분기보다도 먼저.
        if CommandLine.arguments.contains(CodexGateMain.flag) { CodexGateMain.run() }
        if TestHost.isActive { TestHostApp.main() } else { DureApp.main() }
    }
}

/// 테스트 호스트 — 창도 저장소도 없다. 테스트는 `@testable import` 로 타입만 쓴다.
struct TestHostApp: App {
    var body: some Scene { Settings { EmptyView() } }
}

struct DureApp: App {
    /// 이슈 #67 · D-52 — 스토어 · 감시자 · 수집기 · 워크스페이스 창은 앱 대리자가 하나씩 쥔다.
    /// 워크스페이스 창은 AppKit `NSWindow` 라 장면이 아니다. 장면은 감시자 · 작업 흐름 둘뿐이라 감시자가 첫 장면이다.
    /// 기동 때 창이 하나도 없으면 SwiftUI 가 첫 장면을 띄우므로, 대리자가 `willFinishLaunching` 에서 워크스페이스 창을 먼저 연다(#69).
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// 앱 본체가 시작됐나(테스트가 "테스트 호스트에서는 안 뜬다" 를 확인한다).
    static private(set) var didLaunch = false

    init() {
        Self.didLaunch = true
        // F3 — 터미널을 하나라도 띄우기 전에 shim 과 훅 설정 파일이 있어야 한다.
        // 덮어쓰기라 몇 번 불려도 결과가 같고, 앱 업데이트 시 shim 이 낡은 채로 남지 않는다.
        // 실패해도 앱은 뜬다. 훅이 없으면 관측이 안 될 뿐 터미널은 정상 동작한다.
        do { try HookBridge.install() }
        catch { NSLog("[Dure] 훅 브리지 설치 실패: \(error)") }

        // F5 — 권한을 거부해도 앱은 정상 동작한다. 알림만 안 뜬다.
        Notifier.configure()
    }

    var body: some Scene {
        // 감시자는 워크스페이스에 속하지 않는다 — 별도 창(D-25 와 같은 이유: 듀얼 모니터에서 옆에 둔다).
        Window("감시자", id: "observer") {
            ObserverView(observer: appDelegate.observer)
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            // 1차에서는 탭·분할 명령을 두지 않는다 (ADR-13).
            WorkspaceCommands(windows: appDelegate.windows, store: appDelegate.store)
            ObserverCommands()
        }

        // 이슈 #40 — 배분 작업 흐름 안내. 읽기 전용.
        Window("작업 흐름", id: "workflow") {
            WorkflowGuideView()
        }
        .defaultSize(width: 720, height: 760)
    }
}

/// 이슈 #67 — ⌘N 새 워크스페이스 · 워크스페이스 열기(열린 것에 체크).
struct WorkspaceCommands: Commands {
    let windows: WorkspaceWindows
    let store: DureStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("새 워크스페이스…") { windows.newWorkspaceFromMenu() }
                .keyboardShortcut("n")
            Menu("워크스페이스 열기") {
                ForEach(store.workspaces) { w in
                    // 체크 = 열려 있음. 누르면 앞으로, 없으면 키 창에서 이 창에서 / 새 창에서 를 묻는다(D-53).
                    Toggle(w.name, isOn: Binding(get: { windows.isOpen(w.id) }, set: { _ in windows.chooseFromMenu(w.id) }))
                }
            }
        }
    }
}

struct ObserverCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("감시자") { openWindow(id: "observer") }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("작업 흐름") { openWindow(id: "workflow") }
        }
    }
}
