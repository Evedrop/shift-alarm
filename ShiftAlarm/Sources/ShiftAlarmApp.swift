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

/// 什么时候弹「已补排」的顶部提示
enum SyncAnnounce {
    case always        // 冷启动：总是给一条，让人心里有数
    case onlyChanges   // 回前台：只有真的排了新闹钟才提示
    case silent        // 改班/改设置触发的静默重排
}

struct RootView: View {
    @EnvironmentObject private var store: PlanStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var service = AlarmService.shared

    /// 每次启动只提醒一次权限，避免每次切前台都弹
    @State private var warnedAboutAuth = false
    @State private var showAuthAlert = false

    /// 顶部一次性提示
    @State private var toastText: String?
    @State private var toastToken = 0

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
            await ensureAlarmsReady(checkAuth: true, announce: .always)
        }
        // 只监听影响排班的字段，避免「写回 booked」再次触发同步
        .onChange(of: store.plan.signature) { _, _ in
            Task { await syncAlarms(announce: .silent) }
        }
        // 回到前台：顺手补排，只有真排了新闹钟才提示
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            LiveActivityManager.shared.sync(plan: store.plan)
            Task { await ensureAlarmsReady(checkAuth: true, announce: .onlyChanges) }
        }
        .onAppear {
            LiveActivityManager.shared.sync(plan: store.plan)
        }
        .overlay(alignment: .top) { toastView }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: toastText)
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

    // MARK: 顶部提示

    @ViewBuilder
    private var toastView: some View {
        if let toastText {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge.fill")
                Text(toastText)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color.black.opacity(0.85)))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .padding(.top, 10)
            .padding(.horizontal, 16)
            .transition(.move(edge: .top).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    private func showToast(_ text: String) {
        toastText = text
        toastToken += 1
        let token = toastToken
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            await MainActor.run {
                if token == toastToken { toastText = nil }
            }
        }
    }

    // MARK: 补排

    /// 打开 App / 回到前台时统一做三件事：确认授权 → 补排 → 必要时提示去设置
    private func ensureAlarmsReady(checkAuth: Bool, announce: SyncAnnounce) async {
        await service.refreshAuth()

        if checkAuth, service.auth == .unknown {
            // 首次使用会弹系统授权框；用户点允许后这里就是 .granted
            await service.requestAuth()
        }

        await syncAlarms(announce: announce)

        if service.auth != .granted, !warnedAboutAuth {
            warnedAboutAuth = true
            showAuthAlert = true
        }
    }

    private func syncAlarms(announce: SyncAnnounce) async {
        let result = await service.syncAndRecord(plan: store.plan)
        if result.booked != store.plan.booked {
            store.plan.booked = result.booked
        }

        let horizon = result.record.horizon.map { CalendarX.md($0) } ?? "—"
        switch announce {
        case .always:
            showToast(result.added > 0
                      ? "已自动补排 \(result.added) 个 · 排到 \(horizon)"
                      : "闹钟已是最新 · 排到 \(horizon)（共 \(result.record.total) 个）")
        case .onlyChanges:
            if result.added > 0 {
                showToast("已补齐 \(result.added) 个闹钟 · 排到 \(horizon)")
            }
        case .silent:
            break
        }
    }
}
