import SwiftUI
import UIKit

@main
struct ShiftAlarmApp: App {
    @StateObject private var store = PlanStore.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Color.brand)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: PlanStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var service = AlarmService.shared

    /// 每次启动只提醒一次权限，避免每次切前台都弹
    @State private var warnedAboutAuth = false
    @State private var showAuthAlert = false

    var body: some View {
        TabView {
            CalendarTab()
                .tabItem { Label("排班", systemImage: "calendar") }
            CrewsTab()
                .tabItem { Label("班组", systemImage: "square.grid.2x2") }
            RulesTab()
                .tabItem { Label("规律", systemImage: "arrow.triangle.2.circlepath") }
            AlarmsTab()
                .tabItem { Label("闹钟", systemImage: "bell") }
        }
        .task {
            await ensureAlarmsReady(checkAuth: true)
        }
        // 只监听影响排班的字段，避免「写回 booked」再次触发同步
        .onChange(of: store.plan.signature) { _, _ in
            Task { await syncAlarms() }
        }
        // 回到前台：顺手补排一次未来 30 天，避免长期不开 App 导致断档
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            LiveActivityManager.shared.sync(plan: store.plan)
            Task { await ensureAlarmsReady(checkAuth: true) }
        }
        .onAppear {
            LiveActivityManager.shared.sync(plan: store.plan)
        }
        .alert("系统闹钟权限没开", isPresented: $showAuthAlert) {
            Button("去设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("稍后再说", role: .cancel) {}
        } message: {
            Text("没有闹钟权限，班次到点不会响。去「设置 › 班表闹钟 › 闹钟」里打开即可，打开后回到 App 会自动补排。")
        }
    }

    /// 打开 App / 回到前台时统一做三件事：确认授权 → 补排 → 必要时提示去设置
    private func ensureAlarmsReady(checkAuth: Bool) async {
        await service.refreshAuth()

        if checkAuth, service.auth == .unknown {
            // 首次使用会弹系统授权框；用户点允许后这里就是 .granted
            await service.requestAuth()
        }

        await syncAlarms()

        if service.auth != .granted, !warnedAboutAuth {
            warnedAboutAuth = true
            showAuthAlert = true
        }
    }

    private func syncAlarms() async {
        let booked = await service.sync(plan: store.plan)
        if booked != store.plan.booked {
            store.plan.booked = booked
        }
    }
}
