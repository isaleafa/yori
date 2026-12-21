import SwiftUI
import UIKit
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

// MARK: - Generic Tool Models

struct AdGuardStatus: Codable, Sendable, Equatable {
    let running: Bool
    let protection_enabled: Bool
    let protection_disabled_duration: Int64?
    let protection_disabled_until: String?
    let version: String?
    let num_dns_queries: Int64?
    let num_blocked_filtering: Int64?
    let avg_processing_ms: Double?

    var blockPercent: Int {
        guard let q = num_dns_queries, q > 0, let b = num_blocked_filtering else { return 0 }
        return Int((Double(b) / Double(q) * 100.0).rounded())
    }
}

struct HostGPU: Codable, Identifiable, Sendable, Equatable {
    let index: Int
    let name: String
    let util_pct: Int
    let mem_used_mb: Int
    let mem_total_mb: Int
    let temp_c: Int
    let power_w: Double

    var id: Int { index }
    var memRatio: Double { mem_total_mb > 0 ? min(1, Double(mem_used_mb) / Double(mem_total_mb)) : 0 }
}

struct HostServiceStatus: Codable, Identifiable, Sendable, Equatable {
    let name: String
    let label: String
    let running: Bool
    let healthy: Bool
    let status: String

    var id: String { name }
}

struct HostAlert: Codable, Identifiable, Sendable, Equatable {
    let name: String
    let state: String
    let status: String

    var id: String { name }
}

struct NewAPIQuotaStatus: Codable, Sendable, Equatable, Identifiable {
    let env: String
    let account: String
    let quota: Int64
    let quota_usd: Double
    let status: String
    let updated_at: String
    let message: String

    var id: String { env }
}

struct K40ConfigResponse: Codable, Sendable, Equatable {
    struct SIM: Codable, Sendable, Equatable, Identifiable {
        let slot: Int
        let carrier_name: String
        let country_iso: String
        let subscription_id: Int
        var id: Int { slot }
    }
    let configured: Bool
    let online: Bool
    let error: String?
    let version_name: String?
    let version_code: Int?
    let capabilities: [String: Bool]?
    let sims: [SIM]?
}

struct K40WOLResponse: Decodable, Sendable {
    let ok: Bool
    let msg: String?
    let error: String?
}

struct HostStatusSnapshot: Codable, Sendable, Equatable {
    let updated_at: Int64
    let hostname: String
    let uptime_sec: Int64
    let cpu_count: Int
    let load_1: Double
    let load_5: Double
    let load_15: Double
    let mem_used_mb: Int
    let mem_total_mb: Int
    let disk_used_gb: Double
    let disk_total_gb: Double
    let disk_free_gb: Double
    let disk_pct: Double
    let gpus: [HostGPU]
    let containers_running: Int
    let services: [HostServiceStatus]
    let alerts: [HostAlert]
    var new_api_quotas: [NewAPIQuotaStatus]? = nil
}

// MARK: - Image & Memory Cache

@MainActor

// MARK: - Secondary Cache Prefetch

func prefetchSecondaryCaches(sessionGen: UInt64) async {
    func stillValid() async -> Bool {
        await AuthCoordinator.shared.isCurrent(sessionGen) && !Task.isCancelled
    }
    await withTaskGroup(of: Void.self) { group in
        group.addTask {
            guard let ag = try? await API.adguardStatus(), await stillValid() else { return }
            LocalCache.save(ag, key: "adguard-status.json")
        }
        group.addTask {
            guard let h = try? await API.hostStatus(), await stillValid() else { return }
            LocalCache.save(h, key: "host-status.json")
        }
    }
}

struct QuickActionDTO: Codable, Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let description: String
    let category: String?
    let configured: Bool
}

struct QuickActionsListResponse: Decodable, Sendable {
    let demo: Bool?
    let actions: [QuickActionDTO]
}

struct QuickActionRunResponse: Decodable, Sendable {
    let ok: Bool
    let id: String
    let message: String
}

// MARK: - Tool API

extension API {
    private static func toolPerform(_ makeRequest: @Sendable () -> URLRequest) async throws -> (Data, Int) {
        try await APIClient.perform(makeRequest)
    }

    static func quickActions() async throws -> QuickActionsListResponse {
        let url = root.appendingPathComponent("tools/quick-actions")
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 12
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(QuickActionsListResponse.self, from: data)
    }

    static func runQuickAction(id: String) async throws -> QuickActionRunResponse {
        let url = root.appendingPathComponent("tools/quick-actions/run")
        let payload = try JSONSerialization.data(withJSONObject: ["id": id])
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 15
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(QuickActionRunResponse.self, from: data)
    }

    static func adguardStatus() async throws -> AdGuardStatus {
        let url = root.appendingPathComponent("adguard/status")
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(AdGuardStatus.self, from: data)
    }

    static func setAdguardProtection(enabled: Bool, durationSec: Int = 0) async throws -> AdGuardStatus {
        let url = root.appendingPathComponent("adguard/protection")
        let payload = try JSONSerialization.data(withJSONObject: ["enabled": enabled, "duration_sec": durationSec])
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(AdGuardStatus.self, from: data)
    }

    static func hostStatus() async throws -> HostStatusSnapshot {
        let url = root.appendingPathComponent("host/status")
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(HostStatusSnapshot.self, from: data)
    }

    static func aihotResets(refresh: Bool = false) async throws -> AIHotResetsResponse {
        var components = URLComponents(url: root.appendingPathComponent("aihot/resets"), resolvingAgainstBaseURL: false)!
        if refresh {
            components.queryItems = [URLQueryItem(name: "refresh", value: "1")]
        }
        let url = components.url!
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 18
            return req
        }
        if code == 200 {
            return try JSONDecoder().decode(AIHotResetsResponse.self, from: data)
        }
        if let errObj = try? JSONDecoder().decode([String: String].self, from: data),
           let msg = errObj["error"], !msg.isEmpty {
            throw NSError(domain: "AIHotResets", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        throw URLError(.badServerResponse)
    }

    static func k40Config() async throws -> K40ConfigResponse {
        let url = root.appendingPathComponent("k40/config")
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 12
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(K40ConfigResponse.self, from: data)
    }

    static func usageSchedule() async throws -> DailyUsageSchedule {
        let url = root.appendingPathComponent("k40/usage-schedule")
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(DailyUsageSchedule.self, from: data)
    }

    static func saveUsageSchedule(enabled: Bool, hour: Int, minute: Int) async throws -> DailyUsageSchedule {
        let url = root.appendingPathComponent("k40/usage-schedule")
        let payload = try JSONSerialization.data(withJSONObject: [
            "enabled": enabled,
            "hour": hour,
            "minute": minute,
        ])
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(DailyUsageSchedule.self, from: data)
    }

    static func sendK40WOL(mac: String, ip: String, port: Int) async throws -> K40WOLResponse {
        let url = root.appendingPathComponent("k40/wol")
        var obj: [String: Any] = ["mac": mac, "port": port]
        if !ip.isEmpty { obj["ip"] = ip }
        let payload = try JSONSerialization.data(withJSONObject: obj)
        let (data, code) = try await toolPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 12
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        if let decoded = try? JSONDecoder().decode(K40WOLResponse.self, from: data) {
            if code == 200 && decoded.ok { return decoded }
            throw NSError(domain: "K40WOL", code: code, userInfo: [NSLocalizedDescriptionKey: decoded.error ?? "发送唤醒包失败"])
        }
        throw URLError(.badServerResponse)
    }
}

// MARK: - Tools Tab

// MARK: - Tools Tab

struct ToolsTab: View {
    let isActive: Bool
    let onToast: (String) -> Void
    let onUnauthorized: () -> Void

    @State private var loadedSummary = false
    @State private var adguard: AdGuardStatus?
    @State private var togglingAdguard = false
    @State private var host: HostStatusSnapshot?
    @State private var aihotResets: AIHotResetsResponse?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sectionHeader("网络与服务器")

                    VStack(spacing: 10) {
                        adguardCard

                        NavigationLink {
                            HostStatusView(initial: host, onUnauthorized: onUnauthorized) { updated in
                                host = updated
                            }
                        } label: {
                            let hasHostWarn = (host?.alerts.isEmpty == false) || (host?.new_api_quotas?.contains { $0.status == "error" } == true)
                            toolWideRow(
                                icon: "server.rack",
                                color: hasHostWarn ? .orange : .green,
                                title: "主机与 API 状态",
                                subtitle: hostSubtitle
                            )
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            AIHotResetsView(initial: aihotResets, onUnauthorized: onUnauthorized) { updated in
                                aihotResets = updated
                            }
                        } label: {
                            aihotResetsEntryRow
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            K40RemoteView(onToast: onToast, onUnauthorized: onUnauthorized)
                        } label: {
                            toolWideRow(
                                icon: "iphone.radiowaves.left.and.right",
                                color: .teal,
                                title: "备用机远控与状态",
                                subtitle: "电池温度/电压、SIM 信息、能力开关与 WoL 唤醒"
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    sectionHeader("效率与 DIY 扩展")

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        NavigationLink {
                            QuickActionsView(onToast: onToast, onUnauthorized: onUnauthorized)
                        } label: {
                            toolGridCard(icon: "bolt.circle.fill", color: StationTheme.accent, title: "快捷动作 (DIY)", subtitle: "自定义 Webhook 插件示例")
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            ImageWashView(onToast: onToast)
                        } label: {
                            toolGridCard(icon: "sparkles.rectangle.stack", color: .pink, title: "一键洗图", subtitle: "本地去 EXIF/GPS/XMP")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(StationTheme.pageBackground)
            .navigationTitle("工具")
            .task(id: isActive) {
                guard isActive else { return }
                if !loadedSummary {
                    async let cachedAdguard = LocalCache.loadAsync(AdGuardStatus.self, key: "adguard-status.json")
                    async let cachedHost = LocalCache.loadAsync(HostStatusSnapshot.self, key: "host-status.json")
                    async let cachedAIHot = LocalCache.loadAsync(AIHotResetsResponse.self, key: "aihot-resets.json")
                    adguard = await cachedAdguard
                    host = await cachedHost
                    aihotResets = await cachedAIHot
                    loadedSummary = true
                }
                await loadSummary()
            }
            .refreshable {
                await loadSummary()
            }
        }
    }

    private var hostSubtitle: String {
        guard let h = host else { return "GPU 显存、Docker 容器与 API 配额" }
        let usedGB = Double(h.gpus.reduce(0) { $0 + $1.mem_used_mb }) / 1024.0
        let totalGB = Double(h.gpus.reduce(0) { $0 + $1.mem_total_mb }) / 1024.0
        var parts = [
            String(format: "显存 %.0f/%.0f GB", usedGB, totalGB),
            "\(h.containers_running) 容器",
        ]
        if let quotas = h.new_api_quotas,
           let prod = quotas.first(where: { $0.env.lowercased() == "prod" && ($0.status == "healthy" || $0.status == "refilled") }) {
            parts.append(String(format: "API $%.0f", prod.quota_usd))
        }
        if !h.alerts.isEmpty {
            parts.append("\(h.alerts.count) 异常")
        }
        return parts.joined(separator: " · ")
    }

    private var aihotResetsEntryRow: some View {
        let agents = aihotResets?.agents ?? []
        let pendingAgents = agents.filter { $0.pending_count > 0 }
        let outageAgents = agents.filter { $0.outage != nil && ($0.outage?.recovered_at ?? "").isEmpty }
        let pendingTotal = agents.reduce(0) { $0 + $1.pending_count }
        let hasAlert = !pendingAgents.isEmpty || !outageAgents.isEmpty
        let tint: Color = !outageAgents.isEmpty ? .red : (pendingTotal > 0 ? .orange : .indigo)

        let badgeText: String? = {
            if pendingTotal > 0 { return "\(pendingTotal) 条待落地" }
            if !outageAgents.isEmpty { return "服务异常" }
            return nil
        }()

        let subtitle: String = {
            guard !agents.isEmpty else { return "Codex · Antigravity · Claude · Grok Bot · MiniMax" }
            if !pendingAgents.isEmpty {
                let names = pendingAgents.map(\.name).joined(separator: "、")
                return "\(names) 有重置预告 · 共监控 \(agents.count) 个 Agent"
            }
            if !outageAgents.isEmpty {
                let names = outageAgents.map(\.name).joined(separator: "、")
                return "\(names) 有故障通告 · 点击查看详情"
            }
            let recent = agents
                .compactMap { ag -> (String, String)? in
                    guard let date = AIHotResetFormat.shortMonthDay(ag.latest_confirmed_at) else { return nil }
                    return (ag.name, date)
                }
                .prefix(2)
                .map { "\($0.0) \($0.1)" }
                .joined(separator: " · ")
            return recent.isEmpty ? "共监控 \(agents.count) 个 Agent · 暂无近期记录" : "最近重置：\(recent) · 共 \(agents.count) 个"
        }()

        return HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Agent 额度重置监控")
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    if let badgeText {
                        Text(badgeText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tint.opacity(0.14), in: Capsule())
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(hasAlert ? tint : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(hasAlert ? tint.opacity(0.45) : StationTheme.cardBorder, lineWidth: 1)
        )
    }

    private var adguardCard: some View {
        let enabled = adguard?.protection_enabled ?? true
        let tint: Color = enabled ? StationTheme.accent : .orange
        return HStack(spacing: 12) {
            Image(systemName: enabled ? "shield.lefthalf.filled.badge.checkmark" : "shield.slash.fill")
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("AdGuard 拦截")
                        .font(.subheadline.bold())
                    if let ag = adguard {
                        Text(ag.protection_enabled ? "已开启" : "已暂停")
                            .font(.caption2.bold())
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tint.opacity(0.14), in: Capsule())
                    }
                }
                Text(adguardSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
            if togglingAdguard {
                ProgressView().scaleEffect(0.8)
            } else if let ag = adguard, !ag.protection_enabled {
                Button("恢复") {
                    Task { await toggleAdguard(enabled: true, durationSec: 0) }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(StationTheme.accent, in: Capsule())
                .buttonStyle(.plain)
            } else {
                Menu {
                    Button("暂停 5 分钟") { Task { await toggleAdguard(enabled: false, durationSec: 300) } }
                    Button("暂停 15 分钟") { Task { await toggleAdguard(enabled: false, durationSec: 900) } }
                    Button("暂停 1 小时") { Task { await toggleAdguard(enabled: false, durationSec: 3600) } }
                } label: {
                    Text("暂停 5 分钟")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                } primaryAction: {
                    Task { await toggleAdguard(enabled: false, durationSec: 300) }
                }
            }
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
    }

    private var adguardSubtitle: String {
        guard let ag = adguard else { return "私有 DoH 去广告 · 读取中…" }
        if !ag.protection_enabled, let ms = ag.protection_disabled_duration, ms > 0 {
            let mins = max(1, Int((Double(ms) / 60000.0).rounded()))
            return "暂停中（约 \(mins) 分钟后自动恢复）"
        }
        let q = ag.num_dns_queries ?? 0
        let b = ag.num_blocked_filtering ?? 0
        return "查询 \(q) · 拦截 \(b) (\(ag.blockPercent)%)"
    }

    private func toggleAdguard(enabled: Bool, durationSec: Int) async {
        guard !togglingAdguard else { return }
        togglingAdguard = true
        defer { togglingAdguard = false }
        do {
            adguard = try await API.setAdguardProtection(enabled: enabled, durationSec: durationSec)
            Haptics.soft(0.45)
            onToast(enabled ? "AdGuard 拦截已恢复" : "AdGuard 已暂停 \(durationSec / 60) 分钟")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("AdGuard 切换失败")
        }
    }

    private func loadSummary() async {
        let authGen = await AuthCoordinator.shared.currentGeneration()
        async let agTask: Result<AdGuardStatus, Error> = {
            do { return .success(try await API.adguardStatus()) } catch { return .failure(error) }
        }()
        async let hostTask: Result<HostStatusSnapshot, Error> = {
            do { return .success(try await API.hostStatus()) } catch { return .failure(error) }
        }()
        async let aihotTask: Result<AIHotResetsResponse, Error> = {
            do { return .success(try await API.aihotResets()) } catch { return .failure(error) }
        }()
        let (agRes, hRes, aihotRes) = await (agTask, hostTask, aihotTask)
        guard await AuthCoordinator.shared.isCurrent(authGen), !Task.isCancelled else { return }

        func failureError<T>(_ res: Result<T, Error>) -> Error? {
            if case .failure(let err) = res { return err }
            return nil
        }
        let errors: [Error] = [failureError(agRes), failureError(hRes), failureError(aihotRes)].compactMap { $0 }
        if errors.contains(where: { ($0 as? URLError)?.code == .userAuthenticationRequired }) {
            onUnauthorized()
            return
        }

        if case .success(let ag) = agRes {
            adguard = ag
            LocalCache.saveAsync(ag, key: "adguard-status.json")
        }
        if case .success(let h) = hRes {
            host = h
            LocalCache.saveAsync(h, key: "host-status.json")
        }
        if case .success(let ar) = aihotRes {
            aihotResets = ar
            LocalCache.saveAsync(ar, key: "aihot-resets.json")
        }
        loadedSummary = true
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.bold())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func toolWideRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 40, height: 40)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
    }

    private func toolGridCard(icon: String, color: Color, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 38, height: 38)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
    }
}

// MARK: - DIY Example: Quick Actions View

struct QuickActionsView: View {
    let onToast: (String) -> Void
    let onUnauthorized: () -> Void

    @State private var actions: [QuickActionDTO] = []
    @State private var loading = false
    @State private var runningID: String?
    @State private var errorText = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if loading && actions.isEmpty {
                    ProgressView().padding(.top, 40)
                } else if !errorText.isEmpty {
                    Text(errorText).font(.footnote).foregroundStyle(.red).padding()
                } else {
                    ForEach(actions) { action in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(action.title).font(.subheadline.bold())
                                    if let cat = action.category, !cat.isEmpty {
                                        Text(cat)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(StationTheme.fieldBackground, in: Capsule())
                                    }
                                }
                                Text(action.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                Task { await run(action) }
                            } label: {
                                Text(runningID == action.id ? "执行中" : "执行")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(StationTheme.accent, in: Capsule())
                            }
                            .disabled(runningID != nil)
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
                    }
                }
            }
            .padding(16)
        }
        .background(StationTheme.pageBackground)
        .navigationTitle("快捷动作 (DIY)")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            actions = try await API.quickActions().actions
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            errorText = "加载快捷动作失败"
        }
    }

    private func run(_ action: QuickActionDTO) async {
        runningID = action.id
        defer { runningID = nil }
        do {
            let res = try await API.runQuickAction(id: action.id)
            Haptics.soft(0.45)
            onToast(res.message)
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("触发失败")
        }
    }
}

struct HostStatusView: View {
    let initial: HostStatusSnapshot?
    let onUnauthorized: () -> Void
    let onUpdated: (HostStatusSnapshot) -> Void

    @State private var snap: HostStatusSnapshot?
    @State private var loading = false
    @State private var errorText = ""

    init(initial: HostStatusSnapshot?, onUnauthorized: @escaping () -> Void, onUpdated: @escaping (HostStatusSnapshot) -> Void) {
        self.initial = initial
        self.onUnauthorized = onUnauthorized
        self.onUpdated = onUpdated
        _snap = State(initialValue: initial)
    }

    var body: some View {
        List {
            if loading && snap == nil {
                ProgressView("读取 主机 状态…").frame(maxWidth: .infinity).padding(.vertical, 40).listRowBackground(Color.clear)
            } else if !errorText.isEmpty && snap == nil {
                ContentUnavailableView("无法读取状态", systemImage: "server.rack", description: Text(errorText)).listRowBackground(Color.clear)
            } else if let s = snap {
                if !s.alerts.isEmpty {
                    Section("异常容器（\(s.alerts.count)）") {
                        ForEach(s.alerts) { a in
                            HStack(spacing: 10) {
                                Circle().fill(Color.orange).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.name).font(.subheadline.weight(.medium))
                                    Text(a.status).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("主机概览（\(s.hostname)）") {
                    metricRow(
                        title: "CPU 负载",
                        value: String(format: "%.2f / %.2f / %.2f（%d 核）", s.load_1, s.load_5, s.load_15, s.cpu_count),
                        ratio: s.cpu_count > 0 ? min(1, s.load_1 / Double(s.cpu_count)) : 0
                    )
                    metricRow(
                        title: "内存",
                        value: String(format: "%.1f / %.0f GB", Double(s.mem_used_mb) / 1024.0, Double(s.mem_total_mb) / 1024.0),
                        ratio: s.mem_total_mb > 0 ? min(1, Double(s.mem_used_mb) / Double(s.mem_total_mb)) : 0
                    )
                    metricRow(
                        title: "根目录磁盘",
                        value: String(format: "%.0f / %.0f GB（余 %.0f GB）", s.disk_used_gb, s.disk_total_gb, s.disk_free_gb),
                        ratio: min(1, s.disk_pct / 100.0)
                    )
                    HStack {
                        Text("运行时间 / 容器").font(.subheadline)
                        Spacer()
                        Text("\(formatUptime(s.uptime_sec)) · \(s.containers_running) 运行中")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Section("GPU（\(s.gpus.count)× RTX 主机）") {
                    ForEach(s.gpus) { gpu in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("GPU \(gpu.index)")
                                    .font(.subheadline.bold().monospacedDigit())
                                Text(String(format: "%.1f / %.1f GB", Double(gpu.mem_used_mb) / 1024.0, Double(gpu.mem_total_mb) / 1024.0))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(gpu.util_pct)% · \(gpu.temp_c)°C · \(Int(gpu.power_w.rounded()))W")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: gpu.memRatio)
                                .tint(ratioColor(gpu.memRatio))
                        }
                        .padding(.vertical, 3)
                    }
                }

                if let quotas = s.new_api_quotas, !quotas.isEmpty {
                    Section("New API 配额") {
                        ForEach(quotas) { q in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(q.status == "healthy" || q.status == "refilled" ? Color.green : (q.status == "error" ? Color.orange : Color.secondary))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(q.env.uppercased())
                                            .font(.subheadline.bold())
                                        if !q.account.isEmpty {
                                            Text(q.account)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(q.updated_at.isEmpty ? q.message : "\(q.message) · \(q.updated_at)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if q.status == "healthy" || q.status == "refilled" {
                                    Text(String(format: "$%.2f", q.quota_usd))
                                        .font(.subheadline.bold().monospacedDigit())
                                        .foregroundStyle(.primary)
                                } else {
                                    Text(q.status == "idle" ? "空闲" : "—")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("核心服务") {
                    ForEach(s.services) { svc in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(svc.healthy ? Color.green : (svc.running ? Color.orange : Color.red))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(svc.label).font(.subheadline)
                                Text(svc.status).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    let age = max(0, Int(Date().timeIntervalSince1970) - Int(s.updated_at))
                    Text("更新于 \(age) 秒前")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle("主机 状态")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            let fetched = try await API.hostStatus()
            snap = fetched
            LocalCache.saveAsync(fetched, key: "host-status.json")
            onUpdated(fetched)
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            errorText = "无法读取 主机 状态快照"
        }
    }

    private func metricRow(title: String, value: String, ratio: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(value).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: ratio).tint(ratioColor(ratio))
        }
        .padding(.vertical, 2)
    }

    private func ratioColor(_ r: Double) -> Color {
        if r >= 0.85 { return .red }
        if r >= 0.65 { return .orange }
        return StationTheme.accent
    }

    private func formatUptime(_ sec: Int64) -> String {
        let days = sec / 86400
        let hours = (sec % 86400) / 3600
        if days > 0 { return "\(days)天\(hours)时" }
        let mins = (sec % 3600) / 60
        return "\(hours)时\(mins)分"
    }
}

// MARK: - Helpers

private func masked(_ value: String, revealed: Bool) -> String {
    revealed ? value : "••••"
}

private func nonEmpty(_ value: String?, fallback: String) -> String {
    let t = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? fallback : t
}

private func summaryBox(title: String, value: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption).foregroundStyle(.secondary)
        Text(value).font(.title2.bold().monospacedDigit()).foregroundStyle(color)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
}

private enum ChinaDateFormatters {
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return value
    }()

    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

private func chinaWeekdayString(_ date: Date) -> String {
    let cal = ChinaDateFormatters.calendar
    let wd = cal.component(.weekday, from: date) // 1 = Sun, 2 = Mon, ..., 7 = Sat
    let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    return (wd >= 1 && wd <= 7) ? names[wd] : ""
}

private func chinaTimeHHMM(_ date: Date) -> String {
    ChinaDateFormatters.time.string(from: date)
}

private func chinaDateString(_ date: Date) -> String {
    ChinaDateFormatters.date.string(from: date)
}

private func chinaMonthString(_ date: Date) -> String {
    String(chinaDateString(date).prefix(7))
}

private func shiftMonth(_ ym: String, by delta: Int) -> String {
    let parts = ym.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 2 else { return chinaMonthString(Date()) }
    var comps = DateComponents()
    comps.year = parts[0]
    comps.month = parts[1]
    comps.day = 15
    let cal = ChinaDateFormatters.calendar
    guard let base = cal.date(from: comps), let shifted = cal.date(byAdding: .month, value: delta, to: base) else {
        return ym
    }
    return chinaMonthString(shifted)
}

struct K40RemoteView: View {
    let onToast: (String) -> Void
    let onUnauthorized: () -> Void

    @AppStorage("k40LastWolMAC") private var wolMAC = ""
    @AppStorage("k40LastWolIP") private var wolIP = ""
    @State private var wolPort = "9"
    @State private var battery: K40BatteryStatus?
    @State private var config: K40ConfigResponse?
    @State private var loading = false
    @State private var sendingWOL = false

    private let capabilityLabels: [(key: String, label: String)] = [
        ("sms_send", "发短信"),
        ("sms_query", "查短信"),
        ("call_query", "查通话"),
        ("battery_query", "查电量"),
        ("wol", "WoL 唤醒"),
        ("contact_query", "查联系人"),
        ("contact_add", "加联系人"),
        ("location", "定位"),
        ("clone", "配置克隆"),
    ]

    var body: some View {
        List {
            Section("电池与供电") {
                if loading && battery == nil {
                    ProgressView("读取 K40 状态…").frame(maxWidth: .infinity)
                } else if let b = battery, b.online, let info = b.data {
                    kvRow("电量", info.level ?? "—")
                    kvRow("充电状态", info.status ?? "—")
                    kvRow("供电方式", info.plugged ?? "—")
                    kvRow("电池温度", info.temperature ?? "—")
                    kvRow("电池电压", info.voltage ?? "—")
                    if let h = info.health, !h.isEmpty {
                        kvRow("健康状态", h)
                    }
                } else {
                    Text(battery?.error ?? "K40 暂未连上隧道")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Section("SIM 与客户端") {
                if let c = config, c.online {
                    if let v = c.version_name, !v.isEmpty {
                        kvRow("SmsForwarder", "v\(v)")
                    }
                    if let sims = c.sims, !sims.isEmpty {
                        ForEach(sims) { sim in
                            kvRow("卡 \(sim.slot)", "\(sim.carrier_name)（\(sim.country_iso.uppercased())）")
                        }
                    }
                    if let caps = c.capabilities {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                            ForEach(capabilityLabels, id: \.key) { item in
                                let on = caps[item.key] == true
                                HStack(spacing: 4) {
                                    Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(on ? Color.green : Color.secondary)
                                    Text(item.label)
                                        .font(.caption2)
                                        .foregroundStyle(on ? Color.primary : Color.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background((on ? Color.green : Color.secondary).opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } else if let err = config?.error {
                    Text(err).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("下拉刷新读取设备配置").font(.subheadline).foregroundStyle(.secondary)
                }
            }

            Section("局域网远程唤醒（WoL）") {
                TextField("MAC 地址（AA:BB:CC:DD:EE:FF）", text: $wolMAC)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.subheadline.monospaced())
                TextField("目标/广播 IP（可选，如 192.168.10.255）", text: $wolIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .font(.subheadline.monospaced())
                TextField("端口（默认 9）", text: $wolPort)
                    .keyboardType(.numberPad)
                    .font(.subheadline.monospacedDigit())
                Button {
                    Task { await sendWOL() }
                } label: {
                    HStack {
                        Spacer()
                        if sendingWOL {
                            ProgressView().padding(.trailing, 6)
                        } else {
                            Image(systemName: "power")
                        }
                        Text(sendingWOL ? "发送中…" : "发送 WoL 唤醒包")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(sendingWOL || wolMAC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            DailyUsageScheduleSection(onToast: onToast, onUnauthorized: onUnauthorized)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle("K40 远控与状态")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func kvRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.subheadline)
            Spacer()
            Text(v).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        async let bTask: K40BatteryStatus? = { try? await API.k40Battery() }()
        do {
            let c = try await API.k40Config()
            config = c
            battery = await bTask
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            battery = await bTask
        }
    }

    private func sendWOL() async {
        let mac = wolMAC.trimmingCharacters(in: .whitespacesAndNewlines)
        let ip = wolIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(wolPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 9
        sendingWOL = true
        defer { sendingWOL = false }
        do {
            let res = try await API.sendK40WOL(mac: mac, ip: ip, port: port)
            onToast(res.msg ?? "已发送 WoL 唤醒包")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast(error.localizedDescription)
        }
    }
}

// MARK: - Local Image Metadata Washer

struct WashedImageItem: Identifiable {
    let id = UUID()
    let originalName: String
    let originalBytes: Int
    let cleanedBytes: Int
    let strippedGroups: [String]
    let preview: UIImage
    let fileURL: URL
}

struct ImageWashView: View {
    let onToast: (String) -> Void

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var results: [WashedImageItem] = []
    @State private var processing = false
    @State private var savedIDs: Set<UUID> = []
    @State private var processingTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 12, matching: .images) {
                    HStack(spacing: 10) {
                        Image(systemName: "photo.badge.plus")
                            .font(.title3)
                            .foregroundStyle(StationTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("选择图片一键洗图")
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)
                            Text("纯本地剥离 EXIF / GPS / TIFF / IPTC / XMP，不上传服务器")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .disabled(processing)
            }

            if !results.isEmpty {
                Section("处理结果（\(results.count) 张）") {
                    ForEach(results) { item in
                        HStack(spacing: 12) {
                            Image(uiImage: item.preview)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.strippedGroups.isEmpty ? "原图已无敏感元数据" : "已清除：\(item.strippedGroups.joined(separator: " / "))")
                                    .font(.caption.bold())
                                    .foregroundStyle(item.strippedGroups.isEmpty ? Color.secondary : Color.green)
                                Text("\(formatBytes(item.originalBytes)) → \(formatBytes(item.cleanedBytes))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Button {
                                        Task { await saveToPhotos(item) }
                                    } label: {
                                        Label(savedIDs.contains(item.id) ? "已存相册" : "存回相册", systemImage: savedIDs.contains(item.id) ? "checkmark.circle.fill" : "square.and.arrow.down")
                                            .font(.caption2.bold())
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .tint(savedIDs.contains(item.id) ? .green : StationTheme.accent)

                                    ShareLink(item: item.fileURL) {
                                        Label("分享", systemImage: "square.and.arrow.up")
                                            .font(.caption2.bold())
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle("一键洗图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !results.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") {
                        clearTempFiles()
                        results = []
                        savedIDs = []
                    }
                }
            }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            processingTask?.cancel()
            processingTask = Task { await process(items) }
        }
        .onDisappear {
            processingTask?.cancel()
            clearTempFiles()
        }
    }

    private func clearTempFiles() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yori-wash", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    private func process(_ items: [PhotosPickerItem]) async {
        processing = true
        clearTempFiles()
        results = []
        savedIDs = []
        defer {
            processing = false
            pickerItems = []
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yori-wash", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var out: [WashedImageItem] = []
        for (idx, item) in items.enumerated() {
            if Task.isCancelled { return }
            guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
            if Task.isCancelled { return }
            guard let output = await Task.detached(priority: .userInitiated, operation: {
                YoriAsyncImageProcessor.process(raw)
            }).value,
            let preview = UIImage(data: output.previewData) else { continue }
            if Task.isCancelled { return }
            let fileURL = dir.appendingPathComponent("clean-\(idx + 1).jpg")
            do {
                try output.cleanedData.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                out.append(WashedImageItem(
                    originalName: "photo-\(idx + 1).jpg",
                    originalBytes: raw.count,
                    cleanedBytes: output.cleanedData.count,
                    strippedGroups: output.metadataGroups,
                    preview: preview,
                    fileURL: fileURL
                ))
            } catch {
                continue
            }
        }
        guard !Task.isCancelled else { return }
        results = out
        if out.isEmpty {
            onToast("未能读取所选图片")
        } else {
            onToast("已本地清洗 \(out.count) 张图片")
        }
    }

    private func saveToPhotos(_ item: WashedImageItem) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            onToast("请在系统设置中允许 Yori 添加照片到相册")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: item.fileURL)
            }
            savedIDs.insert(item.id)
            onToast("已保存到系统相册")
        } catch {
            onToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func formatBytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}


// MARK: - AIHOT Agent Reset Monitor

struct AIHotResetsResponse: Codable, Sendable, Equatable {
    let fetched_at: Int64
    let stale: Bool
    let source_url: String
    let agents: [AIHotAgentSummary]
}

struct AIHotAgentSummary: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let page_url: String
    let checked_at: String?
    let monitor_status: String?
    let total_count: Int
    let pending_count: Int
    let outage: AIHotOutageView?
    let latest_confirmed_at: String?
    let latest_confirmed_title: String?
    let events: [AIHotEventView]
    let error: String?
}

struct AIHotOutageView: Codable, Sendable, Equatable {
    let author: String?
    let published_at: String?
    let text: String?
    let recovered_at: String?
    let reset_event_id: String?
    let url: String?
}

struct AIHotEventView: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let status: String
    let label: String
    let title: String
    let scope: String?
    let schedule_label: String?
    let estimate_label: String?
    let estimate_reason: String?
    let confirmed_at: String?
    let occurred_on: String?
    let updated_at: String?
    let url: String?
    let post_author: String?
    let post_stage: String?
    let post_text: String?
    let post_url: String?
    let post_time: String?
}

@MainActor
enum AIHotResetFormat {
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let dateOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let mdTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()
    private static let mdOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "MM/dd"
        return f
    }()
    private static let hmOnly: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func parseDate(_ raw: String?) -> (date: Date, dateOnly: Bool)? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let d = isoFrac.date(from: s) ?? isoPlain.date(from: s) {
            return (d, false)
        }
        if s.count == 10, let d = dateOnly.date(from: s) {
            return (d, true)
        }
        return nil
    }

    static func shortMonthDay(_ raw: String?) -> String? {
        guard let parsed = parseDate(raw) else { return nil }
        return mdOnly.string(from: parsed.date)
    }

    static func displayTime(_ raw: String?) -> String {
        guard let parsed = parseDate(raw) else { return raw ?? "" }
        return parsed.dateOnly ? mdOnly.string(from: parsed.date) : mdTime.string(from: parsed.date)
    }

    static func relativeDays(_ raw: String?) -> String? {
        guard let parsed = parseDate(raw) else { return nil }
        let cal = Calendar(identifier: .gregorian)
        var tzCal = cal
        tzCal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let start = tzCal.startOfDay(for: parsed.date)
        let today = tzCal.startOfDay(for: Date())
        let days = tzCal.dateComponents([.day], from: start, to: today).day ?? 0
        if days <= 0 { return "今天" }
        if days == 1 { return "昨天" }
        return "\(days) 天前"
    }

    static func fetchedClock(_ unix: Int64) -> String {
        guard unix > 0 else { return "" }
        return hmOnly.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    static func statusMeta(_ status: String) -> (text: String, color: Color) {
        switch status {
        case "announced": return ("预告待落地", .orange)
        case "in_progress": return ("发放中", .orange)
        case "expired_unconfirmed": return ("已过窗口待确认", .orange)
        case "likely_completed": return ("大概率已落地", .teal)
        case "confirmed": return ("已确认", .green)
        default: return (status.isEmpty ? "记录" : status, .secondary)
        }
    }

    static func isPending(_ status: String) -> Bool {
        status == "announced" || status == "in_progress" || status == "expired_unconfirmed"
    }
}

struct AIHotResetsView: View {
    let initial: AIHotResetsResponse?
    let onUnauthorized: () -> Void
    let onUpdate: (AIHotResetsResponse) -> Void

    @Environment(\.openURL) private var openURL
    @State private var snapshot: AIHotResetsResponse?
    @State private var selectedAgentID: String = "all"
    @State private var loading = false
    @State private var errorMessage: String?

    init(initial: AIHotResetsResponse?, onUnauthorized: @escaping () -> Void, onUpdate: @escaping (AIHotResetsResponse) -> Void) {
        self.initial = initial
        self.onUnauthorized = onUnauthorized
        self.onUpdate = onUpdate
        _snapshot = State(initialValue: initial)
    }

    private var agents: [AIHotAgentSummary] {
        snapshot?.agents ?? []
    }

    private var activeHighlights: [(agent: AIHotAgentSummary, event: AIHotEventView)] {
        agents.flatMap { ag in
            ag.events.filter { AIHotResetFormat.isPending($0.status) }.map { (ag, $0) }
        }
    }

    private var activeOutages: [(agent: AIHotAgentSummary, outage: AIHotOutageView)] {
        agents.compactMap { ag in
            guard let outage = ag.outage else { return nil }
            return (ag, outage)
        }
    }

    private var selectedAgent: AIHotAgentSummary? {
        guard selectedAgentID != "all" else { return nil }
        return agents.first { $0.id == selectedAgentID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !agents.isEmpty {
                    agentFilterBar
                }

                if let err = errorMessage, agents.isEmpty {
                    errorBanner(err)
                } else if agents.isEmpty && loading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在同步 AIHOT 额度重置监控…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                } else if let err = errorMessage {
                    errorBanner(err)
                }

                if selectedAgentID == "all" {
                    overviewContent
                } else if let agent = selectedAgent {
                    singleAgentContent(agent)
                }

                if let snap = snapshot {
                    footerBar(snap)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .background(StationTheme.pageBackground)
        .navigationTitle("Agent 额度重置监控")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await reload(force: true) }
                } label: {
                    if loading {
                        ProgressView().scaleEffect(0.85)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(loading)
            }
        }
        .task {
            if snapshot == nil {
                snapshot = await LocalCache.loadAsync(AIHotResetsResponse.self, key: "aihot-resets.json")
            }
            await reload(force: false)
        }
        .refreshable {
            await reload(force: true)
        }
    }

    private var agentFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(id: "all", label: "全部 (\(agents.count))", hasAlert: !activeHighlights.isEmpty || !activeOutages.isEmpty)
                ForEach(agents) { ag in
                    filterChip(id: ag.id, label: ag.name, hasAlert: ag.pending_count > 0 || ag.outage != nil)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(id: String, label: String, hasAlert: Bool) -> some View {
        let active = selectedAgentID == id
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedAgentID = id
            }
            Haptics.soft(0.35)
        } label: {
            HStack(spacing: 6) {
                if hasAlert {
                    Circle()
                        .fill(active ? Color.white : Color.orange)
                        .frame(width: 7, height: 7)
                }
                Text(label)
                    .font(.subheadline.weight(active ? .semibold : .medium))
            }
            .foregroundStyle(active ? .white : .primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(
                active ? StationTheme.accent : StationTheme.cardBackground,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(active ? Color.clear : StationTheme.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var overviewContent: some View {
        if !activeOutages.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("近期服务异常提示")
                ForEach(activeOutages, id: \.agent.id) { item in
                    outageCard(agent: item.agent, outage: item.outage, showAgentBadge: true)
                }
            }
        }

        if !activeHighlights.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("待落地预告")
                ForEach(activeHighlights, id: \.event.id) { pair in
                    eventCard(agent: pair.agent, event: pair.event, showAgentBadge: true)
                }
            }
        }

        if !agents.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("全部 Agent 状态")
                VStack(spacing: 0) {
                    ForEach(Array(agents.enumerated()), id: \.element.id) { idx, ag in
                        if idx > 0 {
                            Divider().padding(.leading, 16)
                        }
                        agentOverviewRow(ag)
                    }
                }
                .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
            }
        }
    }

    private func agentOverviewRow(_ ag: AIHotAgentSummary) -> some View {
        let pendingEvent = ag.events.first { AIHotResetFormat.isPending($0.status) }
        let badgeMeta: (String, Color) = {
            if let outage = ag.outage, (outage.recovered_at ?? "").isEmpty {
                return ("服务异常", .red)
            }
            if let ev = pendingEvent {
                return AIHotResetFormat.statusMeta(ev.status)
            }
            if let rel = AIHotResetFormat.relativeDays(ag.latest_confirmed_at) {
                return (rel, .green)
            }
            return ("暂无记录", .secondary)
        }()

        let detailLine: String = {
            if let ev = pendingEvent {
                if let est = ev.estimate_label, !est.isEmpty { return est }
                if let sch = ev.schedule_label, !sch.isEmpty { return sch }
                return ev.title
            }
            if let latest = ag.latest_confirmed_at, !latest.isEmpty {
                let timeStr = AIHotResetFormat.displayTime(latest)
                return "上次确认：\(timeStr) · 累计 \(ag.total_count) 次"
            }
            if let err = ag.error, !err.isEmpty {
                return err
            }
            return "累计 \(ag.total_count) 次记录"
        }()

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedAgentID = ag.id
            }
            Haptics.soft(0.35)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(ag.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(badgeMeta.0)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(badgeMeta.1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(badgeMeta.1.opacity(0.14), in: Capsule())
                    }
                    Text(detailLine)
                        .font(.subheadline)
                        .foregroundStyle(pendingEvent != nil ? .orange : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func singleAgentContent(_ ag: AIHotAgentSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ag.name)
                        .font(.title3.bold())
                    if let latest = ag.latest_confirmed_at, !latest.isEmpty {
                        let rel = AIHotResetFormat.relativeDays(latest) ?? ""
                        Text("上次确认：\(AIHotResetFormat.displayTime(latest))\(rel.isEmpty ? "" : "（\(rel)）")")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("暂无已确认重置记录")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text("历史累计 \(ag.total_count) 次\(ag.checked_at.map { " · AIHOT 扫描于 \(AIHotResetFormat.displayTime($0))" } ?? "")")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let url = URL(string: ag.page_url) {
                    Button {
                        openURL(url)
                    } label: {
                        Label("AIHOT 原页", systemImage: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(StationTheme.accent)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(StationTheme.accent.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let err = ag.error, !err.isEmpty {
                Text("本次刷新提示：\(err)")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))

        if let outage = ag.outage {
            outageCard(agent: ag, outage: outage, showAgentBadge: false)
        }

        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("近期重置记录")
            if ag.events.isEmpty {
                Text("暂无公开重置记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(ag.events) { ev in
                    eventCard(agent: ag, event: ev, showAgentBadge: false)
                }
            }
        }
    }

    private func outageCard(agent: AIHotAgentSummary, outage: AIHotOutageView, showAgentBadge: Bool) -> some View {
        let recovered = !(outage.recovered_at ?? "").isEmpty
        let tint: Color = recovered ? .teal : .red
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if showAgentBadge {
                    Text(agent.name)
                        .font(.subheadline.bold())
                }
                Text(recovered ? "故障已恢复" : "公开故障确认")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.15), in: Capsule())
                Spacer()
                if let pub = outage.published_at, !pub.isEmpty {
                    Text(AIHotResetFormat.displayTime(pub))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let text = outage.text, !text.isEmpty {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
            if let urlStr = outage.url, let url = URL(string: urlStr) {
                Button {
                    openURL(url)
                } label: {
                    Label("查看原帖", systemImage: "arrow.up.right.square")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(StationTheme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 1))
    }

    private func eventCard(agent: AIHotAgentSummary, event: AIHotEventView, showAgentBadge: Bool) -> some View {
        let meta = AIHotResetFormat.statusMeta(event.status)
        let isPending = AIHotResetFormat.isPending(event.status)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if showAgentBadge {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedAgentID = agent.id
                        }
                    } label: {
                        Text(agent.name)
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                }
                Text(meta.text)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(meta.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(meta.color.opacity(0.14), in: Capsule())
                if !event.label.isEmpty {
                    Text(event.label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 4)
                let primaryTime = event.confirmed_at?.isEmpty == false ? event.confirmed_at : (event.occurred_on?.isEmpty == false ? event.occurred_on : event.updated_at)
                if let primaryTime, !primaryTime.isEmpty {
                    Text(AIHotResetFormat.displayTime(primaryTime))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Text(event.title)
                .font(.headline)
                .foregroundStyle(.primary)

            if let scope = event.scope, !scope.isEmpty {
                Text("适用范围：\(scope)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let schedule = event.schedule_label, !schedule.isEmpty {
                infoRow(label: "官方预计", value: schedule, highlight: isPending)
            }
            if let estimate = event.estimate_label, !estimate.isEmpty {
                infoRow(label: "AIHOT 推算", value: estimate, highlight: isPending)
            }
            if let reason = event.estimate_reason, !reason.isEmpty {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let postText = event.post_text, !postText.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let author = event.post_author, !author.isEmpty {
                            Text("@\(author)")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        if let stage = event.post_stage, !stage.isEmpty {
                            Text("· \(stage)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let postURL = event.post_url, let url = URL(string: postURL) {
                            Button {
                                openURL(url)
                            } label: {
                                Label("原帖", systemImage: "arrow.up.right")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(StationTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text(postText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(16)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isPending ? Color.orange.opacity(0.45) : StationTheme.cardBorder, lineWidth: 1)
        )
    }

    private func infoRow(label: String, value: String, highlight: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.subheadline.weight(highlight ? .semibold : .regular))
                .foregroundStyle(highlight ? .orange : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.bold())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func footerBar(_ snap: AIHotResetsResponse) -> some View {
        HStack(spacing: 8) {
            let clock = AIHotResetFormat.fetchedClock(snap.fetched_at)
            Text("数据来自 AIHOT\(clock.isEmpty ? "" : " · 缓存更新于 \(clock)")\(snap.stale ? "（部分使用缓存）" : "")")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            if let url = URL(string: snap.source_url) {
                Button("访问官网") {
                    openURL(url)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(StationTheme.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
    }

    private func reload(force: Bool) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let authGen = await AuthCoordinator.shared.currentGeneration()
        do {
            let fresh = try await API.aihotResets(refresh: force)
            guard await AuthCoordinator.shared.isCurrent(authGen), !Task.isCancelled else { return }
            snapshot = fresh
            errorMessage = nil
            onUpdate(fresh)
            LocalCache.saveAsync(fresh, key: "aihot-resets.json")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}


// MARK: - Daily Usage Query Schedule

struct DailyUsageSchedule: Codable, Sendable, Equatable {
    var enabled: Bool
    var hour: Int
    var minute: Int
    var last_run_date: String?

    var formattedTime: String {
        String(format: "%02d:%02d", hour, minute)
    }

    func toPickerDate() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var comps = cal.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        return cal.date(from: comps) ?? Date()
    }

    static func hourMinute(from date: Date) -> (Int, Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let comps = cal.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 8, comps.minute ?? 30)
    }
}

struct DailyUsageScheduleCard: View {
    let onToast: (String) -> Void
    let onUnauthorized: () -> Void

    @State private var enabled = true
    @State private var pickerDate = DailyUsageSchedule(enabled: true, hour: 8, minute: 30, last_run_date: nil).toPickerDate()
    @State private var savedSchedule: DailyUsageSchedule?
    @State private var loading = false
    @State private var saving = false

    private var hasChanges: Bool {
        guard let saved = savedSchedule else { return false }
        let (h, m) = DailyUsageSchedule.hourMinute(from: pickerDate)
        return saved.enabled != enabled || saved.hour != h || saved.minute != m
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StationTheme.accent)
                Text("每日自动查话费与流量")
                    .font(.subheadline.bold())
                Spacer()
                if loading && savedSchedule == nil {
                    ProgressView().scaleEffect(0.8)
                } else {
                    Toggle("", isOn: $enabled)
                        .labelsHidden()
                        .tint(StationTheme.accent)
                }
            }

            if enabled {
                HStack(spacing: 10) {
                    Text("查询时间（北京时间）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    DatePicker("", selection: $pickerDate, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .environment(\.locale, Locale(identifier: "zh_CN"))
                }
            }

            if hasChanges {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Spacer()
                        if saving {
                            ProgressView().scaleEffect(0.85).tint(.white)
                        }
                        Text(saving ? "保存中…" : "保存定时设置")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(.vertical, 9)
                    .background(StationTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(saving)
            }
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        .task { await load() }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let cfg = try await API.usageSchedule()
            savedSchedule = cfg
            enabled = cfg.enabled
            pickerDate = cfg.toPickerDate()
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            // Keep default UI state if offline
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let (h, m) = DailyUsageSchedule.hourMinute(from: pickerDate)
        do {
            let updated = try await API.saveUsageSchedule(enabled: enabled, hour: h, minute: m)
            savedSchedule = updated
            enabled = updated.enabled
            pickerDate = updated.toPickerDate()
            Haptics.soft(0.45)
            onToast(updated.enabled ? "已设为每日 \(updated.formattedTime) 自动查询" : "已关闭每日自动查询")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("保存定时设置失败")
        }
    }
}

struct DailyUsageScheduleSection: View {
    let onToast: (String) -> Void
    let onUnauthorized: () -> Void

    @State private var enabled = true
    @State private var pickerDate = DailyUsageSchedule(enabled: true, hour: 8, minute: 30, last_run_date: nil).toPickerDate()
    @State private var savedSchedule: DailyUsageSchedule?
    @State private var saving = false

    private var hasChanges: Bool {
        guard let saved = savedSchedule else { return false }
        let (h, m) = DailyUsageSchedule.hourMinute(from: pickerDate)
        return saved.enabled != enabled || saved.hour != h || saved.minute != m
    }

    var body: some View {
        Section("每日自动查话费与流量") {
            Toggle("启用每日自动查询", isOn: $enabled)
                .tint(StationTheme.accent)
            if enabled {
                DatePicker("查询时间（北京时间）", selection: $pickerDate, displayedComponents: .hourAndMinute)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
            }
            if hasChanges {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Spacer()
                        if saving {
                            ProgressView().padding(.trailing, 6)
                        }
                        Text(saving ? "保存中…" : "保存定时设置")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(saving)
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            let cfg = try await API.usageSchedule()
            savedSchedule = cfg
            enabled = cfg.enabled
            pickerDate = cfg.toPickerDate()
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            // Keep default UI state
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let (h, m) = DailyUsageSchedule.hourMinute(from: pickerDate)
        do {
            let updated = try await API.saveUsageSchedule(enabled: enabled, hour: h, minute: m)
            savedSchedule = updated
            enabled = updated.enabled
            pickerDate = updated.toPickerDate()
            Haptics.soft(0.45)
            onToast(updated.enabled ? "已设为每日 \(updated.formattedTime) 自动查询" : "已关闭每日自动查询")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("保存定时设置失败")
        }
    }
}
