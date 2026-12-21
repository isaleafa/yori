import SwiftUI
import UIKit

// MARK: - Feed Models

enum FeedFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case alert
    case paper
    case brief
    case schedule
    case ops
    case duty
    case mail
    case starred

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .alert: "告警"
        case .paper: "论文"
        case .brief: "资讯"
        case .schedule: "日程"
        case .ops: "运维"
        case .duty: "值班"
        case .mail: "邮件"
        case .starred: "星标"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "newspaper.fill"
        case .alert: "exclamationmark.triangle.fill"
        case .paper: "doc.text.fill"
        case .brief: "sparkles"
        case .schedule: "checklist"
        case .ops: "server.rack"
        case .duty: "calendar.badge.clock"
        case .mail: "envelope.fill"
        case .starred: "star.fill"
        }
    }

    var tint: Color {
        switch self {
        case .all: StationTheme.accent
        case .alert: .red
        case .paper: .purple
        case .brief: .blue
        case .schedule: .mint
        case .ops: .teal
        case .duty: .orange
        case .mail: .indigo
        case .starred: .yellow
        }
    }

    static func channelMeta(_ raw: String) -> (title: String, icon: String, tint: Color) {
        switch raw.lowercased() {
        case "paper": ("论文", "doc.text.fill", .purple)
        case "brief": ("资讯", "sparkles", .blue)
        case "schedule": ("日程", "checklist", .mint)
        case "ops": ("运维", "server.rack", .teal)
        case "duty": ("值班", "calendar.badge.clock", .orange)
        case "mail": ("邮件", "envelope.fill", .indigo)
        default: ("综合", "newspaper.fill", StationTheme.accent)
        }
    }
}

struct FeedItem: Codable, Identifiable, Equatable, Sendable {
    let id: Int
    let channel: String
    let level: String
    let title: String
    let body_md: String
    let source: String
    let dedupe_key: String
    let created_at: Int
    var read: Bool
    var starred: Bool

    var date: Date { Date(timeIntervalSince1970: Double(created_at)) }
    var isUrgent: Bool { level == "alert" || level == "error" }
    var isWarn: Bool { level == "warn" }

    var levelBadge: (text: String, color: Color)? {
        switch level {
        case "alert", "error": return ("告警", .red)
        case "warn": return ("警告", .orange)
        case "success": return ("正常", .green)
        default: return nil
        }
    }

    var plainPreview: String {
        var text = body_md
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[#*_`>~]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct FeedListResponse: Codable, Equatable, Sendable {
    let items: [FeedItem]
    let has_more: Bool
    let unread_total: Int
    let counts: [String: Int]
}

// MARK: - Feed API

extension API {
    private static func feedPerform(_ makeRequest: @Sendable () -> URLRequest) async throws -> (Data, Int) {
        try await APIClient.perform(makeRequest)
    }

    static func feedList(
        filter: FeedFilter = .all,
        query: String = "",
        before: Int? = nil,
        limit: Int = 50
    ) async throws -> FeedListResponse {
        var comps = URLComponents(url: root.appendingPathComponent("feed"), resolvingAgainstBaseURL: false)!
        var q: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
        if filter == .starred {
            q.append(URLQueryItem(name: "starred", value: "1"))
        } else if filter != .all {
            q.append(URLQueryItem(name: "channel", value: filter.rawValue))
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            q.append(URLQueryItem(name: "q", value: trimmed))
        }
        if let before {
            q.append(URLQueryItem(name: "before", value: String(before)))
        }
        comps.queryItems = q
        guard let url = comps.url else { throw URLError(.badURL) }
        let (data, code) = try await feedPerform {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 15
            return req
        }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(FeedListResponse.self, from: data)
    }

    static func feedMarkRead(ids: [Int]? = nil, all: Bool = false, channel: String? = nil) async throws {
        let url = root.appendingPathComponent("feed/read")
        var body: [String: Any] = [:]
        if all {
            body["all"] = true
            if let channel, !channel.isEmpty { body["channel"] = channel }
        } else if let ids {
            body["ids"] = ids
        }
        let payload = try JSONSerialization.data(withJSONObject: body)
        let (_, code) = try await feedPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        guard code == 204 || code == 200 else { throw URLError(.badServerResponse) }
    }

    static func feedSetStar(id: Int, starred: Bool) async throws {
        let url = root.appendingPathComponent("feed/star")
        let payload = try JSONSerialization.data(withJSONObject: ["id": id, "starred": starred])
        let (_, code) = try await feedPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        guard code == 204 || code == 200 else { throw URLError(.badServerResponse) }
    }

    static func feedDelete(ids: [Int]) async throws {
        let url = root.appendingPathComponent("feed/delete")
        let payload = try JSONSerialization.data(withJSONObject: ["ids": ids])
        let (_, code) = try await feedPerform {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = payload
            return req
        }
        guard code == 204 || code == 200 else { throw URLError(.badServerResponse) }
    }
}

// MARK: - Feed Tab

struct FeedTab: View {
    @Environment(\.scenePhase) private var scenePhase
    let isActive: Bool
    let onToast: (String) -> Void
    let onCopy: (String, String) -> Void
    let onUnauthorized: () -> Void
    let onUnreadChange: (Int) -> Void

    @State private var items: [FeedItem] = []
    @State private var counts: [String: Int] = [:]
    @State private var hasMore = false
    @State private var filter: FeedFilter = .all
    @State private var searchText = ""
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText = ""
    @State private var requestSeq: UInt64 = 0
    @State private var pendingReload = false
    @State private var searchTask: Task<Void, Never>?
    @State private var lastLoadAt: Date?
    @State private var starringIDs: Set<Int> = []

    private var unreadTotal: Int { counts["unread"] ?? 0 }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var folderCategories: [FeedFilter] {
        let order: [FeedFilter] = [.alert, .schedule, .mail, .brief, .paper, .ops, .duty, .starred]
        return order.filter { (counts[$0.rawValue] ?? 0) > 0 }
    }

    private func matchingItems(for cat: FeedFilter) -> [FeedItem] {
        switch cat {
        case .all:
            return items
        case .alert:
            return items.filter { $0.isUrgent || $0.isWarn }
        case .starred:
            return items.filter(\.starred)
        default:
            return items.filter { $0.channel.lowercased() == cat.rawValue }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading && items.isEmpty {
                    ProgressView("加载播报…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else if !errorText.isEmpty && items.isEmpty {
                    ContentUnavailableView("无法读取播报", systemImage: "newspaper", description: Text(errorText))
                        .padding(.top, 36)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else if items.isEmpty && folderCategories.isEmpty {
                    ContentUnavailableView(
                        isSearching ? "没有匹配的播报" : "暂无播报",
                        systemImage: isSearching ? "magnifyingglass" : "newspaper",
                        description: Text(isSearching ? "试试换个关键词" : "Mac mini 自动任务产生的新播报会实时出现在这里")
                    )
                    .padding(.top, 44)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    if !isSearching && !folderCategories.isEmpty {
                        ForEach(folderCategories) { cat in
                            feedFolderCard(cat)
                                .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }

                        if !items.isEmpty {
                            HStack {
                                Text("最新播报")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(counts["all"] ?? items.count) 条")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                            .padding(.horizontal, 4)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 2, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }

                    ForEach(items) { item in
                        feedRow(item)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    Task { _ = await toggleStar(item) }
                                } label: {
                                    Label(item.starred ? "取消星标" : "星标", systemImage: item.starred ? "star.slash" : "star.fill")
                                }
                                .tint(.yellow)
                                .disabled(starringIDs.contains(item.id))
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    deleteItem(item)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }

                    if hasMore {
                        HStack {
                            Spacer()
                            Button(loadingMore ? "加载中…" : "加载更早的播报") {
                                Task { await loadMore() }
                            }
                            .font(.subheadline.weight(.medium))
                            .disabled(loadingMore)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden)
            .background(StationTheme.pageBackground)
            .searchable(text: $searchText, prompt: "搜索播报标题、正文或来源")
            .navigationTitle("播报")
            .toolbar {
                if unreadTotal > 0 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("全部已读") {
                            Task { await markChannelRead() }
                        }
                        .font(.subheadline)
                    }
                }
            }
            .refreshable {
                await load(silent: false)
            }
            .task(id: "\(isActive)-\(scenePhase == .active)") {
                guard isActive, scenePhase == .active else { return }
                if items.isEmpty, let cached = await LocalCache.loadAsync(FeedListResponse.self, key: "feed-items.json") {
                    items = cached.items
                    counts = cached.counts
                    hasMore = cached.has_more
                    onUnreadChange(cached.unread_total)
                }
                await load(silent: !items.isEmpty, respectTTL: true)
                await API.listenEvents(path: "feed/events", onUnauthorized: {
                    await MainActor.run { onUnauthorized() }
                }) {
                    await load(silent: true)
                }
            }
            .onChange(of: searchText) { _, _ in
                searchTask?.cancel()
                searchTask = Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    await load(silent: false)
                }
            }
            .onDisappear { searchTask?.cancel() }
        }
    }

    private func feedFolderCard(_ cat: FeedFilter) -> some View {
        let count = counts[cat.rawValue] ?? 0
        let matched = matchingItems(for: cat)
        let latest = matched.first
        let unread = matched.filter { !$0.read }.count
        let tint = cat.tint
        let previewText: String = {
            guard let latest else { return "共 \(count) 条\(cat.title)播报，点击查看" }
            let summary = FeedRichDocumentCache.shared.summary(for: latest)
            if !latest.title.isEmpty && !summary.isEmpty {
                return "\(latest.title) · \(summary)"
            }
            return latest.title.isEmpty ? summary : latest.title
        }()

        return ZStack {
            NavigationLink {
                FeedChannelListView(
                    filter: cat,
                    onToast: onToast,
                    onCopy: onCopy,
                    onUnauthorized: onUnauthorized,
                    onMutation: {
                        Task { await load(silent: true) }
                    }
                )
            } label: {
                EmptyView()
            }
            .opacity(0)

            HStack(spacing: 12) {
                Image(systemName: cat.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(cat.title)
                            .font(.subheadline.bold())
                            .foregroundStyle(.primary)
                        Text("\(count)")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let latest {
                            Text(latest.date, format: .dateTime.month().day().hour().minute())
                                .font(.footnote.monospacedDigit())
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
                                .font(.footnote.bold().monospacedDigit())
                                .foregroundStyle(cat == .starred ? .black : .white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1)
                                .background(tint, in: Capsule())
                        }
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(14)
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(cat == .alert && count > 0 ? Color.red.opacity(0.35) : StationTheme.cardBorder, lineWidth: 1)
            )
        }
    }

    private func feedRow(_ item: FeedItem) -> some View {
        let meta = FeedFilter.channelMeta(item.channel)
        return ZStack {
            NavigationLink {
                FeedDetailView(
                    item: item,
                    onMarkRead: { markRead(item.id) },
                    onToggleStar: { await toggleStar(item) },
                    onForward: { forwardToSelf(item) },
                    onCopy: onCopy,
                    onDelete: { deleteItem(item) }
                )
            } label: {
                EmptyView()
            }
            .opacity(0)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !item.read {
                        Circle()
                            .fill(item.isUrgent ? Color.red : meta.tint)
                            .frame(width: 7, height: 7)
                    }
                    Text(meta.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(meta.tint)

                    if let badge = item.levelBadge {
                        Text(badge.text)
                            .font(.caption.bold())
                            .foregroundStyle(badge.color)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(badge.color.opacity(0.14), in: Capsule())
                    }

                    if !item.source.isEmpty {
                        Text("· \(item.source)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if item.starred {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    }

                    Text(item.date, format: .dateTime.month().day().hour().minute())
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(item.read ? Color.primary.opacity(0.86) : Color.primary)
                    .lineLimit(2)

                let preview = FeedRichDocumentCache.shared.summary(for: item)
                if !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 14)
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        item.isUrgent && !item.read ? Color.red.opacity(0.42) : StationTheme.cardBorder,
                        lineWidth: 1
                    )
            )
        }
    }

    private func load(silent: Bool, respectTTL: Bool = false) async {
        if respectTTL, !items.isEmpty, let lastLoadAt, Date().timeIntervalSince(lastLoadAt) < 20 {
            return
        }
        if loading {
            pendingReload = true
            return
        }
        loading = true
        if !silent { errorText = "" }
        requestSeq &+= 1
        let mySeq = requestSeq
        let currentFilter = filter
        let currentQuery = searchText
        defer {
            loading = false
            if pendingReload {
                pendingReload = false
                Task { await load(silent: true) }
            }
        }
        do {
            let res = try await API.feedList(filter: currentFilter, query: currentQuery)
            guard mySeq == requestSeq else { return }
            if !silent || res.items != items || res.counts != counts {
                withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
                    items = res.items
                    counts = res.counts
                    hasMore = res.has_more
                }
            }
            onUnreadChange(res.unread_total)
            lastLoadAt = Date()
            if currentFilter == .all && currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                LocalCache.saveAsync(res, key: "feed-items.json")
            }
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            if !silent && items.isEmpty {
                errorText = "加载失败：\(error.localizedDescription)"
            }
        }
    }

    private func loadMore() async {
        guard !loadingMore, let lastID = items.last?.id else { return }
        loadingMore = true
        defer { loadingMore = false }
        let mySeq = requestSeq
        let currentFilter = filter
        let currentQuery = searchText
        do {
            let res = try await API.feedList(filter: currentFilter, query: currentQuery, before: lastID)
            guard mySeq == requestSeq, filter == currentFilter, searchText == currentQuery else { return }
            let existing = Set(items.map(\.id))
            let appended = res.items.filter { !existing.contains($0.id) }
            items.append(contentsOf: appended)
            hasMore = res.has_more
            counts = res.counts
            onUnreadChange(res.unread_total)
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("加载更多失败")
        }
    }

    private func markRead(_ id: Int) {
        guard let idx = items.firstIndex(where: { $0.id == id }), !items[idx].read else { return }
        let oldItem = items[idx]
        let oldCounts = counts
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].read = true
            if let u = counts["unread"], u > 0 {
                counts["unread"] = u - 1
                onUnreadChange(u - 1)
            }
        }
        Task {
            do {
                try await API.feedMarkRead(ids: [id])
            } catch URLError.userAuthenticationRequired {
                onUnauthorized()
            } catch {
                if let idx = items.firstIndex(where: { $0.id == id }) {
                    items[idx] = oldItem
                }
                counts = oldCounts
                onUnreadChange(oldCounts["unread"] ?? 0)
                onToast("标记已读失败")
            }
        }
    }

    private func markChannelRead() async {
        let ch: String? = filter == .all ? nil : filter.rawValue
        do {
            try await API.feedMarkRead(all: true, channel: ch)
            Haptics.light(0.35)
            await load(silent: true)
            onToast("已标为已读")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("操作失败")
        }
    }

    @discardableResult
    private func toggleStar(_ item: FeedItem) async -> Bool? {
        guard !starringIDs.contains(item.id) else { return nil }
        let currentItem = items.first(where: { $0.id == item.id }) ?? item
        let next = !currentItem.starred
        starringIDs.insert(item.id)
        defer { starringIDs.remove(item.id) }
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx].starred = next
        }
        Haptics.light(0.35)
        do {
            try await API.feedSetStar(id: item.id, starred: next)
            onToast(next ? "已加星标" : "已取消星标")
            await load(silent: true)
            return next
        } catch URLError.userAuthenticationRequired {
            if let idx = items.firstIndex(where: { $0.id == item.id }) {
                items[idx] = currentItem
            }
            onUnauthorized()
            return currentItem.starred
        } catch {
            if let idx = items.firstIndex(where: { $0.id == item.id }) {
                items[idx] = currentItem
            }
            onToast("星标同步失败")
            return currentItem.starred
        }
    }

    private func deleteItem(_ item: FeedItem) {
        guard let oldIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
            items.removeAll { $0.id == item.id }
        }
        Task {
            do {
                try await API.feedDelete(ids: [item.id])
                onToast("已删除播报")
                await load(silent: true)
            } catch URLError.userAuthenticationRequired {
                onUnauthorized()
            } catch {
                withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
                    let insertIndex = min(oldIndex, items.count)
                    items.insert(item, at: insertIndex)
                }
                onToast("删除失败")
            }
        }
    }

    private func forwardToSelf(_ item: FeedItem) {
        let meta = FeedFilter.channelMeta(item.channel)
        let text = "[\(meta.title) · \(item.title)]\n\(item.body_md)"
        Task {
            do {
                try await API.sendPbox(text: text)
                onToast("已转存到「发给自己」")
            } catch URLError.userAuthenticationRequired {
                onUnauthorized()
            } catch {
                onToast("转存失败")
            }
        }
    }
}

// MARK: - Feed Channel Detail List (SMS-Style Folder Drilldown)

struct FeedChannelListView: View {
    let filter: FeedFilter
    let onToast: (String) -> Void
    let onCopy: (String, String) -> Void
    let onUnauthorized: () -> Void
    let onMutation: () -> Void

    @State private var items: [FeedItem] = []
    @State private var hasMore = false
    @State private var searchText = ""
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var requestSeq: UInt64 = 0
    @State private var starringIDs: Set<Int> = []

    private var hasUnread: Bool { items.contains { !$0.read } }

    var body: some View {
        List {
            if loading && items.isEmpty {
                ProgressView("加载\(filter.title)播报…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if !errorText.isEmpty && items.isEmpty {
                ContentUnavailableView("无法读取播报", systemImage: filter.systemImage, description: Text(errorText))
                    .padding(.top, 36)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if items.isEmpty {
                ContentUnavailableView(
                    searchText.isEmpty ? "暂无\(filter.title)播报" : "没有匹配的播报",
                    systemImage: searchText.isEmpty ? filter.systemImage : "magnifyingglass",
                    description: Text(searchText.isEmpty ? "该分类下暂时没有内容" : "试试换个关键词")
                )
                .padding(.top, 44)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                ForEach(items) { item in
                    channelRow(item)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Task { _ = await toggleStar(item) }
                            } label: {
                                Label(item.starred ? "取消星标" : "星标", systemImage: item.starred ? "star.slash" : "star.fill")
                            }
                            .tint(.yellow)
                            .disabled(starringIDs.contains(item.id))
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteItem(item)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }

                if hasMore {
                    HStack {
                        Spacer()
                        Button(loadingMore ? "加载中…" : "加载更早的播报") {
                            Task { await loadMore() }
                        }
                        .font(.subheadline.weight(.medium))
                        .disabled(loadingMore)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 10)
        .scrollContentBackground(.hidden)
        .background(StationTheme.pageBackground)
        .searchable(text: $searchText, prompt: "在\(filter.title)中搜索")
        .navigationTitle(filter.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasUnread && filter != .alert && filter != .starred {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("本栏已读") {
                        Task { await markChannelRead() }
                    }
                    .font(.subheadline)
                }
            }
        }
        .refreshable { await load(silent: false) }
        .task { await load(silent: false) }
        .onChange(of: searchText) { _, _ in
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await load(silent: false)
            }
        }
        .onDisappear { searchTask?.cancel() }
    }

    private func channelRow(_ item: FeedItem) -> some View {
        let meta = FeedFilter.channelMeta(item.channel)
        return ZStack {
            NavigationLink {
                FeedDetailView(
                    item: item,
                    onMarkRead: { markRead(item.id) },
                    onToggleStar: { await toggleStar(item) },
                    onForward: { forwardToSelf(item) },
                    onCopy: onCopy,
                    onDelete: { deleteItem(item) }
                )
            } label: {
                EmptyView()
            }
            .opacity(0)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !item.read {
                        Circle()
                            .fill(item.isUrgent ? Color.red : meta.tint)
                            .frame(width: 7, height: 7)
                    }
                    Text(meta.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(meta.tint)
                    if let badge = item.levelBadge {
                        Text(badge.text)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(badge.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(badge.color.opacity(0.14), in: Capsule())
                    }
                    if !item.source.isEmpty {
                        Text("· \(item.source)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if item.starred {
                        Image(systemName: "star.fill")
                            .font(.footnote)
                            .foregroundStyle(.yellow)
                    }
                    Text(item.date, format: .dateTime.month().day().hour().minute())
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(item.title.isEmpty ? "（无标题）" : item.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(item.read ? Color.primary.opacity(0.86) : Color.primary)
                    .lineLimit(2)

                let preview = FeedRichDocumentCache.shared.summary(for: item)
                if !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 14)
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        item.isUrgent && !item.read ? Color.red.opacity(0.42) : StationTheme.cardBorder,
                        lineWidth: 1
                    )
            )
        }
    }

    private func load(silent: Bool) async {
        requestSeq &+= 1
        let mySeq = requestSeq
        let currentQuery = searchText
        loading = true
        if !silent { errorText = "" }
        defer {
            if mySeq == requestSeq { loading = false }
        }
        do {
            let res = try await API.feedList(filter: filter, query: currentQuery)
            guard mySeq == requestSeq else { return }
            items = res.items
            hasMore = res.has_more
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            if mySeq == requestSeq && !silent && items.isEmpty {
                errorText = "加载失败：\(error.localizedDescription)"
            }
        }
    }

    private func loadMore() async {
        guard !loadingMore, let lastID = items.last?.id else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let res = try await API.feedList(filter: filter, query: searchText, before: lastID)
            let existing = Set(items.map(\.id))
            items.append(contentsOf: res.items.filter { !existing.contains($0.id) })
            hasMore = res.has_more
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("加载更多失败")
        }
    }

    private func markRead(_ id: Int) {
        guard let idx = items.firstIndex(where: { $0.id == id }), !items[idx].read else { return }
        items[idx].read = true
        Task {
            do {
                try await API.feedMarkRead(ids: [id])
                onMutation()
            } catch URLError.userAuthenticationRequired {
                onUnauthorized()
            } catch {
                if let i = items.firstIndex(where: { $0.id == id }) { items[i].read = false }
                onToast("标记已读失败")
            }
        }
    }

    private func markChannelRead() async {
        do {
            try await API.feedMarkRead(all: true, channel: filter.rawValue)
            Haptics.light(0.35)
            for idx in items.indices { items[idx].read = true }
            onMutation()
            onToast("已标为已读")
        } catch URLError.userAuthenticationRequired {
            onUnauthorized()
        } catch {
            onToast("操作失败")
        }
    }

    @discardableResult
    private func toggleStar(_ item: FeedItem) async -> Bool? {
        guard !starringIDs.contains(item.id) else { return nil }
        let current = items.first(where: { $0.id == item.id }) ?? item
        let next = !current.starred
        starringIDs.insert(item.id)
        defer { starringIDs.remove(item.id) }
        if let idx = items.firstIndex(where: { $0.id == item.id }) { items[idx].starred = next }
        Haptics.light(0.35)
        do {
            try await API.feedSetStar(id: item.id, starred: next)
            onMutation()
            onToast(next ? "已加星标" : "已取消星标")
            return next
        } catch URLError.userAuthenticationRequired {
            if let idx = items.firstIndex(where: { $0.id == item.id }) { items[idx].starred = current.starred }
            onUnauthorized()
            return current.starred
        } catch {
            if let idx = items.firstIndex(where: { $0.id == item.id }) { items[idx].starred = current.starred }
            onToast("星标同步失败")
            return current.starred
        }
    }

    private func deleteItem(_ item: FeedItem) {
        guard let oldIdx = items.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation(.snappy(duration: 0.25, extraBounce: 0)) {
            items.removeAll { $0.id == item.id }
        }
        Task {
            do {
                try await API.feedDelete(ids: [item.id])
                onMutation()
                onToast("已删除播报")
            } catch URLError.userAuthenticationRequired {
                items.insert(item, at: min(oldIdx, items.count))
                onUnauthorized()
            } catch {
                items.insert(item, at: min(oldIdx, items.count))
                onToast("删除失败")
            }
        }
    }

    private func forwardToSelf(_ item: FeedItem) {
        let meta = FeedFilter.channelMeta(item.channel)
        let text = "[\(meta.title) · \(item.title)]\n\(item.body_md)"
        Task {
            do {
                try await API.sendPbox(text: text)
                onToast("已转存到「发给自己」")
            } catch URLError.userAuthenticationRequired {
                onUnauthorized()
            } catch {
                onToast("转存失败")
            }
        }
    }
}

// MARK: - Feed Detail & Markdown Reader

struct FeedDetailView: View {
    let item: FeedItem
    let onMarkRead: () -> Void
    let onToggleStar: () async -> Bool?
    let onForward: () -> Void
    let onCopy: (String, String) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var starred: Bool
    @State private var togglingStar = false

    init(
        item: FeedItem,
        onMarkRead: @escaping () -> Void,
        onToggleStar: @escaping () async -> Bool?,
        onForward: @escaping () -> Void,
        onCopy: @escaping (String, String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.item = item
        self.onMarkRead = onMarkRead
        self.onToggleStar = onToggleStar
        self.onForward = onForward
        self.onCopy = onCopy
        self.onDelete = onDelete
        _starred = State(initialValue: item.starred)
    }

    var body: some View {
        let meta = FeedFilter.channelMeta(item.channel)
        let heroAccent: Color = item.isUrgent ? .red : (item.isWarn ? .orange : meta.tint)
        let richDoc = FeedRichDocumentCache.shared.document(for: item)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                detailEditorialHeader(doc: richDoc)

                FeedRichBodyView(doc: richDoc, item: item, accent: heroAccent)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(StationTheme.pageBackground)
        .navigationTitle(meta.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    guard !togglingStar else { return }
                    togglingStar = true
                    starred.toggle()
                    Task {
                        if let resolved = await onToggleStar() {
                            starred = resolved
                        }
                        togglingStar = false
                    }
                } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .foregroundStyle(starred ? Color.yellow : Color.secondary)
                }
                .disabled(togglingStar)

                Menu {
                    Button("转存到「发给自己」", systemImage: "tray.and.arrow.down") {
                        onForward()
                    }
                    Button("复制全文", systemImage: "doc.on.doc") {
                        onCopy("\(item.title)\n\n\(item.body_md)", "播报内容")
                    }
                    ShareLink(item: "\(item.title)\n\n\(item.body_md)") {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button("删除", systemImage: "trash", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            if !item.read {
                onMarkRead()
            }
        }
    }

    private func detailEditorialHeader(doc: FeedRichDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let badge = item.levelBadge {
                    Text(badge.text)
                        .font(.caption.bold())
                        .foregroundStyle(badge.color)
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2.5)
                        .background(badge.color.opacity(0.14), in: Capsule())
                }

                if !item.source.isEmpty {
                    Text(item.source)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("·")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Text(item.date, format: .dateTime.year().month().day().hour().minute())
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()
            }

            Text(item.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .textSelection(.enabled)

            if let subMeta = doc.headerSubMeta {
                Text(subMeta)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }

            Divider()
                .padding(.top, 4)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Rich Structured Feed Renderer

private enum FeedRichDocument {
    case healthSnapshot(HealthSnapshotDoc)
    case editorialDigest(EditorialDigestDoc)
    case paperDigest(PaperDigestDoc)
    case mailDigest(MailDigestDoc)
    case alertNotice(AlertNoticeDoc)
    case markdown(String)

    struct HealthSnapshotDoc {
        let windowText: String
        let errorCount: Int
        let warnCount: Int
        let fiveXXCount: Int?
        let gatewaySummary: String?
        let activeServices: [HealthService]
        let quietServices: [String]
        let footnotes: [String]
    }

    struct HealthService: Identifiable {
        let id: Int
        let name: String
        let statusSummary: String
        let hasError: Bool
        let hasWarn: Bool
        let recentTimes: [String]
        let details: [String]
    }

    struct EditorialDigestDoc {
        let eyebrow: String?
        let stories: [EditorialStory]
        let attribution: String?
    }

    struct EditorialStory: Identifiable {
        let id: Int
        let index: String
        let topic: String?
        let title: String
        let titleURL: URL?
        let summary: String
        let takeaway: String?
        let sourceName: String?
        let originLinkLabel: String?
        let originURL: URL?
    }

    struct PaperDigestDoc {
        let candidateCount: String?
        let selectedCount: String?
        let conclusion: String?
        let metaBullets: [String]
        let backgroundSections: [PaperSection]
        let papers: [PaperCard]
    }

    struct PaperSection: Identifiable {
        let id: Int
        let heading: String
        let content: String
    }

    struct PaperHighlight: Identifiable {
        let id: Int
        let label: String
        let text: String
    }

    struct PaperCard: Identifiable {
        let id: Int
        let index: String
        let title: String
        let arxivURL: URL?
        let authors: String?
        let published: String?
        let highlights: [PaperHighlight]
        let extraBullets: [String]
    }

    struct MailDigestDoc {
        let windowText: String?
        let groups: [MailGroup]
        let emptyMessage: String?
        let footnotes: [String]
    }

    struct MailGroup: Identifiable {
        let id: Int
        let title: String
        let tint: Color
        let icon: String
        let items: [MailEntry]
    }

    struct MailEntry: Identifiable {
        let id: Int
        let subject: String
        let mailbox: String?
        let summary: String
        let action: String?
        let deadline: String?
    }

    struct AlertNoticeDoc {
        let sourceRule: String?
        let body: String
    }

    var headerSubMeta: String? {
        switch self {
        case .healthSnapshot(let doc):
            var parts: [String] = []
            if !doc.windowText.isEmpty { parts.append(doc.windowText) }
            if let gw = doc.gatewaySummary { parts.append(gw) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        case .mailDigest(let doc):
            return doc.windowText.map { "收件时段 · \($0)" }
        case .editorialDigest(let doc):
            if let eyebrow = doc.eyebrow {
                return "\(eyebrow) · 共 \(doc.stories.count) 条"
            }
            return "共 \(doc.stories.count) 条"
        case .paperDigest(let doc):
            var parts: [String] = []
            if let cand = doc.candidateCount { parts.append("候选 \(cand)") }
            if let sel = doc.selectedCount { parts.append("精选 \(sel)") }
            else { parts.append("精选 \(doc.papers.count) 篇") }
            return parts.joined(separator: " · ")
        case .alertNotice, .markdown:
            return nil
        }
    }

    static func summaryPreview(for item: FeedItem) -> String {
        switch parse(item: item) {
        case .mailDigest(let doc):
            if let empty = doc.emptyMessage, doc.groups.isEmpty {
                return empty
            }
            let counts = doc.groups.map { "\($0.title) \($0.items.count)" }.joined(separator: " · ")
            if let first = doc.groups.first?.items.first?.subject, !counts.isEmpty {
                return "\(counts) — \(first)"
            }
            return counts.isEmpty ? item.plainPreview : counts
        case .healthSnapshot(let doc):
            var parts = ["错误 \(doc.errorCount)", "告警 \(doc.warnCount)"]
            if let fiveXX = doc.fiveXXCount {
                parts.append("5xx \(fiveXX)")
            }
            let attentionCount = doc.activeServices.filter { $0.hasError || $0.hasWarn }.count
            if attentionCount > 0 {
                parts.append("\(attentionCount) 项需关注")
            }
            return parts.joined(separator: " · ")
        case .editorialDigest(let doc):
            let head = "共 \(doc.stories.count) 条"
            if let first = doc.stories.first?.title {
                return "\(head) · \(first)"
            }
            return head
        case .paperDigest(let doc):
            let selected = doc.selectedCount ?? "\(doc.papers.count) 篇"
            let head = doc.candidateCount.map { "精选 \(selected) / 候选 \($0)" } ?? "精选 \(selected)"
            if let first = doc.papers.first?.title {
                return "\(head) · \(first)"
            }
            return head
        case .alertNotice, .markdown:
            return item.plainPreview
        }
    }

    static func parse(item: FeedItem) -> FeedRichDocument {
        let body = item.body_md.trimmingCharacters(in: .whitespacesAndNewlines)
        if let doc = parseHealthSnapshot(body) {
            return .healthSnapshot(doc)
        }
        if let doc = parsePaperDigest(body, item: item) {
            return .paperDigest(doc)
        }
        if !item.isUrgent && !item.isWarn,
           (item.channel == "brief" || item.source == "daily-brief" || item.source == "night-picks"),
           let doc = parseEditorialDigest(body) {
            return .editorialDigest(doc)
        }
        if let doc = parseMailDigest(body, item: item) {
            return .mailDigest(doc)
        }
        if item.isUrgent || item.isWarn {
            return .alertNotice(parseAlertNotice(body))
        }
        return .markdown(body)
    }

    private static func stripMdEmphasis(_ text: String) -> String {
        text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitParagraphs(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func extractFirstMarkdownLink(in text: String) -> (label: String, url: URL, range: Range<String.Index>)? {
        guard let m = text.firstMatch(of: /\[([^\]]+)\]\((https?:\/\/[^\s\)]+)\)/),
              let url = URL(string: String(m.2)) else {
            return nil
        }
        return (String(m.1), url, m.range)
    }

    // MARK: Health Snapshot Parser

    private static func parseHealthSnapshot(_ body: String) -> HealthSnapshotDoc? {
        let globalStatPattern = /^错误\s*(\d+)\s*条\s*[·・,，]\s*告警\s*(\d+)\s*条(?:\s*[·・,，]\s*(?:容器访问日志\s*)?5xx\s*(\d+)\s*条)?$/
        let blocks = splitParagraphs(body)
        var errorCount: Int?
        var warnCount: Int?
        var fiveXXCount: Int?
        var windowText = ""
        var gatewaySummary: String?
        var active: [HealthService] = []
        var quiet: [String] = []
        var footnotes: [String] = []
        var nextID = 0

        for block in blocks {
            let lines = block.components(separatedBy: .newlines)
                .map { stripMdEmphasis($0) }
                .filter { !$0.isEmpty }
            guard let first = lines.first else { continue }

            // Strictly match ONLY the global summary block (starts with "近 24 小时日志" or bare "错误 X 条 · 告警 Y 条"),
            // never a service heading like "RAG 知识库日志 · 错误 1 条、告警 2 条".
            if errorCount == nil && (first.hasPrefix("近 24 小时日志") || first.firstMatch(of: globalStatPattern) != nil) {
                var statMatched = false
                for l in lines {
                    if l.hasPrefix("近 24 小时日志") {
                        windowText = l.replacingOccurrences(of: "近 24 小时日志", with: "")
                            .trimmingCharacters(in: CharacterSet(charactersIn: " ·・:："))
                    } else if let m = l.firstMatch(of: globalStatPattern) {
                        errorCount = Int(m.1) ?? 0
                        warnCount = Int(m.2) ?? 0
                        fiveXXCount = m.3.flatMap { Int($0) }
                        statMatched = true
                    }
                }
                if statMatched {
                    continue
                }
            }
            if first.hasPrefix("生产入口转发记录") || first.hasPrefix("测试入口转发记录") {
                gatewaySummary = first
                continue
            }
            if first.hasPrefix("按日志条目计数") || first.contains("HTTP 5xx 取自") {
                footnotes.append(lines.joined(separator: " "))
                continue
            }

            let isQuiet = lines.count == 1 && (first.contains("统计窗口内未读到日志记录") || first.contains("容器创建时间晚于统计窗口"))
            if isQuiet {
                let name = first.components(separatedBy: "·").first?
                    .replacingOccurrences(of: "日志", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? first
                if !name.isEmpty && !quiet.contains(name) {
                    quiet.append(name)
                }
                continue
            }

            let parts = first.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
            let rawName = (parts.first ?? first).replacingOccurrences(of: "日志", with: "").trimmingCharacters(in: .whitespaces)
            let statusPart = parts.dropFirst().joined(separator: " · ")
            var recentTimes: [String] = []
            var details: [String] = []
            for extra in lines.dropFirst() {
                if extra.hasPrefix("最近告警") || extra.hasPrefix("最近错误") {
                    recentTimes.append(extra)
                } else {
                    details.append(extra)
                }
            }
            let hasErr = statusPart.firstMatch(of: /错误\s*[1-9]\d*\s*条/) != nil
                || (statusPart.firstMatch(of: /错误\s*0\s*条/) == nil && recentTimes.contains { $0.hasPrefix("最近错误") })
            let hasWrn = statusPart.firstMatch(of: /告警\s*[1-9]\d*\s*条/) != nil
                || (statusPart.firstMatch(of: /告警\s*0\s*条/) == nil && recentTimes.contains { $0.hasPrefix("最近告警") })
            active.append(HealthService(
                id: nextID,
                name: rawName.isEmpty ? first : rawName,
                statusSummary: statusPart,
                hasError: hasErr,
                hasWarn: hasWrn,
                recentTimes: recentTimes,
                details: details
            ))
            nextID += 1
        }

        guard let err = errorCount, let wrn = warnCount, (!active.isEmpty || !quiet.isEmpty) else { return nil }
        return HealthSnapshotDoc(
            windowText: windowText,
            errorCount: err,
            warnCount: wrn,
            fiveXXCount: fiveXXCount,
            gatewaySummary: gatewaySummary,
            activeServices: active,
            quietServices: quiet,
            footnotes: footnotes
        )
    }

    // MARK: Editorial Digest Parser (AIHOT / Night Picks)

    private static func parseEditorialDigest(_ body: String) -> EditorialDigestDoc? {
        let blocks = splitParagraphs(body)
        var eyebrow: String?
        var attribution: String?
        var stories: [EditorialStory] = []
        var nextID = 0

        for block in blocks {
            let lines = block.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let first = lines.first else { continue }

            if let numMatch = first.firstMatch(of: /^(?:\*\*)?(\d+)\.(?:\*\*)?\s+(.+)$/) {
                let rawNum = Int(numMatch.1) ?? (stories.count + 1)
                let indexStr = String(format: "%02d", rawNum)
                let rawHeader = String(numMatch.2).trimmingCharacters(in: .whitespaces)

                var topic: String?
                var titleText = stripMdEmphasis(rawHeader)
                var titleURL: URL?

                if let link = extractFirstMarkdownLink(in: rawHeader) {
                    let suffix = stripMdEmphasis(String(rawHeader[link.range.upperBound...]))
                    if !suffix.isEmpty {
                        // Do not discard trailing content after a header link; fall back to Markdown.
                        return nil
                    }
                    titleText = stripMdEmphasis(link.label)
                    titleURL = link.url
                    let prefix = stripMdEmphasis(String(rawHeader[..<link.range.lowerBound]))
                        .trimmingCharacters(in: CharacterSet(charactersIn: " ·・-—:："))
                    if !prefix.isEmpty {
                        if prefix.count <= 16 {
                            topic = prefix
                        } else {
                            return nil
                        }
                    }
                } else {
                    let headerText = stripMdEmphasis(rawHeader)
                    let segs = headerText.components(separatedBy: " · ")
                    if segs.count >= 2 && segs[0].count <= 16 {
                        topic = segs[0].trimmingCharacters(in: .whitespaces)
                        titleText = segs.dropFirst().joined(separator: " · ")
                    }
                }

                var bodyLines: [String] = []
                var sourceName: String?
                var originLabel: String?
                var originURL: URL?

                for extra in lines.dropFirst() {
                    let cleanExtra = stripMdEmphasis(extra)
                    if cleanExtra.hasPrefix("来源：") || cleanExtra.hasPrefix("来源:") {
                        sourceName = cleanExtra.dropFirst(3).trimmingCharacters(in: .whitespaces)
                        continue
                    }
                    var lineText = extra
                    if let tailMatch = lineText.firstMatch(of: /\s*[·・]\s*\[([^\]]+)\]\((https?:\/\/[^\s\)]+)\)\s*$/) {
                        originLabel = String(tailMatch.1)
                        originURL = URL(string: String(tailMatch.2))
                        lineText = String(lineText[..<tailMatch.range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    }
                    if !lineText.isEmpty {
                        bodyLines.append(lineText)
                    }
                }

                var summary = bodyLines.joined(separator: "\n")
                var takeaway: String?
                if let range = summary.range(of: "可带走：") ?? summary.range(of: "可带走:") {
                    takeaway = String(summary[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    summary = String(summary[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }

                stories.append(EditorialStory(
                    id: nextID,
                    index: indexStr,
                    topic: topic,
                    title: titleText,
                    titleURL: titleURL,
                    summary: summary,
                    takeaway: takeaway,
                    sourceName: sourceName,
                    originLinkLabel: originLabel,
                    originURL: originURL
                ))
                nextID += 1
            } else if stories.isEmpty && eyebrow == nil && lines.count == 1 && first.count <= 60 {
                eyebrow = stripMdEmphasis(first)
            } else if !stories.isEmpty && (first.hasPrefix("数据来源") || first.hasPrefix("来源：") || first.hasPrefix("共 ") || first.hasPrefix("本轮采集")) {
                attribution = attribution.map { "\($0)\n\(block)" } ?? block
            } else {
                // Non-matching mid block: fall back to markdown if structure isn't a pure digest
                return nil
            }
        }

        guard stories.count >= 2 else { return nil }
        return EditorialDigestDoc(eyebrow: eyebrow, stories: stories, attribution: attribution)
    }

    // MARK: Paper Digest Parser (TSFM)

    private static func parsePaperDigest(_ body: String, item: FeedItem) -> PaperDigestDoc? {
        guard item.channel == "paper" || body.contains("arXiv") && body.contains("## 1.") else {
            return nil
        }
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        var candidateCount: String?
        var selectedCount: String?
        var conclusion: String?
        var metaBullets: [String] = []
        var bgSections: [PaperSection] = []
        var papers: [PaperCard] = []

        var currentMode = "meta"
        var currentBgHeading = ""
        var currentBgLines: [String] = []
        var currentPaperNum = ""
        var currentPaperTitle = ""
        var currentPaperLines: [String] = []
        var nextID = 0

        func flushBg() {
            let content = currentBgLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !currentBgHeading.isEmpty && !content.isEmpty {
                bgSections.append(PaperSection(id: nextID, heading: currentBgHeading, content: content))
                nextID += 1
            }
            currentBgHeading = ""
            currentBgLines.removeAll()
        }

        func flushPaper() {
            guard !currentPaperTitle.isEmpty else { return }
            var arxivURL: URL?
            var authors: String?
            var published: String?
            var highlights: [PaperHighlight] = []
            var extras: [String] = []
            var hlID = 0

            for raw in currentPaperLines {
                let t = raw.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { continue }
                let stripped = t.hasPrefix("- ") ? String(t.dropFirst(2)) : t
                let clean = stripMdEmphasis(stripped)
                let arxivRegex = /^(?i)(?:\*\*|__)?arxiv(?:\*\*|__)?[：:\s]*(?:\*\*|__)?\s*(?:\[[^\]]+\]\((https?:\/\/[^\s\)\u{3000}-\u{9FFF}\u{FF00}-\u{FFEF}]+)\)|(https?:\/\/[^\s\)\u{3000}-\u{9FFF}\u{FF00}-\u{FFEF}]+))\s*$/
                if arxivURL == nil,
                   let m = stripped.firstMatch(of: arxivRegex),
                   let rawURL = (m.1 ?? m.2).map(String.init),
                   let parsedURL = URL(string: rawURL) {
                    arxivURL = parsedURL
                } else if clean.hasPrefix("作者：") || clean.hasPrefix("作者:") {
                    authors = String(clean.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else if clean.hasPrefix("发布：") || clean.hasPrefix("发布:") {
                    published = String(clean.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else if clean.hasPrefix("实验价值：") || clean.hasPrefix("实验价值:") {
                    let val = String(clean.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty {
                        highlights.append(PaperHighlight(id: hlID, label: "实验价值", text: val))
                        hlID += 1
                    }
                } else if clean.hasPrefix("我建议下一步做的实验：") || clean.hasPrefix("我建议下一步做的实验:") {
                    let val = String(clean.dropFirst(11)).trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty {
                        highlights.append(PaperHighlight(id: hlID, label: "建议实验", text: val))
                        hlID += 1
                    }
                } else {
                    extras.append(stripped)
                }
            }

            papers.append(PaperCard(
                id: nextID,
                index: currentPaperNum,
                title: currentPaperTitle,
                arxivURL: arxivURL,
                authors: authors,
                published: published,
                highlights: highlights,
                extraBullets: extras
            ))
            nextID += 1
            currentPaperNum = ""
            currentPaperTitle = ""
            currentPaperLines.removeAll()
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let pm = trimmed.firstMatch(of: /^##\s+(\d+)\.\s+(.+)$/) {
                flushBg()
                flushPaper()
                currentMode = "paper"
                currentPaperNum = String(format: "%02d", Int(pm.1) ?? (papers.count + 1))
                currentPaperTitle = stripMdEmphasis(String(pm.2))
                continue
            }
            if trimmed.hasPrefix("### ") || trimmed.hasPrefix("## ") {
                flushBg()
                flushPaper()
                currentMode = "bg"
                currentBgHeading = stripMdEmphasis(trimmed.replacing(/^#+\s+/, with: ""))
                continue
            }
            if currentMode == "meta" {
                guard !trimmed.isEmpty else { continue }
                let clean = stripMdEmphasis(trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)) : trimmed)
                if clean.hasPrefix("结论：") || clean.hasPrefix("结论:") {
                    conclusion = String(clean.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else if clean.firstMatch(of: /批次候选总数[：:]|精选数量[：:]/) != nil {
                    let segments = clean.split(separator: /\s*[·・]\s*/).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    for seg in segments {
                        if candidateCount == nil, let m = seg.firstMatch(of: /^批次候选总数[：:]\s*([\d,]+\s*篇?)(?:\s*[（(](.+)[）)])?$/) {
                            candidateCount = String(m.1).trimmingCharacters(in: .whitespaces)
                            if let note = m.2.map({ String($0).trimmingCharacters(in: .whitespaces) }), !note.isEmpty {
                                metaBullets.append("候选说明：\(note)")
                            }
                        } else if selectedCount == nil, let m = seg.firstMatch(of: /^精选数量[：:]\s*([\d,]+\s*篇?)(?:\s*[（(](.+)[）)])?$/) {
                            selectedCount = String(m.1).trimmingCharacters(in: .whitespaces)
                            if let note = m.2.map({ String($0).trimmingCharacters(in: .whitespaces) }), !note.isEmpty {
                                metaBullets.append("精选说明：\(note)")
                            }
                        } else {
                            metaBullets.append(seg)
                        }
                    }
                } else {
                    metaBullets.append(clean)
                }
            } else if currentMode == "bg" {
                currentBgLines.append(raw)
            } else if currentMode == "paper" {
                currentPaperLines.append(raw)
            }
        }
        flushBg()
        flushPaper()

        guard !papers.isEmpty else { return nil }
        return PaperDigestDoc(
            candidateCount: candidateCount,
            selectedCount: selectedCount,
            conclusion: conclusion,
            metaBullets: metaBullets,
            backgroundSections: bgSections,
            papers: papers
        )
    }

    // MARK: Mail Digest Parser

    private static func parseMailDigest(_ body: String, item: FeedItem) -> MailDigestDoc? {
        guard item.channel == "mail" || body.hasPrefix("收件时段") else { return nil }
        let blocks = splitParagraphs(body)
        var windowText: String?
        var groups: [MailGroup] = []
        var emptyMessage: String?
        var footnotes: [String] = []
        var currentTitle = "邮件列表"
        var currentEntries: [MailEntry] = []
        var nextID = 0

        func groupStyle(_ title: String) -> (Color, String) {
            if title.contains("需要处理") || title.contains("需处理") || title.contains("待处理") || title.contains("紧急") || title.contains("异常") {
                return (.red, "exclamationmark.circle.fill")
            }
            if title.contains("值得一看") || title.contains("待关注") || title.contains("重点关注") || title.contains("重要") || title.contains("提醒") {
                return (.orange, "bell.badge.fill")
            }
            if title.contains("可略过") || title.contains("推广") {
                return (.secondary, "tray.fill")
            }
            return (.indigo, "envelope.fill")
        }

        func flushGroup() {
            guard !currentEntries.isEmpty else { return }
            let style = groupStyle(currentTitle)
            groups.append(MailGroup(id: nextID, title: currentTitle, tint: style.0, icon: style.1, items: currentEntries))
            nextID += 1
            currentEntries.removeAll()
        }

        let knownHeadings: Set<String> = ["需要处理", "需处理", "待处理", "值得一看", "待关注", "重点关注", "可略过", "巡检异常", "验证码", "账单与通知", "其他"]

        for block in blocks {
            var lines = block.components(separatedBy: .newlines)
                .map { stripMdEmphasis($0) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }

            while let head = lines.first, head.hasPrefix("收件时段") {
                windowText = head.replacingOccurrences(of: "收件时段", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ·・:："))
                lines.removeFirst()
            }
            guard !lines.isEmpty else { continue }

            if let head = lines.first, knownHeadings.contains(head) {
                flushGroup()
                currentTitle = head
                lines.removeFirst()
                if lines.isEmpty { continue }
            }

            guard let first = lines.first else { continue }
            if lines.count == 1 && (first.contains("没有符合播报条件") || first.contains("暂无新邮件")) {
                emptyMessage = first
                continue
            }
            if lines.count == 1 && first.hasPrefix("本期优先摘要了") {
                footnotes.append(first)
                continue
            }

            let headParts = first.components(separatedBy: " · ")
            let subject: String
            let mailbox: String?
            let tail = headParts.count >= 2 ? headParts.last!.trimmingCharacters(in: .whitespaces) : ""
            let looksLikeMailbox = !tail.isEmpty
                && tail.count <= 72
                && (tail.count <= 14 || tail.contains("@") || tail.contains("邮箱") || tail.contains("公邮") || tail.localizedCaseInsensitiveContains("gmail"))
            if looksLikeMailbox {
                subject = headParts.dropLast().joined(separator: " · ")
                mailbox = tail
            } else {
                subject = first
                mailbox = nil
            }
            var summaryLines: [String] = []
            var action: String?
            var deadline: String?
            for extra in lines.dropFirst() {
                if action == nil && (extra.hasPrefix("要做：") || extra.hasPrefix("要做:")) {
                    let val = String(extra.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty { action = val } else { summaryLines.append(extra) }
                } else if deadline == nil && (extra.hasPrefix("时间：") || extra.hasPrefix("时间:")) {
                    let val = String(extra.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty { deadline = val } else { summaryLines.append(extra) }
                } else {
                    summaryLines.append(extra)
                }
            }
            currentEntries.append(MailEntry(
                id: nextID,
                subject: subject,
                mailbox: mailbox,
                summary: summaryLines.joined(separator: "\n"),
                action: action,
                deadline: deadline
            ))
            nextID += 1
        }
        flushGroup()

        guard !groups.isEmpty || emptyMessage != nil || !footnotes.isEmpty else { return nil }
        return MailDigestDoc(windowText: windowText, groups: groups, emptyMessage: emptyMessage, footnotes: footnotes)
    }

    // MARK: Alert Notice Parser

    private static func parseAlertNotice(_ body: String) -> AlertNoticeDoc {
        var lines = body.components(separatedBy: .newlines)
        var sourceRule: String?
        if let first = lines.first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("> 来源规则：") {
            sourceRule = String(first.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            lines.removeFirst()
        }
        let rest = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return AlertNoticeDoc(sourceRule: sourceRule, body: rest)
    }
}

private final class FeedRichDocumentCache: @unchecked Sendable {
    static let shared = FeedRichDocumentCache()
    private let documents = YoriLockedCache<FeedRichDocument>()
    private let summaries = YoriLockedCache<String>()

    private func key(for item: FeedItem) -> String {
        "\(item.id):\(item.body_md.count):\(item.body_md.hashValue)"
    }

    func document(for item: FeedItem) -> FeedRichDocument {
        documents.value(for: key(for: item)) { FeedRichDocument.parse(item: item) }
    }

    func summary(for item: FeedItem) -> String {
        summaries.value(for: key(for: item)) {
            FeedRichDocument.summaryPreview(for: item)
        }
    }
}

private struct FeedRichBodyView: View {
    let doc: FeedRichDocument
    let item: FeedItem
    let accent: Color

    var body: some View {
        switch doc {
        case .healthSnapshot(let doc):
            HealthSnapshotCardView(doc: doc)
        case .editorialDigest(let doc):
            EditorialDigestCardView(doc: doc, accent: accent)
        case .paperDigest(let doc):
            PaperDigestCardView(doc: doc)
        case .mailDigest(let doc):
            MailDigestCardView(doc: doc)
        case .alertNotice(let doc):
            AlertNoticeCardView(doc: doc, isUrgent: item.isUrgent)
        case .markdown(let raw):
            VStack(alignment: .leading, spacing: 10) {
                FeedMarkdownView(markdown: raw, accent: accent)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        }
    }
}

// MARK: - 1. Health Snapshot Telemetry View

private struct HealthSnapshotCardView: View {
    let doc: FeedRichDocument.HealthSnapshotDoc

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                kpiTile(title: "错误", count: doc.errorCount, tone: doc.errorCount > 0 ? .red : .secondary)
                kpiTile(title: "告警", count: doc.warnCount, tone: doc.warnCount > 0 ? .orange : .secondary)
                if let fiveXX = doc.fiveXXCount {
                    kpiTile(title: "5xx", count: fiveXX, tone: fiveXX > 0 ? .red : .secondary)
                }
            }

            if !doc.activeServices.isEmpty {
                let attentionCount = doc.activeServices.filter { $0.hasError || $0.hasWarn }.count
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(attentionCount > 0 ? "需关注服务" : "服务明细")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(
                            attentionCount > 0 && attentionCount != doc.activeServices.count
                                ? "\(attentionCount) 项异常 / 共 \(doc.activeServices.count) 项"
                                : "\(doc.activeServices.count) 项"
                        )
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(doc.activeServices.enumerated()), id: \.element.id) { idx, svc in
                            let svcTint: Color = svc.hasError ? .red : (svc.hasWarn ? .orange : .teal)
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(svcTint)
                                        .frame(width: 7.5, height: 7.5)
                                    Text(svc.name)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if !svc.statusSummary.isEmpty {
                                        Text(svc.statusSummary)
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(svcTint)
                                    }
                                }

                                ForEach(Array(svc.recentTimes.enumerated()), id: \.offset) { _, recent in
                                    Text(recent)
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                ForEach(Array(svc.details.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(.footnote, design: .monospaced))
                                        .foregroundStyle(.primary.opacity(0.9))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(StationTheme.fieldBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)

                            if idx < doc.activeServices.count - 1 {
                                Divider().padding(.leading, 14)
                            }
                        }
                    }
                    .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
                }
            }

            if !doc.quietServices.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("无日志 / 静默服务")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(doc.quietServices.count) 项")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)

                    Text(doc.quietServices.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.86))
                        .lineSpacing(4)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
                }
            }

            if !doc.footnotes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("统计口径")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(doc.footnotes, id: \.self) { note in
                        Text(note)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.82))
                            .lineSpacing(3.5)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
            }
        }
    }

    private func kpiTile(title: String, count: Int, tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(count)")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(count > 0 ? tone : Color.primary)
                Text("条")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(count > 0 ? tone.opacity(0.32) : StationTheme.cardBorder, lineWidth: 1)
        )
    }
}

// MARK: - 2. Editorial Digest View (AIHOT / Night Picks)

private struct EditorialDigestCardView: View {
    let doc: FeedRichDocument.EditorialDigestDoc
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ForEach(Array(doc.stories.enumerated()), id: \.element.id) { idx, story in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 5) {
                            Text(story.index)
                                .font(.footnote.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                            if let topic = story.topic {
                                Text("· \(topic)")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let src = story.sourceName {
                                Text(src)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let url = story.titleURL {
                            Link(destination: url) {
                                HStack(alignment: .top, spacing: 6) {
                                    Text(story.title)
                                        .font(.headline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineSpacing(2.5)
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.up.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(accent.opacity(0.85))
                                        .padding(.top, 3)
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(story.title)
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineSpacing(2.5)
                        }

                        if !story.summary.isEmpty {
                            FeedInlineText(story.summary, accent: accent)
                                .font(.subheadline)
                                .foregroundStyle(.primary.opacity(0.86))
                                .lineSpacing(4)
                        }

                        if let takeaway = story.takeaway, !takeaway.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                RoundedRectangle(cornerRadius: 1, style: .continuous)
                                    .fill(accent.opacity(0.75))
                                    .frame(width: 2.5)
                                Text("可带走：\(takeaway)")
                                    .font(.subheadline)
                                    .foregroundStyle(.primary.opacity(0.84))
                                    .lineSpacing(3.5)
                            }
                            .padding(.vertical, 2)
                        }

                        if let originURL = story.originURL {
                            HStack {
                                Spacer()
                                Link(destination: originURL) {
                                    HStack(spacing: 3) {
                                        Text(story.originLinkLabel ?? "原文")
                                            .font(.footnote.weight(.semibold))
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if idx < doc.stories.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))

            if let attr = doc.attribution {
                let isWarning = attr.contains("受影响") || attr.contains("失败") || attr.contains("未展开")
                HStack(alignment: .top, spacing: 8) {
                    if isWarning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .padding(.top, 2)
                    }
                    FeedInlineText(attr, accent: isWarning ? .orange : accent)
                        .font(.subheadline)
                        .foregroundStyle(isWarning ? Color.primary.opacity(0.9) : Color.secondary)
                        .lineSpacing(3.5)
                }
                .padding(.horizontal, isWarning ? 14 : 4)
                .padding(.vertical, isWarning ? 11 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isWarning ? Color.orange.opacity(0.1) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
        }
    }
}

// MARK: - 3. Academic Paper Digest View (TSFM)

private struct PaperDigestCardView: View {
    let doc: FeedRichDocument.PaperDigestDoc
    @State private var showBackground = false

    private let paperTint = Color.purple

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if doc.conclusion != nil || !doc.metaBullets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let conclusion = doc.conclusion {
                        Text(conclusion)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineSpacing(4)
                    }
                    if !doc.metaBullets.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(doc.metaBullets.enumerated()), id: \.offset) { _, line in
                                Text("· \(line)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(3)
                            }
                        }
                    }
                }
                .padding(.horizontal, 4)
            }

            if !doc.backgroundSections.isEmpty {
                DisclosureGroup(isExpanded: $showBackground) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(doc.backgroundSections) { sec in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(sec.heading)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(paperTint)
                                FeedMarkdownView(markdown: sec.content, accent: paperTint)
                            }
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text("筛选口径与项目相关性说明（\(doc.backgroundSections.count) 节）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .tint(paperTint)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
            }

            VStack(spacing: 0) {
                ForEach(Array(doc.papers.enumerated()), id: \.element.id) { idx, paper in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            Text(paper.index)
                                .font(.footnote.weight(.bold).monospacedDigit())
                                .foregroundStyle(paperTint)
                            if let pub = paper.published {
                                Text("· \(pub)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let url = paper.arxivURL {
                                Link(destination: url) {
                                    HStack(spacing: 3) {
                                        Text("arXiv")
                                            .font(.footnote.weight(.semibold))
                                        Image(systemName: "arrow.up.right")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(paperTint)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(paper.title)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineSpacing(2.5)

                        if let authors = paper.authors {
                            Text(authors)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        ForEach(paper.highlights) { hl in
                            HStack(alignment: .top, spacing: 8) {
                                RoundedRectangle(cornerRadius: 1, style: .continuous)
                                    .fill(paperTint.opacity(0.75))
                                    .frame(width: 2.5)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hl.label)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(paperTint)
                                    FeedInlineText(hl.text, accent: paperTint)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary.opacity(0.9))
                                        .lineSpacing(4)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        if !paper.extraBullets.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(paper.extraBullets.enumerated()), id: \.offset) { _, line in
                                    FeedInlineText("· \(line)", accent: paperTint)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineSpacing(3)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if idx < doc.papers.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
        }
    }
}

// MARK: - 4. Mail Digest View

private struct MailDigestCardView: View {
    let doc: FeedRichDocument.MailDigestDoc
    @State private var expandedMutedGroups: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let empty = doc.emptyMessage {
                HStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(empty)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
            }

            ForEach(doc.groups) { group in
                let collapsible = group.tint == .secondary && doc.groups.count > 1
                let isExpanded = !collapsible || expandedMutedGroups.contains(group.id)

                VStack(alignment: .leading, spacing: 8) {
                    if collapsible {
                        Button {
                            withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
                                if expandedMutedGroups.contains(group.id) {
                                    expandedMutedGroups.remove(group.id)
                                } else {
                                    expandedMutedGroups.insert(group.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(group.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("· \(group.items.count) 封")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(StationTheme.cardBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    } else {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(group.tint)
                                .frame(width: 7, height: 7)
                            Text(group.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(group.tint)
                            Spacer()
                            Text("\(group.items.count) 封")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)
                    }

                    if isExpanded {
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, entry in
                                VStack(alignment: .leading, spacing: 7) {
                                    if let box = entry.mailbox, !box.isEmpty {
                                        HStack(spacing: 5) {
                                            Image(systemName: "envelope.fill")
                                                .font(.caption2)
                                            Text(box)
                                                .font(.footnote.weight(.medium))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(group.tint == .secondary ? Color.secondary : Color.indigo)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background((group.tint == .secondary ? Color.secondary : Color.indigo).opacity(0.11), in: Capsule())
                                    }

                                    Text(entry.subject)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineSpacing(2)

                                    if !entry.summary.isEmpty {
                                        FeedInlineText(entry.summary, accent: .indigo)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary.opacity(0.84))
                                            .lineSpacing(3.5)
                                    }

                                    if let action = entry.action {
                                        let barColor = group.tint == .secondary ? Color.indigo : group.tint
                                        HStack(alignment: .top, spacing: 8) {
                                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                                .fill(barColor.opacity(0.85))
                                                .frame(width: 2.5)
                                            FeedInlineText("要做：\(action)", accent: barColor)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary.opacity(0.92))
                                                .lineSpacing(3.5)
                                        }
                                        .padding(.vertical, 2)
                                    }

                                    if let deadline = entry.deadline {
                                        Text("时间 · \(deadline)")
                                            .font(.footnote.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 13)
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if idx < group.items.count - 1 {
                                    Divider().padding(.leading, 14)
                                }
                            }
                        }
                        .background(StationTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(
                                    group.tint == .red ? Color.red.opacity(0.24) : StationTheme.cardBorder,
                                    lineWidth: 1
                                )
                        )
                    }
                }
            }

            if !doc.footnotes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(doc.footnotes, id: \.self) { note in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                            Text(note)
                                .font(.subheadline)
                                .foregroundStyle(.primary.opacity(0.88))
                                .lineSpacing(3.5)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }
}

// MARK: - 5. Alert Notice View

private struct AlertNoticeCardView: View {
    let doc: FeedRichDocument.AlertNoticeDoc
    let isUrgent: Bool

    var body: some View {
        let tint: Color = isUrgent ? .red : .orange
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: isUrgent ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(tint)
                Text(doc.sourceRule.map { "来源规则：\($0)" } ?? (isUrgent ? "异常详情" : "提醒详情"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer()
            }

            FeedMarkdownView(markdown: doc.body, accent: tint)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                StationTheme.cardBackground
                tint.opacity(0.06)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(tint.opacity(0.32), lineWidth: 1)
        )
    }
}

// MARK: - 6. Upgraded Generic Markdown Renderer

private struct FeedInlineText: View {
    let text: String
    let accent: Color
    private static let attributedCache = YoriLockedCache<AttributedString>()

    init(_ text: String, accent: Color = StationTheme.accent) {
        self.text = text
        self.accent = accent
    }

    var body: some View {
        let key = "\(text.count):\(text.hashValue):\(accent.description)"
        var attr = Self.attributedCache.value(for: key) {
            let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            return (try? AttributedString(markdown: text, options: opts)) ?? AttributedString(text)
        }
        for run in attr.runs {
            if let url = run.link {
                let scheme = url.scheme?.lowercased()
                if scheme != "http" && scheme != "https" {
                    attr[run.range].link = nil
                } else {
                    attr[run.range].foregroundColor = accent
                }
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                attr[run.range].font = .system(.footnote, design: .monospaced)
                attr[run.range].backgroundColor = UIColor.label.withAlphaComponent(0.08)
            }
        }
        let plain = String(attr.characters)
        for link in SMS.extractLinks(in: plain) {
            if let lower = AttributedString.Index(link.range.lowerBound, within: attr),
               let upper = AttributedString.Index(link.range.upperBound, within: attr),
               attr[lower..<upper].link == nil {
                attr[lower..<upper].link = link.url
                attr[lower..<upper].foregroundColor = accent
            }
        }
        return Text(attr)
    }
}

private struct FeedMarkdownView: View {
    let markdown: String
    var accent: Color = StationTheme.accent

    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case quote(id: Int, text: String)
        case bullet(id: Int, marker: String, text: String)
        case actionLinks(id: Int, links: [(String, URL)])
        case divider(id: Int)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _), .quote(let id, _), .bullet(let id, _, _), .actionLinks(let id, _), .divider(let id), .paragraph(let id, _):
                return id
            }
        }
    }

    private static let blockCache = YoriLockedCache<[Block]>()

    private var blocks: [Block] {
        Self.blockCache.value(for: "\(markdown.count):\(markdown.hashValue)") {
            let lines = markdown.components(separatedBy: .newlines)
            var out: [Block] = []
            var para: [String] = []
            var nextID = 0

            func flushPara() {
            guard !para.isEmpty else { return }
            out.append(.paragraph(id: nextID, text: para.joined(separator: "\n")))
            nextID += 1
            para.removeAll()
        }

            func extractStandaloneLinks(_ line: String) -> [(String, URL)]? {
            let parts = line.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
            guard !parts.isEmpty else { return nil }
            var found: [(String, URL)] = []
            for p in parts {
                if let m = p.firstMatch(of: /^\[([^\]]+)\]\((https?:\/\/[^\s\)]+)\)$/),
                   let url = URL(string: String(m.2)) {
                    found.append((String(m.1), url))
                } else {
                    return nil
                }
            }
            return found.isEmpty ? nil : found
        }

            for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushPara()
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushPara()
                out.append(.divider(id: nextID))
                nextID += 1
            } else if trimmed.hasPrefix("### ") {
                flushPara()
                out.append(.heading(id: nextID, level: 3, text: String(trimmed.dropFirst(4))))
                nextID += 1
            } else if trimmed.hasPrefix("## ") {
                flushPara()
                out.append(.heading(id: nextID, level: 2, text: String(trimmed.dropFirst(3))))
                nextID += 1
            } else if trimmed.hasPrefix("# ") {
                flushPara()
                out.append(.heading(id: nextID, level: 1, text: String(trimmed.dropFirst(2))))
                nextID += 1
            } else if trimmed.hasPrefix("> ") {
                flushPara()
                out.append(.quote(id: nextID, text: String(trimmed.dropFirst(2))))
                nextID += 1
            } else if let links = extractStandaloneLinks(trimmed) {
                flushPara()
                out.append(.actionLinks(id: nextID, links: links))
                nextID += 1
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushPara()
                out.append(.bullet(id: nextID, marker: "•", text: String(trimmed.dropFirst(2))))
                nextID += 1
            } else if let m = trimmed.firstMatch(of: /^(\d+\.)\s+(.+)$/) {
                flushPara()
                out.append(.bullet(id: nextID, marker: String(m.1), text: String(m.2)))
                nextID += 1
            } else {
                para.append(raw)
            }
        }
            flushPara()
            return out
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    HStack(spacing: 6) {
                        if level <= 2 {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(accent)
                                .frame(width: 3, height: level == 1 ? 16 : 13)
                        }
                        FeedInlineText(text, accent: accent)
                            .font(level == 1 ? .headline : (level == 2 ? .subheadline.bold() : .footnote.bold()))
                            .foregroundStyle(.primary)
                    }
                    .padding(.top, 6)
                case .quote(_, let text):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(accent.opacity(0.65))
                            .frame(width: 3)
                        FeedInlineText(text, accent: accent)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(StationTheme.fieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .bullet(_, let marker, let text):
                    HStack(alignment: .top, spacing: 8) {
                        if marker == "•" {
                            Circle()
                                .fill(accent.opacity(0.8))
                                .frame(width: 5, height: 5)
                                .padding(.top, 7)
                        } else {
                            Text(marker)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                                .frame(minWidth: 20, alignment: .leading)
                                .padding(.top, 1)
                        }
                        FeedInlineText(text, accent: accent)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineSpacing(3.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .actionLinks(_, let links):
                    HStack(spacing: 8) {
                        ForEach(Array(links.enumerated()), id: \.offset) { _, pair in
                            Link(destination: pair.1) {
                                HStack(spacing: 4) {
                                    Text(pair.0)
                                        .font(.caption.weight(.semibold))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .foregroundStyle(accent)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(accent.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                case .divider:
                    Divider().padding(.vertical, 4)
                case .paragraph(_, let text):
                    FeedInlineText(text, accent: accent)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(4)
                }
            }
        }
    }
}
