import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

enum StationTheme {
    static let forest = Color(red: 0.118, green: 0.255, blue: 0.192)
    static let emerald = Color(red: 0.169, green: 0.494, blue: 0.349)

    static let pageBackground = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.082, blue: 0.078, alpha: 1)
            : UIColor(red: 0.949, green: 0.945, blue: 0.925, alpha: 1)
    })

    static let cardBackground = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor(red: 0.125, green: 0.135, blue: 0.129, alpha: 1)
            : UIColor.white
    })

    static let cardBorder = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.06)
    })

    static let fieldBackground = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.065)
            : UIColor.black.withAlphaComponent(0.045)
    })

    static let accent = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor(red: 0.34, green: 0.78, blue: 0.56, alpha: 1)
            : UIColor(red: 0.12, green: 0.38, blue: 0.27, alpha: 1)
    })

    static let accentSoft = Color(UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor(red: 0.34, green: 0.78, blue: 0.56, alpha: 0.16)
            : UIColor(red: 0.12, green: 0.38, blue: 0.27, alpha: 0.10)
    })

    static func lineTint(_ line: SIMLine) -> Color {
        switch line {
        case .tail1001: .blue
        case .tail2002: accent
        }
    }

    static func lineBackground(_ line: SIMLine) -> Color {
        switch line {
        case .tail1001: Color.blue.opacity(0.13)
        case .tail2002: accentSoft
        }
    }
}

@MainActor
enum Haptics {
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    private static let lightGen = UIImpactFeedbackGenerator(style: .light)

    static func soft(_ intensity: CGFloat = 0.42) {
        softGen.impactOccurred(intensity: intensity)
        softGen.prepare()
    }

    static func light(_ intensity: CGFloat = 0.45) {
        lightGen.impactOccurred(intensity: intensity)
        lightGen.prepare()
    }
}

private struct PickupCardBorder: Shape {
    let isHeader: Bool
    let isLast: Bool
    var radius: CGFloat = 20

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height)
        let inset: CGFloat = 0.6
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let minY = isHeader ? rect.minY + inset : rect.minY
        let maxY = isLast ? rect.maxY - inset : rect.maxY
        var p = Path()
        if isHeader {
            p.move(to: CGPoint(x: minX, y: maxY))
            p.addLine(to: CGPoint(x: minX, y: minY + r))
            p.addArc(center: CGPoint(x: minX + r, y: minY + r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            p.addLine(to: CGPoint(x: maxX - r, y: minY))
            p.addArc(center: CGPoint(x: maxX - r, y: minY + r), radius: r, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: maxX, y: maxY))
        } else if isLast {
            p.move(to: CGPoint(x: minX, y: minY))
            p.addLine(to: CGPoint(x: minX, y: maxY - r))
            p.addArc(center: CGPoint(x: minX + r, y: maxY - r), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
            p.addLine(to: CGPoint(x: maxX - r, y: maxY))
            p.addArc(center: CGPoint(x: maxX - r, y: maxY - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
            p.addLine(to: CGPoint(x: maxX, y: minY))
        } else {
            p.move(to: CGPoint(x: minX, y: minY))
            p.addLine(to: CGPoint(x: minX, y: maxY))
            p.move(to: CGPoint(x: maxX, y: minY))
            p.addLine(to: CGPoint(x: maxX, y: maxY))
        }
        return p
    }
}

@main
struct SMSStationApp: App {
    @Environment(\.scenePhase) private var phase
    @AppStorage("readIDs") private var readData = Data()
    @AppStorage("readIDsMigratedV2") private var readIDsMigratedV2 = false
    @AppStorage("k40SlotsSwapped") private var slotsSwapped = false

    @State private var inbox: Inbox?
    @State private var battery: K40BatteryStatus?
    @State private var health: RelayHealth?
    @State private var tab: Int = {
        if let raw = ProcessInfo.processInfo.environment["YORI_INITIAL_TAB"], let idx = Int(raw) { return idx }
        return 0
    }()
    @State private var password = ""
    @State private var loginNeeded = false
    @State private var busy = false
    @State private var silentRefreshing = false
    @State private var pendingRefresh = false
    @State private var loadingBattery = false
    @State private var loadingHealth = false
    @State private var errorText = ""
    @State private var toastText = ""
    @State private var smsQuery = ""
    @State private var lineFilter = "all"
    @State private var composeTarget: ComposeTarget?
    @State private var showCalls = false
    @State private var showUsage = false
    @State private var feedUnreadCount = 0
    @State private var queryingUsageKey: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var prefetchTask: Task<Void, Never>?
    @State private var sessionGen: UInt64 = 0
    @State private var appRelease: AppReleaseInfo?
    @State private var checkingRelease = false
    @State private var readIDs: Set<Int> = []
    @State private var lastMessageLoadAt: Date?

    var body: some Scene {
        WindowGroup {
            ZStack {
                StationTheme.pageBackground.ignoresSafeArea()
                if let inbox {
                    mainTabs(inbox: inbox, seen: mergedSeen(inbox))
                } else if loginNeeded {
                    loginScreen
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(StationTheme.accent)
                        Text("正在连接 Yori…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if !toastText.isEmpty {
                    Text(toastText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.82), in: Capsule())
                        .padding(.bottom, 74)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: toastText)
            .sheet(item: $composeTarget) { target in
                ComposeSMSSheet(
                    initialLine: target.line,
                    initialRecipient: target.recipient,
                    initialBody: target.body,
                    slotsSwapped: slotsSwapped,
                    lines: inbox?.lines
                ) { tip in
                    showToast(tip)
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        await loadMessages()
                    }
                }
            }
            .sheet(isPresented: $showCalls) {
                K40CallsSheet { number in
                    showCalls = false
                    composeTarget = ComposeTarget(recipient: number, body: "", line: .tail1001)
                }
            }
            .task {
                await bootstrap()
            }
            .task(id: "\(inbox != nil)-\(phase == .active)") {
                guard inbox != nil, phase == .active else { return }
                await API.listenEvents(onUnauthorized: {
                    await MainActor.run { invalidateSessionFromCallback() }
                }) {
                    await loadMessages(silent: true)
                }
            }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .active, inbox != nil {
                    Task {
                        await loadMessages(silent: true, respectTTL: true)
                        await loadBattery()
                    }
                }
            }
            .onOpenURL { url in
                if url.host == "feed" {
                    tab = 1
                } else {
                    tab = 0
                    if inbox != nil {
                        Task { await loadMessages(silent: true) }
                    }
                }
            }
        }
    }

    // MARK: - Auth & Data Loading

    private func bootstrap() async {
        if !readIDsMigratedV2 {
            readData = Data()
            readIDsMigratedV2 = true
        }
        if readIDs.isEmpty, let decoded = try? JSONDecoder().decode(Set<Int>.self, from: readData) {
            readIDs = decoded
        }
        if let cachedFeed = await LocalCache.loadAsync(FeedListResponse.self, key: "feed-items.json") {
            feedUnreadCount = cachedFeed.unread_total
        }
        let startGen = sessionGen
        let authGen = await AuthCoordinator.shared.currentGeneration()
        await loadMessages()
        guard startGen == sessionGen, !Task.isCancelled, inbox != nil else { return }
        async let b: Void = loadBattery()
        async let h: Void = loadHealth()
        _ = await (b, h)
        guard startGen == sessionGen, !Task.isCancelled, inbox != nil else { return }
        prefetchTask?.cancel()
        prefetchTask = Task.detached(priority: .utility) {
            await prefetchSecondaryCaches(sessionGen: authGen)
        }
    }

    private func loadMessages(_ mode: String = "latest", silent: Bool = false, respectTTL: Bool = false) async {
        if respectTTL, let lastMessageLoadAt, Date().timeIntervalSince(lastMessageLoadAt) < 20 {
            return
        }
        let startGen = sessionGen
        if busy || silentRefreshing {
            if mode == "latest" { pendingRefresh = true }
            return
        }
        if silent {
            silentRefreshing = true
        } else {
            busy = true
        }
        defer {
            if silent {
                silentRefreshing = false
            } else {
                busy = false
            }
            if pendingRefresh && startGen == sessionGen && !loginNeeded {
                pendingRefresh = false
                Task { await loadMessages(silent: true) }
            }
        }
        if !silent { errorText = "" }
        let previousTopID = inbox?.messages.first?.id
        do {
            let before = mode == "older" ? inbox?.messages.last?.id : nil
            let fetched = try await API.messages(before: before)
            guard startGen == sessionGen else { return }
            if mode == "older", let current = inbox {
                inbox = try current.appending(fetched)
            } else if silent, fetched == inbox {
                // Skip redundant reassignment so SSE echo never interrupts an in-flight list animation.
            } else {
                if silent {
                    withAnimation(.snappy(duration: 0.28, extraBounce: 0)) {
                        inbox = fetched
                    }
                } else {
                    inbox = fetched
                }
                if silent, let oldTop = previousTopID, let newTop = fetched.messages.first?.id, newTop > oldTop {
                    Haptics.light(0.45)
                }
            }
            if loginNeeded { loginNeeded = false }
            lastMessageLoadAt = Date()
        } catch URLError.userAuthenticationRequired {
            guard startGen == sessionGen else { return }
            await invalidateSession()
        } catch {
            guard startGen == sessionGen else { return }
            if inbox == nil {
                errorText = "连接失败：\(error.localizedDescription)"
                loginNeeded = true
            } else if !silent {
                showToast("刷新失败，请稍后重试")
            }
        }
    }

    private func loadBattery() async {
        if loadingBattery { return }
        let startGen = sessionGen
        loadingBattery = true
        defer { loadingBattery = false }
        do {
            let result = try await API.k40Battery()
            guard startGen == sessionGen else { return }
            battery = result
        } catch URLError.userAuthenticationRequired {
            guard startGen == sessionGen else { return }
            await invalidateSession()
        } catch {
            guard startGen == sessionGen else { return }
            battery = nil
        }
    }

    private func loadHealth() async {
        if loadingHealth { return }
        let startGen = sessionGen
        loadingHealth = true
        defer { loadingHealth = false }
        do {
            let result = try await API.health()
            guard startGen == sessionGen else { return }
            health = result
        } catch {
            guard startGen == sessionGen else { return }
            health = nil
        }
    }

    private func submitLogin() async {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        busy = true
        errorText = ""
        defer { busy = false }
        do {
            guard try await AuthCoordinator.shared.login(password: trimmed) else {
                errorText = "密码不正确，请重试"
                return
            }
            sessionGen &+= 1
            password = ""
            loginNeeded = false
            busy = false
            await bootstrap()
        } catch URLError.userAuthenticationRequired {
            errorText = "密码不正确，请重试"
        } catch AuthCoordinator.LoginError.persistenceFailed {
            errorText = "登录成功，但系统无法保存凭据，请检查设备钥匙串状态"
        } catch {
            errorText = "登录失败：\(error.localizedDescription)"
        }
    }

    private func invalidateSession() async {
        sessionGen &+= 1
        prefetchTask?.cancel()
        prefetchTask = nil
        pendingRefresh = false
        inbox = nil
        battery = nil
        health = nil
        appRelease = nil
        feedUnreadCount = 0
        readIDs.removeAll()
        readData = Data()
        loginNeeded = true
        tab = 0
        _ = await AuthCoordinator.shared.logout()
        LocalCache.clearAll()
            }

    private func invalidateSessionFromCallback() {
        Task { await invalidateSession() }
    }

    private func signOut() async {
        await invalidateSession()
        let cleared = KeychainStore.load(.inboxPassword) == nil
        if !cleared {
            errorText = "已退出登录，但清除本地钥匙串凭据失败"
        }
    }

    // MARK: - Read State

    private var localReadIDs: Set<Int> {
        readIDs
    }

    private func mergedPicked(_ inbox: Inbox) -> Set<Int> {
        Set(inbox.messages.filter { $0.picked_up == true }.map(\.id))
    }

    private func togglePickedUp(_ id: Int) {
        let startGen = sessionGen
        let previousInbox = inbox
        let currentPicked = previousInbox?.messages.first(where: { $0.id == id })?.picked_up == true
        let markingDone = !currentPicked
        if markingDone {
            Haptics.soft(0.42)
        }
        if let current = previousInbox {
            let updatedMessages = current.messages.map { msg -> SMS in
                guard msg.id == id else { return msg }
                var copy = msg
                copy.picked_up = markingDone
                if markingDone { copy.read = true }
                return copy
            }
            withAnimation(.snappy(duration: 0.3, extraBounce: 0)) {
                inbox = Inbox(messages: updatedMessages, bark: current.bark, has_more: current.has_more, lines: current.lines)
            }
        }
        showToast(markingDone ? "已标记为已取件" : "已恢复到待取快递")
        Task {
            do {
                try await API.setPickedUp(id: id, pickedUp: markingDone)
            } catch URLError.userAuthenticationRequired {
                if startGen == sessionGen {
                    await invalidateSession()
                }
            } catch {
                if startGen == sessionGen, let previousInbox {
                    withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
                        inbox = previousInbox
                    }
                }
                showToast("取件状态同步失败，已恢复原状态")
                await loadMessages(silent: true)
            }
        }
    }

    private func deleteMessageIDs(_ ids: [Int]) {
        guard !ids.isEmpty else { return }
        let startGen = sessionGen
        let previousInbox = inbox
        let previousReadIDs = readIDs
        let idSet = Set(ids)
        if let current = previousInbox {
            let remaining = current.messages.filter { !idSet.contains($0.id) }
            inbox = Inbox(messages: remaining, bark: current.bark, has_more: current.has_more, lines: current.lines)
        }
        var updatedRead = readIDs
        updatedRead.subtract(idSet)
        readIDs = updatedRead
        persistReadIDs(updatedRead)
        showToast(ids.count == 1 ? "已删除短信" : "已删除 \(ids.count) 条短信")
        Task {
            do {
                try await API.deleteMessages(ids: ids)
            } catch URLError.userAuthenticationRequired {
                if startGen == sessionGen {
                    await invalidateSession()
                }
            } catch {
                if startGen == sessionGen {
                    inbox = previousInbox
                    readIDs = previousReadIDs
                    persistReadIDs(previousReadIDs)
                }
                showToast("删除失败，已恢复原短信")
                await loadMessages(silent: true)
            }
        }
    }

    private func mergedSeen(_ inbox: Inbox) -> Set<Int> {
        var ids = readIDs
        for msg in inbox.messages where msg.read == true {
            ids.insert(msg.id)
        }
        return ids
    }

    private func markRead(_ id: Int) {
        markAllRead([id])
    }

    private func markAllRead(_ ids: [Int]) {
        guard !ids.isEmpty else { return }
        var updated = readIDs
        updated.formUnion(ids)
        readIDs = updated
        persistReadIDs(updated)
        Task {
            do {
                _ = try await API.request("read", ids: ids)
            } catch URLError.userAuthenticationRequired {
                await invalidateSession()
            } catch {
                showToast("标记已读失败，请稍后重试")
            }
        }
    }

    private func persistReadIDs(_ ids: Set<Int>) {
        Task.detached(priority: .utility) {
            guard let encoded = try? JSONEncoder().encode(ids) else { return }
            await MainActor.run { readData = encoded }
        }
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        toastText = text
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { toastText = "" }
        }
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        Haptics.light(0.45)
        showToast("已复制\(label)")
    }

    // MARK: - Login Screen

    private var loginScreen: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 24)
                VStack(spacing: 10) {
                    Image(systemName: "message.badge.waveform.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(StationTheme.accent)
                    Text("Yori")
                        .font(.title2.bold())
                    Text("备用机 双卡短信、取件码与跨设备收件箱")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 14) {
                    SecureField("请输入访问密码", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit { Task { await submitLogin() } }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(StationTheme.pageBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if !errorText.isEmpty {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        Task { await submitLogin() }
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) }
                            Text(busy ? "正在登录…" : "进入 Yori")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .foregroundStyle(.white)
                        .background(StationTheme.forest, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(18)
                .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
                .padding(.horizontal, 20)

                Spacer()
            }
            .background(StationTheme.pageBackground)
        }
    }

    // MARK: - Main Tabs

    private func mainTabs(inbox: Inbox, seen: Set<Int>) -> some View {
        TabView(selection: $tab) {
            smsTab(inbox: inbox, seen: seen)
                .tabItem { Label("短信", systemImage: "message.fill") }
                .tag(0)
            FeedTab(
                isActive: tab == 1,
                onToast: { showToast($0) },
                onCopy: { copy($0, label: $1) },
                onUnauthorized: { invalidateSessionFromCallback() },
                onUnreadChange: { count in
                    feedUnreadCount = count
                }
            )
            .tabItem { Label("播报", systemImage: "newspaper.fill") }
            .badge(feedUnreadCount)
            .tag(1)
            PersonalInboxTab(
                isActive: tab == 2,
                onToast: { showToast($0) },
                onCopy: { copy($0, label: $1) },
                onUnauthorized: { invalidateSessionFromCallback() }
            )
            .tabItem { Label("发给自己", systemImage: "tray.and.arrow.down.fill") }
            .tag(2)
            ToolsTab(
                isActive: tab == 3,
                onToast: { showToast($0) },
                onUnauthorized: { invalidateSessionFromCallback() }
            )
            .tabItem { Label("工具", systemImage: "square.grid.2x2.fill") }
            .tag(3)
            settingsTab
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(4)
        }
        .tint(StationTheme.accent)
    }

    private func forwardSMSToSelf(_ sms: SMS) {
        let content = "[\(sms.sourceBadgeTitle) · \(sms.displaySender)]\n\(sms.body)"
        Task {
            do {
                try await API.sendPbox(text: content)
                showToast("已转存到「发给自己」")
            } catch URLError.userAuthenticationRequired {
                await invalidateSession()
            } catch {
                showToast("转存失败，请稍后重试")
            }
        }
    }

    // MARK: - Tab 1: 短信

    private func smsTab(inbox: Inbox, seen: Set<Int>) -> some View {
        let mainMessages = inbox.messages.filter { !$0.isCarrierService && !$0.isOutgoingCall }
        let count1001 = mainMessages.filter { $0.simLine == .tail1001 }.count
        let count2002 = mainMessages.filter { $0.simLine == .tail2002 }.count
        let picked = mergedPicked(inbox)
        let recentCutoff = Date().addingTimeInterval(-14 * 86400)
        let pendingPickups: [(SMS, PickupInfo)] = mainMessages.compactMap { msg in
            guard lineFilter == "all" || msg.simLine.rawValue == lineFilter,
                  !picked.contains(msg.id),
                  msg.date >= recentCutoff,
                  let info = msg.pickup else { return nil }
            return (msg, info)
        }
        let q = smsQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSearching = !q.isEmpty
        let folderCategories: [SMSCategory] = [.otp, .pickup, .call]
        let folderThreadsByCat: [(SMSCategory, [[SMS]])] = isSearching ? [] : folderCategories.compactMap { cat in
            let groups = inbox.threads.compactMap { group -> [SMS]? in
                let matched = group.filter {
                    !$0.isCarrierService && !$0.isOutgoingCall
                        && (lineFilter == "all" || $0.simLine.rawValue == lineFilter)
                        && $0.category == cat
                }
                return matched.isEmpty ? nil : matched
            }
            return groups.isEmpty ? nil : (cat, groups)
        }
        let filteredThreads: [[SMS]] = inbox.threads.compactMap { group in
            let scoped = isSearching ? group : group.filter { !$0.isCarrierService && !$0.isOutgoingCall }
            let lineMatched = scoped.filter {
                (lineFilter == "all" || $0.simLine.rawValue == lineFilter)
                    && (isSearching || $0.category == .normal)
            }
            guard !lineMatched.isEmpty else { return nil }
            guard isSearching else { return lineMatched }
            let matched = lineMatched.filter {
                $0.sender.localizedCaseInsensitiveContains(q)
                    || $0.displaySender.localizedCaseInsensitiveContains(q)
                    || $0.body.localizedCaseInsensitiveContains(q)
                    || $0.sourceBadgeTitle.localizedCaseInsensitiveContains(q)
                    || ($0.pickup?.code.localizedCaseInsensitiveContains(q) == true)
                    || ($0.code?.localizedCaseInsensitiveContains(q) == true)
            }
            return matched.isEmpty ? nil : matched
        }

        return NavigationStack {
            List {
                k40StatusBar
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                Picker("接收尾号", selection: $lineFilter) {
                    Text("全部(\(mainMessages.count))").tag("all")
                    Text("1001(\(count1001))").tag("1001")
                    Text("2002(\(count2002))").tag("2002")
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if !isSearching && !pendingPickups.isEmpty {
                    let lastPickupID = pendingPickups.last?.0.id
                    pendingPickupsHeader(count: pendingPickups.count)
                        .id("pending-pickups-header")
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    ForEach(pendingPickups, id: \.0.id) { sms, info in
                        let isLast = sms.id == lastPickupID
                        pendingPickupRow(sms: sms, info: info, isLast: isLast)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: isLast ? 6 : 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }

                if !isSearching && !folderThreadsByCat.isEmpty {
                    ForEach(folderThreadsByCat, id: \.0.id) { cat, groups in
                        categoryFolderCard(category: cat, groups: groups, inbox: inbox, seen: seen, picked: picked)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    if !filteredThreads.isEmpty {
                        HStack {
                            Text("普通短信")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(filteredThreads.reduce(0) { $0 + $1.count }) 条")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.top, 8)
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 2, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                if filteredThreads.isEmpty && folderThreadsByCat.isEmpty {
                    ContentUnavailableView(
                        isSearching ? "没有匹配的短信" : "暂无短信",
                        systemImage: isSearching ? "magnifyingglass" : "message"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 56)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredThreads, id: \.first!.threadKey) { group in
                        threadRow(group: group, seen: seen, picked: picked)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    deleteMessageIDs(group.map(\.id))
                                } label: {
                                    Label(group.count > 1 ? "删除(\(group.count))" : "删除", systemImage: "trash")
                                }
                            }
                    }
                }

                if inbox.has_more == true {
                    HStack {
                        Spacer()
                        Button(busy ? "加载中…" : "加载更早的短信") {
                            Task { await loadMessages("older") }
                        }
                        .font(.subheadline.weight(.medium))
                        .disabled(busy)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden)
            .background(StationTheme.pageBackground)
            .searchable(text: $smsQuery, prompt: "搜索取件码、验证码、号码或正文")
            .navigationTitle("Yori")
            .navigationDestination(isPresented: $showUsage) {
                usageContent(inbox: inbox, seen: seen)
            }
            .toolbar {
                if inbox.messages.contains(where: { !seen.contains($0.id) }) {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(inbox.has_more == true ? "已加载标为已读" : "全部已读") {
                            markAllRead(inbox.messages.map(\.id))
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let initial: SIMLine = lineFilter == "2002" ? .tail2002 : .tail1001
                        composeTarget = ComposeTarget(recipient: "", body: "", line: initial)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                }
            }
            .refreshable {
                await loadMessages()
                await loadBattery()
            }
        }
    }

    private var k40StatusBar: some View {
        HStack(spacing: 10) {
            Button {
                Task { await loadBattery() }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(battery?.online == true ? StationTheme.accent : Color.secondary.opacity(0.45))
                        .frame(width: 8, height: 8)
                    Text(loadingBattery && battery == nil ? "正在检测备用机…" : (battery?.summaryText ?? "点击刷新 K40 状态"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if loadingBattery {
                        ProgressView().scaleEffect(0.65)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                showUsage = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chart.bar.fill")
                        .font(.caption2)
                    Text("话费")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.blue)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.blue.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                showCalls = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "phone.fill")
                        .font(.caption2)
                    Text("通话")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(StationTheme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(StationTheme.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
    }

    private func categoryTint(_ cat: SMSCategory) -> Color {
        switch cat {
        case .all, .otp: StationTheme.accent
        case .pickup: .orange
        case .call: .blue
        case .normal: .indigo
        }
    }

    private func categoryFolderCard(category: SMSCategory, groups: [[SMS]], inbox: Inbox, seen: Set<Int>, picked: Set<Int>) -> some View {
        let allMsgs = groups.flatMap { $0 }.sorted { ($0.received_at, $0.id) > ($1.received_at, $1.id) }
        let latest = allMsgs.first
        let unread = allMsgs.filter { !seen.contains($0.id) }.count
        let tint = categoryTint(category)
        let previewText: String = {
            guard let latest else { return "" }
            let clean = latest.body.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(latest.displaySender)：\(clean)"
        }()
        return ZStack {
            NavigationLink {
                categoryFolderDetail(category: category, inbox: inbox, seen: seen, picked: picked)
            } label: {
                EmptyView()
            }
            .opacity(0)

            HStack(spacing: 12) {
                Image(systemName: category.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(category.title)
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                        Text("\(allMsgs.count)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let latest {
                            Text(latest.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        Text(previewText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if unread > 0 {
                            Text("\(unread)")
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(tint, in: Capsule())
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(14)
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        }
    }

    private func categoryFolderDetail(category: SMSCategory, inbox: Inbox, seen: Set<Int>, picked: Set<Int>) -> some View {
        let groups = inbox.threads.compactMap { group -> [SMS]? in
            let matched = group.filter {
                !$0.isCarrierService && !$0.isOutgoingCall
                    && (lineFilter == "all" || $0.simLine.rawValue == lineFilter)
                    && $0.category == category
            }
            return matched.isEmpty ? nil : matched
        }
        let allIDs = groups.flatMap { $0.map(\.id) }
        let hasUnread = allIDs.contains { !seen.contains($0) }
        let recentCutoff = Date().addingTimeInterval(-14 * 86400)
        let pendingPickups: [(SMS, PickupInfo)] = category == .pickup ? groups.flatMap { $0 }.compactMap { msg in
            guard !picked.contains(msg.id), msg.date >= recentCutoff, let info = msg.pickup else { return nil }
            return (msg, info)
        } : []

        return List {
            if !pendingPickups.isEmpty {
                let lastPickupID = pendingPickups.last?.0.id
                pendingPickupsHeader(count: pendingPickups.count)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                ForEach(pendingPickups, id: \.0.id) { sms, info in
                    let isLast = sms.id == lastPickupID
                    pendingPickupRow(sms: sms, info: info, isLast: isLast)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: isLast ? 6 : 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }

            if groups.isEmpty {
                ContentUnavailableView("暂无\(category.title)短信", systemImage: category.systemImage)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 56)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(groups, id: \.first!.threadKey) { group in
                    threadRow(group: group, seen: seen, picked: picked)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteMessageIDs(group.map(\.id))
                            } label: {
                                Label(group.count > 1 ? "删除(\(group.count))" : "删除", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 10)
        .scrollContentBackground(.hidden)
        .background(StationTheme.pageBackground)
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasUnread {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("全部已读") {
                        markAllRead(allIDs)
                    }
                }
            }
        }
        .refreshable {
            await loadMessages()
        }
    }

    private func threadRow(group: [SMS], seen: Set<Int>, picked: Set<Int>, fullNumberLines: [String: String]? = nil) -> some View {
        let first = group[0]
        let sender = first.sender
        let unreadCount = group.filter { !seen.contains($0.id) }.count
        let cleanPhone = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                threadDetail(sender: sender, displayTitle: first.displaySender, line: first.simLine, group: group, seen: seen, picked: picked)
            } label: {
                HStack(spacing: 12) {
                    senderAvatar(first)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(first.displaySender)
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            lineBadge(first.simLine, label: fullNumberLines.map { first.simLine.displayNumber(from: $0) })
                            Spacer()
                            Text(first.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        HStack(alignment: .center, spacing: 8) {
                            Text(first.body)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            if unreadCount > 0 {
                                Text("\(unreadCount)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(StationTheme.lineTint(first.simLine), in: Capsule())
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let pickup = first.pickup {
                let done = picked.contains(first.id)
                HStack(spacing: 6) {
                    Button {
                        markRead(first.id)
                        copy(pickup.code, label: "取件码 \(pickup.code)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: done ? "checkmark.circle.fill" : "shippingbox.fill")
                                .font(.caption2)
                            Text(done ? "已取件 · \(pickup.code)" : "复制取件码 \(pickup.code)")
                                .font(.caption.bold())
                                .monospacedDigit()
                        }
                        .foregroundStyle(done ? Color.secondary : Color.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background((done ? Color.secondary : Color.orange).opacity(0.13), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 54)
            } else if let otp = first.code {
                HStack(spacing: 6) {
                    Button {
                        markRead(first.id)
                        copy(otp, label: "验证码 \(otp)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.caption2)
                            Text("复制验证码 \(otp)")
                                .font(.caption.bold())
                                .monospacedDigit()
                        }
                        .foregroundStyle(StationTheme.lineTint(first.simLine))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(StationTheme.lineBackground(first.simLine), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 54)
            } else if first.isCallReminder && !cleanPhone.isEmpty {
                HStack(spacing: 6) {
                    Button {
                        markRead(first.id)
                        copy(cleanPhone, label: "号码 \(cleanPhone)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.caption2)
                            Text("复制号码 \(cleanPhone)")
                                .font(.caption.bold())
                                .monospacedDigit()
                        }
                        .foregroundStyle(StationTheme.lineTint(first.simLine))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(StationTheme.lineBackground(first.simLine), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 54)
            }
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        .contextMenu {
            if let pickup = first.pickup {
                Button { copy(pickup.code, label: "取件码 \(pickup.code)") } label: {
                    Label("复制取件码", systemImage: "shippingbox")
                }
            }
            if let otp = first.code {
                Button { copy(otp, label: "验证码 \(otp)") } label: {
                    Label("复制验证码", systemImage: "doc.on.doc")
                }
            }
            if !cleanPhone.isEmpty {
                Button { copy(cleanPhone, label: "号码 \(cleanPhone)") } label: {
                    Label("复制号码", systemImage: "phone")
                }
            }
            Button { forwardSMSToSelf(first) } label: {
                Label("发给自己", systemImage: "tray.and.arrow.down")
            }
            Button(role: .destructive) {
                deleteMessageIDs(group.map(\.id))
            } label: {
                Label(group.count > 1 ? "删除此会话（\(group.count) 条）" : "删除", systemImage: "trash")
            }
        }
    }

    // MARK: - Tab 2: 话费流量

    private func usageContent(inbox: Inbox, seen: Set<Int>) -> some View {
        let reportMap = Dictionary(uniqueKeysWithValues: inbox.usageReportsByLine.map { ($0.line, $0) })
        let orderedLines: [SIMLine] = [.tail1001, .tail2002]
        let carrierThreads: [[SMS]] = inbox.threads.compactMap { group in
            let matched = group.filter(\.isCarrierService)
            return matched.isEmpty ? nil : matched
        }
        let picked = mergedPicked(inbox)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 10) {
                    ForEach(orderedLines) { line in
                        usageCard(line: line, report: reportMap[line], lines: inbox.lines)
                    }
                    DailyUsageScheduleCard(onToast: showToast, onUnauthorized: { invalidateSessionFromCallback() })
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("运营商回信")
                            .font(.subheadline.bold())
                        Spacer()
                        Text("\(carrierThreads.reduce(0) { $0 + $1.count }) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 4)

                    if carrierThreads.isEmpty {
                        Text("暂无 10086 / 10001 / 10010 回信记录")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(carrierThreads, id: \.first!.threadKey) { group in
                                threadRow(group: group, seen: seen, picked: picked, fullNumberLines: inbox.lines)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 20)
        }
        .background(StationTheme.pageBackground)
        .navigationTitle("话费流量")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadMessages()
        }
    }

    private func usageCard(line: SIMLine, report: LineUsageReport?, lines: [String: String]?) -> some View {
        let dataKey = "\(line.rawValue)-data"
        let billKey = "\(line.rawValue)-bill"
        let displayNum = line.displayNumber(from: lines)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text(displayNum)
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.18), in: Capsule())
                    .contextMenu {
                        if let full = line.fullNumber(from: lines) {
                            Button("复制手机号", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = full
                                showToast("已复制 \(full)")
                            }
                        }
                    }
                Text(line.shortCarrierName)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.76))
                Spacer()
                Text("K40 卡 \(line.simSlot(swapped: slotsSwapped))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))
            }

            if let report, (report.dataLeft != nil || report.balance != nil) {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    if let left = report.dataLeft {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("剩余通用流量")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.7))
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(String(format: "%.2f", left))
                                    .font(.title2.bold().monospacedDigit())
                                    .foregroundStyle(.white)
                                Text("GB")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.76))
                            }
                        }
                    }
                    if let bal = report.balance {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前余额")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.7))
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(bal)
                                    .font(.title2.bold().monospacedDigit())
                                    .foregroundStyle(.white)
                                Text("元")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.76))
                            }
                        }
                    }
                    Spacer()
                }

                if let used = report.dataUsed, let total = report.dataTotal, total > 0, let d = report.dataDate {
                    let ratio = min(max(used / total, 0), 1)
                    VStack(alignment: .leading, spacing: 5) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.18))
                                Capsule().fill(Color(red: 0.48, green: 0.85, blue: 0.64))
                                    .frame(width: geo.size.width * ratio)
                            }
                        }
                        .frame(height: 6)
                        HStack {
                            Text(String(format: "已用 %.2f / %.2f GB", used, total))
                            Spacer()
                            Text(d.formatted(date: .abbreviated, time: .shortened))
                        }
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                        .monospacedDigit()
                    }
                }

                if let d = report.billDate {
                    HStack {
                        Text(report.spent.map { "本月产生话费 \($0) 元" } ?? "余额更新时间")
                        Spacer()
                        Text(d.formatted(date: .abbreviated, time: .shortened))
                    }
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                }
            } else {
                Text("本月暂无运营商查询回信，点下方按钮一键查询。")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.74))
            }

            HStack(spacing: 8) {
                Button {
                    triggerUsageQuery(line: line, command: line.trafficCommand, label: "流量", key: dataKey)
                } label: {
                    HStack(spacing: 5) {
                        if queryingUsageKey == dataKey {
                            ProgressView().tint(.white).scaleEffect(0.7)
                        } else {
                            Image(systemName: "waveform.path.ecg")
                                .font(.caption2)
                        }
                        Text(queryingUsageKey == dataKey ? "查询中…" : "查流量")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(queryingUsageKey != nil)

                Button {
                    triggerUsageQuery(line: line, command: line.balanceCommand, label: "话费余额", key: billKey)
                } label: {
                    HStack(spacing: 5) {
                        if queryingUsageKey == billKey {
                            ProgressView().tint(.white).scaleEffect(0.7)
                        } else {
                            Image(systemName: "yensign.circle")
                                .font(.caption2)
                        }
                        Text(queryingUsageKey == billKey ? "查询中…" : "查话费")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(queryingUsageKey != nil)
            }
        }
        .padding(16)
        .background(StationTheme.forest, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func triggerUsageQuery(line: SIMLine, command: String, label: String, key: String) {
        Task {
            guard queryingUsageKey == nil else { return }
            queryingUsageKey = key
            defer { queryingUsageKey = nil }
            let slot = line.simSlot(swapped: slotsSwapped)
            do {
                _ = try await API.sendK40SMS(to: line.carrierServiceNumber, body: command, simSlot: slot)
                showToast("已通过 \(line.badgeTitle) 发送 \(command) 查询\(label)，几秒后自动更新")
            } catch {
                showToast("查询失败：\(error.localizedDescription)")
            }
        }
    }

    private func pendingPickupsHeader(count: Int) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 20, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "shippingbox.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
            Text("待取快递")
                .font(.subheadline.bold())
            Text("\(count)")
                .font(.caption2.bold())
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.orange, in: Capsule())
            Spacer()
            Text("取完点右侧「已取」")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(StationTheme.cardBackground, in: shape)
        .overlay(
            PickupCardBorder(isHeader: true, isLast: false, radius: 20)
                .stroke(Color.orange.opacity(0.32), lineWidth: 1.2)
        )
    }

    private func pendingPickupRow(sms: SMS, info: PickupInfo, isLast: Bool) -> some View {
        let bottomRadius: CGFloat = isLast ? 20 : 0
        let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: bottomRadius, bottomTrailingRadius: bottomRadius, topTrailingRadius: 0, style: .continuous)
        return VStack(spacing: 0) {
            Divider()
                .opacity(0.5)
                .padding(.horizontal, 14)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(info.code)
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        lineBadge(sms.simLine)
                    }
                    Text(info.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(sms.date, format: .dateTime.month().day().hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    Button {
                        markRead(sms.id)
                        copy(info.code, label: "取件码 \(info.code)")
                    } label: {
                        Text("复制")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        togglePickedUp(sms.id)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark")
                                .font(.caption2.bold())
                            Text("已取")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, isLast ? 14 : 10)
        }
        .background(StationTheme.cardBackground, in: shape)
        .overlay(
            PickupCardBorder(isHeader: false, isLast: isLast, radius: 20)
                .stroke(Color.orange.opacity(0.32), lineWidth: 1.2)
        )
    }

    private func senderAvatar(_ sms: SMS) -> some View {
        Group {
            if sms.pickup != nil {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 42, height: 42)
                    .background(Color.orange.opacity(0.14), in: Circle())
            } else if sms.isCallReminder {
                Image(systemName: "phone.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StationTheme.lineTint(sms.simLine))
                    .frame(width: 42, height: 42)
                    .background(StationTheme.lineBackground(sms.simLine), in: Circle())
            } else {
                let label = sms.displaySender.count <= 4 ? sms.displaySender : String(sms.sender.suffix(4))
                Text(label)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(StationTheme.lineTint(sms.simLine))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 42, height: 42)
                    .background(StationTheme.lineBackground(sms.simLine), in: Circle())
            }
        }
    }

    private func lineBadge(_ line: SIMLine, label: String? = nil) -> some View {
        Text(label ?? line.badgeTitle)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(StationTheme.lineTint(line))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(StationTheme.lineBackground(line), in: Capsule())
            .lineLimit(1)
    }

    private func threadDetail(sender: String, displayTitle: String, line: SIMLine, group: [SMS], seen: Set<Int>, picked: Set<Int>) -> some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(group) { sms in
                    MessageCard(
                        sms: sms,
                        unread: !seen.contains(sms.id),
                        pickedUp: picked.contains(sms.id),
                        markRead: { markRead(sms.id) },
                        togglePickedUp: { togglePickedUp(sms.id) },
                        onCopy: { text, tip in copy(text, label: tip) },
                        onForward: { forwardSMSToSelf(sms) },
                        onDelete: { deleteMessageIDs([sms.id]) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(StationTheme.pageBackground)
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("回复") {
                    composeTarget = ComposeTarget(recipient: sender, body: "", line: line)
                }
                .fontWeight(.semibold)
            }
        }
    }

    // MARK: - Tab 2: 设置

    private var settingsTab: some View {
        NavigationStack {
            List {
                Section("双卡号码与映射") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("尾号 1001 · 中国移动")
                                .font(.subheadline.weight(.semibold))
                            Text(SIMLine.tail1001.displayNumber(from: inbox?.lines))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("K40 卡 \(SIMLine.tail1001.simSlot(swapped: slotsSwapped))")
                            .font(.caption.bold())
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("尾号 2002 · 中国电信")
                                .font(.subheadline.weight(.semibold))
                            Text(SIMLine.tail2002.displayNumber(from: inbox?.lines))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("K40 卡 \(SIMLine.tail2002.simSlot(swapped: slotsSwapped))")
                            .font(.caption.bold())
                            .foregroundStyle(StationTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(StationTheme.accentSoft, in: Capsule())
                    }
                    Toggle("对调 K40 卡 1 / 卡 2 映射", isOn: $slotsSwapped)
                }

                Section {
                    if let h = health {
                        healthRow("数据库", ok: h.checks.database.ok, detail: h.checks.database.ok ? "正常" : "异常")
                        let barkEnc = h.checks.bark.encrypted == true ? " · 已加密" : ""
                        healthRow("Bark 推送", ok: h.checks.bark.configured && h.checks.delivery.ok, detail: (h.checks.delivery.pending > 0 ? "待发 \(h.checks.delivery.pending) 条" : "就绪") + barkEnc)
                        healthRow("备用机 隧道", ok: battery?.online == true, detail: battery?.summaryText ?? (h.checks.k40?.configured == true ? "已配置" : "未配置"))
                        healthRow("发给自己收件箱", ok: h.checks.pbox?.configured == true, detail: h.checks.pbox?.configured == true ? "已连接" : "未配置")
                                                healthRow("私人 DoH 去广告", ok: h.checks.dns.ok ?? false, detail: h.checks.filters.ok ? "规则最新" : "规则待更新")
                        healthRow("HTTPS 证书", ok: h.checks.tls.ok, detail: "剩余 \(h.checks.tls.remaining_days) 天")
                    } else {
                        Text(loadingHealth ? "正在检查中转服务…" : "暂无体检数据")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button(loadingHealth ? "检查中…" : "刷新服务体检") {
                        Task {
                            await loadHealth()
                            await loadBattery()
                        }
                    }
                    .disabled(loadingHealth)
                } header: {
                    Text("中转与服务状态")
                }

                Section("账号与版本") {
                    let localVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
                    let localBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
                    let hasUpdate = appRelease?.isNewer(thanVersion: localVersion, build: localBuild) == true

                    HStack {
                        Text("版本")
                        Spacer()
                        if hasUpdate, let remoteVer = appRelease?.version {
                            Text("新版本 v\(remoteVer)")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(StationTheme.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(StationTheme.accentSoft, in: Capsule())
                        }
                        Text("Yori v\(localVersion) (\(localBuild))")
                            .foregroundStyle(.secondary)
                    }

                    if hasUpdate,
                       let remoteVer = appRelease?.version,
                       let rawURL = appRelease?.sidestore_install_url,
                       let installURL = URL(string: rawURL) {
                        Button {
                            UIApplication.shared.open(installURL) { ok in
                                if !ok { showToast("无法打开 SideStore，请确认已安装") }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Label("前往 SideStore 更新到 v\(remoteVer)", systemImage: "arrow.down.circle.fill")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(StationTheme.accent)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(StationTheme.accent)
                                }
                                if let notes = appRelease?.notes, !notes.isEmpty {
                                    Text(notes)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Button {
                        Task { await checkAppRelease(silent: false) }
                    } label: {
                        HStack {
                            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if checkingRelease {
                                ProgressView()
                            } else if let rel = appRelease, rel.available, !hasUpdate {
                                Text("已是最新")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(checkingRelease)

                    if let rawSource = appRelease?.sidestore_source_url,
                       let sourceURL = URL(string: rawSource) {
                        Button {
                            UIApplication.shared.open(sourceURL) { ok in
                                if !ok { showToast("无法打开 SideStore，请确认已安装") }
                            }
                        } label: {
                            HStack {
                                Label("添加 SideStore 私有更新源", systemImage: "plus.app")
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Button("退出登录", role: .destructive) {
                        Task { await signOut() }
                    }
                }
            }
            .navigationTitle("设置")
            .task {
                if health == nil { await loadHealth() }
                if appRelease == nil { await checkAppRelease(silent: true) }
            }
        }
    }

    private func checkAppRelease(silent: Bool) async {
        guard !checkingRelease else { return }
        let gen = sessionGen
        checkingRelease = true
        defer { checkingRelease = false }
        let localVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let localBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        do {
            let info = try await API.appRelease()
            guard gen == sessionGen else { return }
            appRelease = info
            if !silent {
                if info.isNewer(thanVersion: localVersion, build: localBuild), let v = info.version {
                    showToast("发现新版本 v\(v)")
                } else if info.available {
                    showToast("当前已是最新版本 v\(localVersion)")
                } else {
                    showToast("服务端暂未发布更新源")
                }
            }
        } catch URLError.userAuthenticationRequired {
            guard gen == sessionGen else { return }
            loginNeeded = true
        } catch {
            guard gen == sessionGen else { return }
            if !silent {
                showToast("检查更新失败")
            }
        }
    }

    private func healthRow(_ title: String, ok: Bool, detail: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? StationTheme.accent : .orange)
            Text(title)
            Spacer()
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Message Card

struct MessageCard: View {
    @Environment(\.openURL) private var openURL
    let sms: SMS
    let unread: Bool
    let pickedUp: Bool
    let markRead: () -> Void
    let togglePickedUp: () -> Void
    let onCopy: (String, String) -> Void
    let onForward: () -> Void
    let onDelete: () -> Void
    @State private var expanded = false

    private var attributedBody: AttributedString {
        var attr = AttributedString(sms.body)
        for item in sms.links {
            if let lower = AttributedString.Index(item.range.lowerBound, within: attr),
               let upper = AttributedString.Index(item.range.upperBound, within: attr) {
                attr[lower..<upper].link = item.url
                attr[lower..<upper].foregroundColor = StationTheme.accent
                attr[lower..<upper].underlineStyle = .single
            }
        }
        return attr
    }

    var body: some View {
        let links = sms.links
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 7) {
                    if unread {
                        Circle()
                            .fill(StationTheme.lineTint(sms.simLine))
                            .frame(width: 8, height: 8)
                    }
                    Text(sms.sender)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    Text(sms.sourceBadgeTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(StationTheme.lineTint(sms.simLine))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(StationTheme.lineBackground(sms.simLine), in: Capsule())
                        .lineLimit(1)
                    Spacer()
                    Text(sms.date, format: .dateTime.month().day().hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if sms.status == "failed" || sms.status == "pending" {
                    Text(sms.status == "failed" ? "Bark 推送失败" : "Bark 等待推送")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(attributedBody)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.88))
                    .tint(StationTheme.accent)
                    .lineLimit(expanded ? nil : 4)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expanded.toggle()
                }
                if expanded { markRead() }
            }

            HStack(spacing: 8) {
                if let pickup = sms.pickup {
                    Button {
                        markRead()
                        onCopy(pickup.code, "取件码 \(pickup.code)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "shippingbox.fill")
                                .font(.caption2)
                            Text("复制取件码 \(pickup.code)")
                                .font(.caption.bold())
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.orange, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        togglePickedUp()
                    } label: {
                        Text(pickedUp ? "已取件" : "标记已取")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(pickedUp ? Color.secondary : Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background((pickedUp ? Color.secondary : Color.orange).opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if let code = sms.code {
                    Button {
                        markRead()
                        onCopy(code, "验证码 \(code)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.doc.fill")
                                .font(.caption2)
                            Text("复制验证码 \(code)")
                                .font(.caption.bold())
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(StationTheme.lineTint(sms.simLine), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if sms.isCallReminder && !sms.sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let cleanPhone = sms.sender.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button {
                        markRead()
                        onCopy(cleanPhone, "号码 \(cleanPhone)")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "phone.fill")
                                .font(.caption2)
                            Text("复制号码")
                                .font(.caption.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(StationTheme.lineTint(sms.simLine), in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if let firstLink = links.first {
                    Button {
                        markRead()
                        openURL(firstLink.url)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "safari.fill")
                                .font(.caption2)
                            Text("打开链接")
                                .font(.caption.bold())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(StationTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("复制链接", systemImage: "doc.on.doc") {
                            onCopy(firstLink.url.absoluteString, "链接")
                        }
                    }
                }
                Spacer()
                Button {
                    markRead()
                    onCopy(sms.body, "短信正文")
                } label: {
                    Text("复制全文")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(StationTheme.pageBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    onForward()
                } label: {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.caption)
                        .foregroundStyle(StationTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(StationTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
    }
}

// MARK: - Compose SMS Sheet

struct ComposeTarget: Identifiable {
    let id = UUID()
    let recipient: String
    let body: String
    var line: SIMLine = .tail1001
}

struct ComposeSMSSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var line: SIMLine
    @State private var recipient: String
    @State private var messageBody: String
    @State private var sending = false
    @State private var errorText = ""
    let slotsSwapped: Bool
    let lines: [String: String]?
    let onSent: (String) -> Void

    init(
        initialLine: SIMLine = .tail1001,
        initialRecipient: String = "",
        initialBody: String = "",
        slotsSwapped: Bool = false,
        lines: [String: String]? = nil,
        onSent: @escaping (String) -> Void
    ) {
        _line = State(initialValue: initialLine)
        _recipient = State(initialValue: initialRecipient)
        _messageBody = State(initialValue: initialBody)
        self.slotsSwapped = slotsSwapped
        self.lines = lines
        self.onSent = onSent
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("选择发信号码")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        VStack(spacing: 8) {
                            ForEach(SIMLine.allCases) { item in
                                let active = line == item
                                let tint = StationTheme.lineTint(item)
                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        line = item
                                        errorText = ""
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.badgeTitle)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(active ? tint : .primary)
                                            Text("\(item.carrierName) · \(item.displayNumber(from: lines))")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text("K40 卡 \(item.simSlot(swapped: slotsSwapped))")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(active ? tint : .secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background((active ? tint : Color.secondary).opacity(0.12), in: Capsule())
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        active ? StationTheme.lineBackground(item) : StationTheme.cardBackground,
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(active ? tint : StationTheme.cardBorder, lineWidth: active ? 1.5 : 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(sending)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("快捷指令（\(line.shortCarrierName)）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        HStack(spacing: 10) {
                            presetChip(title: "查流量", detail: "\(line.carrierServiceNumber) · \(line.trafficCommand)") {
                                recipient = line.carrierServiceNumber
                                messageBody = line.trafficCommand
                            }
                            presetChip(title: "查话费", detail: "\(line.carrierServiceNumber) · \(line.balanceCommand)") {
                                recipient = line.carrierServiceNumber
                                messageBody = line.balanceCommand
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("收件人号码")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("例如 \(line.carrierServiceNumber) 或 11 位手机号", text: $recipient)
                                .keyboardType(.phonePad)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(StationTheme.pageBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("短信内容")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(messageBody.count) 字")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                            TextEditor(text: $messageBody)
                                .frame(minHeight: 120)
                                .padding(10)
                                .scrollContentBackground(.hidden)
                                .background(StationTheme.pageBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                    .padding(16)
                    .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))

                    if !errorText.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                            Text(errorText).font(.footnote)
                        }
                        .foregroundStyle(.red)
                        .padding(.horizontal, 6)
                    }

                    Button {
                        Task { await send() }
                    } label: {
                        HStack(spacing: 8) {
                            if sending { ProgressView().tint(.white) }
                            Image(systemName: "paperplane.fill")
                            Text(sendButtonTitle)
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .foregroundStyle(.white)
                        .background(
                            sendButtonColor.opacity(canSend ? 1.0 : 0.42),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }
                .padding(16)
            }
            .background(StationTheme.pageBackground)
            .navigationTitle("发送短信")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private var sendButtonTitle: String {
        sending ? "正在通过 \(line.badgeTitle) 发送…" : "通过 \(line.badgeTitle)（卡 \(line.simSlot(swapped: slotsSwapped))）发送"
    }

    private var sendButtonColor: Color {
        switch line {
        case .tail1001: .blue
        case .tail2002: StationTheme.forest
        }
    }

    private var canSend: Bool {
        !sending && !recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !messageBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func presetChip(title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(StationTheme.lineTint(line))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func send() async {
        guard !sending else { return }
        sending = true
        errorText = ""
        defer { sending = false }
        let cleanRecipient = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = messageBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRecipient.isEmpty, !cleanBody.isEmpty else {
            errorText = "号码和短信内容不能为空"
            return
        }
        do {
            let slot = line.simSlot(swapped: slotsSwapped)
            _ = try await API.sendK40SMS(to: cleanRecipient, body: cleanBody, simSlot: slot)
            Haptics.soft(0.5)
            onSent("已通过 \(line.badgeTitle) 发送至 \(cleanRecipient)")
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - K40 Call Logs Sheet

struct K40CallsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var calls: [K40CallRecord] = []
    @State private var loading = true
    @State private var errorText = ""
    let onReply: (String) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if loading && calls.isEmpty {
                    ProgressView("正在读取 K40 通话记录…")
                } else if !errorText.isEmpty && calls.isEmpty {
                    ContentUnavailableView("无法读取通话记录", systemImage: "phone.down.fill", description: Text(errorText))
                } else if calls.isEmpty {
                    ContentUnavailableView("暂无通话记录", systemImage: "phone")
                } else {
                    List(calls) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.isMissed ? "phone.arrow.down.left" : (item.type == 2 ? "phone.arrow.up.right" : "phone.fill"))
                                .foregroundStyle(item.isMissed ? .red : StationTheme.accent)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(item.isMissed ? .red : .primary)
                                HStack(spacing: 6) {
                                    Text(item.typeLabel)
                                    if let dur = item.duration, dur > 0 {
                                        Text("\(dur) 秒")
                                    }
                                    if let d = item.date {
                                        Text(d, format: .dateTime.month().day().hour().minute())
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let num = item.number, !num.isEmpty {
                                Button("发短信") { onReply(num) }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
            .navigationTitle("K40 最近通话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新") { Task { await load() } }
                        .disabled(loading)
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            calls = try await API.k40Calls()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Personal Inbox (发给自己)

struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct PreviewImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
    let url: URL
}

struct PersonalInboxTab: View {
    let isActive: Bool
    let onToast: (String) -> Void
    let onCopy: (String, String) -> Void
    let onUnauthorized: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [PboxItem] = []
    @State private var loading = false
    @State private var silentRefreshing = false
    @State private var pendingReload = false
    @State private var sending = false
    @State private var errorText = ""
    @State private var draft = ""
    @State private var query = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var pendingFile: (data: Data, name: String, mime: String)?
    @State private var showFileImporter = false
    @State private var busyID: Int?
    @State private var shareFile: ShareFileItem?
    @State private var previewImage: PreviewImageItem?
    @State private var requestSeq: UInt64 = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var attachmentTask: Task<Void, Never>?
    @State private var lastLoadAt: Date?

    var body: some View {
        NavigationStack {
            List {
                composerCard
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                if !errorText.isEmpty && items.isEmpty {
                    ContentUnavailableView("无法读取收件箱", systemImage: "tray", description: Text(errorText))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else if items.isEmpty && !loading {
                    ContentUnavailableView("暂无记录", systemImage: "tray", description: Text("在上方输入文字或选图/文件即可跨设备同步。"))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(items) { item in
                        itemCard(item)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    Task { await deleteItem(item) }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 16, for: .scrollContent)
            .background(StationTheme.pageBackground)
            .searchable(text: $query, prompt: "搜索收件箱内容")
            .onSubmit(of: .search) { Task { await load() } }
            .onChange(of: query) { _, newValue in
                if newValue.isEmpty { Task { await load() } }
            }
            .navigationTitle("发给自己")
            .toolbar {
                if items.contains(where: \.isUnread) {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("全部已读") {
                            Task { await markAllRead() }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                if loading && !items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView().scaleEffect(0.8)
                    }
                }
            }
            .refreshable {
                await load()
            }
            .task(id: "\(isActive)-\(scenePhase == .active)") {
                guard isActive, scenePhase == .active else { return }
                if items.isEmpty, let cached = await LocalCache.loadAsync([PboxItem].self, key: "pbox-items.json") {
                    items = cached
                }
                await load(silent: !items.isEmpty, respectTTL: true)
                await API.listenEvents(path: "pbox/events", onUnauthorized: {
                    await MainActor.run { onUnauthorized() }
                }) {
                    await load(silent: true)
                }
            }
            .onChange(of: selectedPhoto) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let name = "photo-\(Int(Date().timeIntervalSince1970)).jpg"
                        pendingFile = (data, name, "image/jpeg")
                    } else {
                        onToast("读取图片失败")
                    }
                    selectedPhoto = nil
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url):
                    loadTask?.cancel()
                    loadTask = Task { await loadImportedFile(url) }
                case .failure:
                    break
                }
            }
            .sheet(item: $shareFile) { target in
                ActivityShareSheet(items: [target.url])
            }
            .sheet(item: $previewImage) { target in
                NavigationStack {
                    ScrollView {
                        Image(uiImage: target.image)
                            .resizable()
                            .scaledToFit()
                            .padding()
                    }
                    .navigationTitle("图片预览")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") { previewImage = nil }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("分享/保存") {
                                let url = target.url
                                previewImage = nil
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                    shareFile = ShareFileItem(url: url)
                                }
                            }
                        }
                    }
                }
            }
            .onDisappear {
                loadTask?.cancel()
                attachmentTask?.cancel()
            }
        }
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("输入文字或粘贴链接…", text: $draft, axis: .vertical)
                .lineLimit(2...5)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(StationTheme.fieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let file = pendingFile {
                HStack(spacing: 8) {
                    Image(systemName: "paperclip")
                        .font(.caption)
                        .foregroundStyle(StationTheme.accent)
                    Text("\(file.name) · \(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        pendingFile = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(StationTheme.fieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    HStack(spacing: 5) {
                        Image(systemName: "photo")
                            .font(.caption.weight(.semibold))
                        Text("图片")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(StationTheme.fieldBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(sending)

                Button {
                    showFileImporter = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc")
                            .font(.caption.weight(.semibold))
                        Text("文件")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(StationTheme.fieldBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(sending)

                Spacer()

                let canSend = !sending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pendingFile != nil)
                Button {
                    Task { await send() }
                } label: {
                    HStack(spacing: 4) {
                        if sending {
                            ProgressView().tint(.white).scaleEffect(0.68)
                        } else {
                            Image(systemName: "arrow.up")
                                .font(.caption.bold())
                        }
                        Text(sending ? "发送中" : "发送")
                            .font(.caption.bold())
                    }
                    .foregroundStyle(canSend ? Color.white : Color.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        canSend ? StationTheme.accent : StationTheme.fieldBackground,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
    }

    private func itemCard(_ item: PboxItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                if item.isUnread {
                    Circle().fill(StationTheme.accent).frame(width: 7, height: 7)
                }
                Text(item.source_label ?? "收件箱")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if item.ai_status == "pending" {
                    Text("AI 总结中")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.purple)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.14), in: Capsule())
                }
                Spacer()
                Text("#\(item.id) · \(item.date.formatted(.dateTime.month().day().hour().minute()))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            if let text = item.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let att = item.attachment {
                Button {
                    Task { await openAttachment(item: item, attachment: att) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: att.isImage ? "photo.fill" : "doc.fill")
                            .font(.subheadline)
                            .foregroundStyle(StationTheme.accent)
                            .frame(width: 34, height: 34)
                            .background(StationTheme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(att.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(att.formattedSize) · 点击\(att.isImage ? "预览" : "下载/分享")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if busyID == item.id {
                            ProgressView().scaleEffect(0.75)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .background(StationTheme.fieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(busyID != nil)
            }

            if let summary = item.ai_summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                        Text("AI 总结")
                            .font(.caption2.bold())
                    }
                    .foregroundStyle(.purple)
                    Text(summary)
                        .font(.caption)
                        .lineSpacing(2.5)
                        .foregroundStyle(.primary.opacity(0.88))
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(11)
                .background(Color.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.purple.opacity(0.18), lineWidth: 0.5))
            }

            HStack(spacing: 8) {
                if let text = item.text, !text.isEmpty {
                    Button {
                        onCopy(text, "内容")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                                .font(.caption2)
                            Text("复制")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(.primary.opacity(0.82))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(StationTheme.fieldBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if item.ai_status != "pending" {
                    Button {
                        Task { await askAI(item) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.caption2)
                            Text("问 AI")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(Color.purple.opacity(0.95))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.purple.opacity(0.13), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busyID != nil)
                }
                Spacer()
                if item.isUnread {
                    Button {
                        Task { await markRead(item) }
                    } label: {
                        Text("标已读")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(busyID != nil)
                }
            }
        }
        .padding(14)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        .contextMenu {
            if let text = item.text, !text.isEmpty {
                Button { onCopy(text, "内容") } label: {
                    Label("复制全文", systemImage: "doc.on.doc")
                }
            }
            if item.isUnread {
                Button { Task { await markRead(item) } } label: {
                    Label("标记已读", systemImage: "checkmark.circle")
                }
            }
            if item.ai_status != "pending" {
                Button { Task { await askAI(item) } } label: {
                    Label("交给 AI 总结", systemImage: "sparkles")
                }
            }
            Button(role: .destructive) {
                Task { await deleteItem(item) }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func load(silent: Bool = false, respectTTL: Bool = false) async {
        if respectTTL, !items.isEmpty, let lastLoadAt, Date().timeIntervalSince(lastLoadAt) < 20 {
            return
        }
        if loading || silentRefreshing {
            pendingReload = true
            return
        }
        requestSeq &+= 1
        let mySeq = requestSeq
        let querySnapshot = query
        if silent {
            silentRefreshing = true
        } else {
            loading = true
            errorText = ""
        }
        defer {
            if silent {
                silentRefreshing = false
            } else {
                loading = false
            }
            if pendingReload {
                pendingReload = false
                Task { await load(silent: true) }
            }
        }
        do {
            let fetched = try await API.pboxItems(limit: 40, search: query)
            guard mySeq == requestSeq, query == querySnapshot else { return }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                LocalCache.saveAsync(fetched, key: "pbox-items.json")
            }
            if silent, fetched == items { return }
            if silent {
                withAnimation(.snappy(duration: 0.28, extraBounce: 0)) {
                    items = fetched
                }
            } else {
                items = fetched
            }
            if !errorText.isEmpty { errorText = "" }
            lastLoadAt = Date()
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            if !silent { errorText = "无法连接个人收件箱" }
        }
    }

    private func send() async {
        guard !sending else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || pendingFile != nil else { return }
        sending = true
        defer { sending = false }
        do {
            try await API.sendPbox(
                text: trimmed,
                fileData: pendingFile?.data,
                fileName: pendingFile?.name,
                mimeType: pendingFile?.mime
            )
            draft = ""
            pendingFile = nil
            Haptics.soft(0.5)
            onToast("已发送")
            await load()
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("发送失败，请稍后重试")
        }
    }

    private func openAttachment(item: PboxItem, attachment: PboxAttachment) async {
        guard busyID == nil else { return }
        busyID = item.id
        defer { busyID = nil }
        attachmentTask?.cancel()
        do {
            let localURL = try await API.downloadPboxFile(id: item.id, suggestedName: attachment.name)
            if attachment.isImage,
               let data = try? await Task.detached(priority: .utility, operation: { try Data(contentsOf: localURL) }).value,
               let img = await Task.detached(priority: .userInitiated, operation: { UIImage(data: data) }).value {
                previewImage = PreviewImageItem(image: img, url: localURL)
            } else {
                shareFile = ShareFileItem(url: localURL)
            }
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("下载附件失败")
        }
    }

    private func loadImportedFile(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size <= 50 * 1024 * 1024 else {
                onToast("文件超过 50 MB 上限")
                return
            }
            let data = try await Task.detached(priority: .utility) { try Data(contentsOf: url) }.value
            guard data.count <= 50 * 1024 * 1024 else {
                onToast("文件超过 50 MB 上限")
                return
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            pendingFile = (data, url.lastPathComponent, mime)
        } catch is CancellationError {
            return
        } catch {
            onToast("读取文件失败")
        }
    }

    private func markAllRead() async {
        do {
            try await API.pboxAction(path: "pbox/items/read-all")
            let now = Int(Date().timeIntervalSince1970)
            for idx in items.indices where items[idx].isUnread {
                items[idx].read_at = now
            }
            onToast("已全部标为已读")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("操作失败")
        }
    }

    private func markRead(_ item: PboxItem) async {
        guard busyID == nil else { return }
        busyID = item.id
        defer { busyID = nil }
        do {
            try await API.pboxAction(path: "pbox/items/\(item.id)/read")
            if let idx = items.firstIndex(where: { $0.id == item.id }) {
                items[idx].read_at = Int(Date().timeIntervalSince1970)
            }
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("标记已读失败")
        }
    }

    private func askAI(_ item: PboxItem) async {
        guard busyID == nil else { return }
        busyID = item.id
        defer { busyID = nil }
        do {
            try await API.pboxAction(path: "pbox/items/\(item.id)/ask-ai")
            if let idx = items.firstIndex(where: { $0.id == item.id }) {
                items[idx].ai_status = "pending"
            }
            onToast("已交给 Mac mini AI 总结")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("提交 AI 总结失败")
        }
    }

    private func deleteItem(_ item: PboxItem) async {
        guard busyID == nil else { return }
        busyID = item.id
        defer { busyID = nil }
        do {
            try await API.pboxAction(path: "pbox/items/\(item.id)", method: "DELETE")
            items.removeAll { $0.id == item.id }
            onToast("已删除")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("删除失败")
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
