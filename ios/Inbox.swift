import CryptoKit
import Foundation

enum SIMLine: String, CaseIterable, Identifiable, Sendable {
    case tail1001 = "1001"
    case tail2002 = "2002"

    var id: String { rawValue }
    var tail: String { rawValue }
    var carrierName: String {
        switch self {
        case .tail1001: "中国移动"
        case .tail2002: "中国电信"
        }
    }
    var shortCarrierName: String { carrierName }
    func fullNumber(from lines: [String: String]?) -> String? {
        guard let v = lines?[rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else {
            return nil
        }
        return v
    }
    func displayNumber(from lines: [String: String]?) -> String {
        fullNumber(from: lines) ?? badgeTitle
    }
    var badgeTitle: String { "尾号 \(rawValue)" }
    var carrierServiceNumber: String { self == .tail2002 ? "10001" : "10086" }
    var trafficCommand: String { self == .tail2002 ? "108" : "CXLL" }
    var balanceCommand: String { self == .tail2002 ? "102" : "YE" }

    func simSlot(swapped: Bool) -> Int {
        switch self {
        case .tail1001: swapped ? 2 : 1
        case .tail2002: swapped ? 1 : 2
        }
    }
}

struct LineUsageReport: Identifiable, Sendable {
    let line: SIMLine
    let dataTotal: Double?
    let dataLeft: Double?
    let dataDate: Date?
    let dataSender: String?
    let balance: String?
    let spent: String?
    let billDate: Date?
    let billSender: String?

    var id: String { line.rawValue }
    var dataUsed: Double? {
        guard let total = dataTotal, let left = dataLeft else { return nil }
        return max(0, total - left)
    }
}

struct PickupInfo: Equatable, Sendable {
    let code: String
    let station: String?
    let carrier: String?
    let place: String?

    var subtitle: String {
        let parts = [carrier, place ?? station].compactMap { v -> String? in
            guard let s = v?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        return parts.isEmpty ? "快递取件" : parts.joined(separator: " · ")
    }
}

enum SMSCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case otp
    case pickup
    case call
    case normal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .otp: "验证码"
        case .pickup: "快递"
        case .call: "通话"
        case .normal: "普通"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full.fill"
        case .otp: "key.fill"
        case .pickup: "shippingbox.fill"
        case .call: "phone.fill"
        case .normal: "message.fill"
        }
    }
}

struct SMSLink: Equatable, Sendable {
    let displayText: String
    let url: URL
    let range: Range<String.Index>
}

private struct SMSAnalysis: Sendable {
    let signatureTitle: String?
    let displaySender: String
    let isCallReminder: Bool
    let isOutgoingCall: Bool
    let isCarrierService: Bool
    let category: SMSCategory
    let code: String?
    let pickup: PickupInfo?
}

private final class SMSAnalysisCache: @unchecked Sendable {
    static let shared = SMSAnalysisCache()
    private let cache = YoriLockedCache<SMSAnalysis>()

    func analysis(for sms: SMS) -> SMSAnalysis {
        let source = "\(sms.id)|\(sms.sender)|\(sms.body)|\(sms.sim_slot ?? "")"
        let digest = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return cache.value(for: digest) {
            let signatureTitle = sms.uncachedSignatureTitle
            let displaySender = sms.uncachedDisplaySender(signatureTitle: signatureTitle)
            let isCallReminder = sms.uncachedIsCallReminder
            let isOutgoingCall = sms.uncachedIsOutgoingCall
            let code = sms.uncachedCode
            let pickup = sms.uncachedPickup(signatureTitle: signatureTitle)
            let isCarrierService = sms.uncachedIsCarrierService(code: code)
            let category: SMSCategory = {
                if isCallReminder { return .call }
                if pickup != nil { return .pickup }
                if code != nil { return .otp }
                return .normal
            }()
            return SMSAnalysis(
                signatureTitle: signatureTitle,
                displaySender: displaySender,
                isCallReminder: isCallReminder,
                isOutgoingCall: isOutgoingCall,
                isCarrierService: isCarrierService,
                category: category,
                code: code,
                pickup: pickup
            )
        }
    }
}

struct AppReleaseInfo: Decodable, Sendable, Equatable {
    let available: Bool
    let version: String?
    let build_version: String?
    let date: String?
    let notes: String?
    let size: Int64?
    let sha256: String?
    let source_url: String?
    let download_url: String?
    let sidestore_install_url: String?
    let sidestore_source_url: String?

    func isNewer(thanVersion localVersion: String, build localBuild: String) -> Bool {
        guard available, let remoteVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines), !remoteVersion.isEmpty else {
            return false
        }
        let rParts = Self.parseSemVer(remoteVersion)
        let lParts = Self.parseSemVer(localVersion)
        for i in 0..<3 {
            if rParts[i] != lParts[i] {
                return rParts[i] > lParts[i]
            }
        }
        if let rb = Int(build_version ?? ""), let lb = Int(localBuild) {
            return rb > lb
        }
        return false
    }

    private static func parseSemVer(_ raw: String) -> [Int] {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "v", with: "", options: [.anchored, .caseInsensitive])
        let comps = cleaned.split(separator: ".").map { part -> Int in
            let digits = part.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
        return [
            comps.count > 0 ? comps[0] : 0,
            comps.count > 1 ? comps[1] : 0,
            comps.count > 2 ? comps[2] : 0,
        ]
    }
}

struct SMS: Codable, Identifiable, Equatable {
    let id: Int
    let sender: String
    let body: String
    let received_at: Int

    var read: Bool? = nil
    var picked_up: Bool? = nil
    var status: String? = nil
    var source: String? = nil
    var sim_slot: String? = nil

    var simLine: SIMLine {
        let raw = (sim_slot ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = raw.uppercased()
        if raw.contains("1001") || raw.contains("移动") || upper.contains("CMCC") { return .tail1001 }
        if raw.contains("2002") || raw.contains("电信") || upper.contains("CTCC") { return .tail2002 }
        if upper.contains("SIM1") { return .tail1001 }
        if upper.contains("SIM2") { return .tail2002 }
        if sender == "10001" { return .tail2002 }
        if sender == "10086" { return .tail1001 }
        return source == "k40" ? .tail1001 : .tail2002
    }

    var sourceBadgeTitle: String { simLine.badgeTitle }
    var threadKey: String { "\(simLine.rawValue)|\(sender)" }
    var date: Date { Date(timeIntervalSince1970: Double(received_at)) }

    fileprivate var uncachedSignatureTitle: String? {
        guard let m = body.firstMatch(of: /^[\s]*[【\[]([^】\]]{2,16})[】\]]/) else { return nil }
        let name = String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    fileprivate func uncachedDisplaySender(signatureTitle: String?) -> String {
        if let sig = signatureTitle, sender.hasPrefix("106") || sender.count >= 11 {
            return sig
        }
        return sender
    }

    fileprivate var uncachedIsCallReminder: Bool {
        body.contains("通话类型") || body.contains("通话时间") || body.contains("来电提醒") || body.contains("未接来电")
    }

    fileprivate var uncachedIsOutgoingCall: Bool {
        body.contains("去电拨出") || body.contains("去电挂机")
    }

    fileprivate func uncachedIsCarrierService(code: String?) -> Bool {
        let normalized = sender.replacingOccurrences(of: "+86", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let carrierSenders: Set<String> = ["10086", "10001", "10010", "10000", "10086100", "1008611", "1008600"]
        guard carrierSenders.contains(normalized) else { return false }
        // Keep carrier OTP messages visible in the main inbox.
        return code == nil
    }

    fileprivate var uncachedCode: String? {
        let cleaned = body.replacing(/[【\[][^】\]]{1,24}[】\]]/, with: " ")

        if let m = cleaned.firstMatch(of: /\b(?:G|FB|MS|WA|TG|X)-([0-9]{4,8})\b/.ignoresCase()) {
            return String(m.1)
        }
        if let m = cleaned.firstMatch(of: /(?:验证码|验证密码|校验码|动态码|动态密码|确认码|安全码|登录码|认证码|认证密码|随机码|随机密码|短信密码|一次性密码|激活码|授权码|verification\s*code|security\s*code|account\s*code|passcode|one[- ]?time\s*(?:pass)?code|otp|\bpin\b|code\s*(?:is)?)\D{0,20}([0-9]{4,8})(?![0-9])/.ignoresCase()) {
            return String(m.1)
        }
        if let m = cleaned.firstMatch(of: /(?:#|＃)\s*([0-9]{4,8})(?![0-9])/) {
            return String(m.1)
        }
        if let m = cleaned.firstMatch(of: /(?:^|[^0-9])([0-9]{4,8})(?![0-9])[^0-9]{0,24}(?:是|为)?\s*(?:您|你)?(?:的)?(?:\s*[A-Za-z0-9\p{Han}]{0,14})?\s*(?:验证码|验证密码|校验码|动态码|动态密码|确认码|安全码|登录码|认证码|认证密码|随机码|一次性密码|verification\s*code|passcode|otp)/.ignoresCase()) {
            return String(m.1)
        }

        let hasContext = cleaned.firstMatch(of: /验证|校验|动态码|动态密码|确认码|安全码|随机码|verification\s*code|passcode|\botp\b/.ignoresCase()) != nil
        guard hasContext else { return nil }

        let stripped = cleaned
            .replacing(/\b20\d{2}[-\/年]\d{1,2}(?:[-\/月]\d{1,2})?/, with: " ")
            .replacing(/\d{1,2}:\d{2}(?::\d{2})?/, with: " ")
            .replacing(/\b\d+\s*(?:分钟|小时|秒|min|minutes|hrs?)\b/.ignoresCase(), with: " ")
            .replacing(/(?:\+?86)?1[3-9]\d{9}\b/, with: " ")
            .replacing(/\b10\d{3,}\b/, with: " ")

        var unique: [String] = []
        for match in stripped.matches(of: /(?:^|[^0-9])([0-9]{4,8})(?![0-9])/) {
            let val = String(match.1)
            if val.firstMatch(of: /^20\d{2}$/) != nil { continue }
            if !unique.contains(val) { unique.append(val) }
        }
        return unique.count == 1 ? unique[0] : nil
    }

    fileprivate func uncachedPickup(signatureTitle: String?) -> PickupInfo? {
        let pickupContextKeywords = ["快递", "包裹", "快件", "驿站", "驿小哥", "菜鸟", "丰巢", "兔喜", "妈妈驿站", "速递易", "合作点", "代收点", "自提", "取件", "取货", "提货", "快递柜"]
        guard pickupContextKeywords.contains(where: { body.contains($0) }) else { return nil }
        // Avoid misclassifying pure OTPs or status notices without pickup actions
        let actionKeywords = ["取件码", "取货码", "提货码", "开箱码", "领取码", "凭码", "可凭", "凭", "货架", "取件", "领取", "自提"]
        guard actionKeywords.contains(where: { body.contains($0) }) else { return nil }

        let extractedCode: String? = {
            // 1. Explicit pickup-code keyword followed by hyphenated shelf code (e.g. 76-2-2016, A-12-304)
            if let m = body.firstMatch(of: /(?:取件码|取货码|提货码|开箱码|领取码|凭码|可凭|请凭|凭|货架号?)[：:为是\s]*([A-Za-z0-9]{1,4}(?:-[A-Za-z0-9]{1,5}){1,2})(?![A-Za-z0-9-])/) {
                return String(m.1)
            }
            // 2. Explicit pickup-code keyword followed by 4-8 alphanumeric/numeric code (e.g. 取件码 629184, 凭629184取件)
            if let m = body.firstMatch(of: /(?:取件码|取货码|提货码|开箱码|领取码|凭码)[：:为是\s]*([0-9]{4,8})(?![0-9])/) {
                return String(m.1)
            }
            if let m = body.firstMatch(of: /(?:可凭|请凭|凭)[：:\s]*([0-9]{4,8})(?=\s*(?:到店|取件|取货|领取|开箱))/) {
                return String(m.1)
            }
            // 3. Standalone 3-part shelf code inside a pickup SMS (e.g. 76-2-2016)
            if let m = body.firstMatch(of: /(?:^|[^A-Za-z0-9-])([A-Za-z0-9]{1,3}-[0-9]{1,3}-[0-9]{2,5})(?![A-Za-z0-9-])/) {
                return String(m.1)
            }
            return nil
        }()

        guard let code = extractedCode, !code.isEmpty else { return nil }

        let carriers = ["顺丰", "京东", "中通", "圆通", "申通", "韵达", "极兔", "邮政", "EMS", "德邦", "丹鸟", "跨越"]
        let carrier = carriers.first(where: { body.localizedCaseInsensitiveContains($0) })
        let place: String? = {
            if let m = body.firstMatch(of: /(?:已到|已到达|已放入|已存至|送至|到)([^，,。；;！!\n]{2,22}(?:合作点|驿站|快递柜|代收点|自提点|自提柜|丰巢柜?))/) {
                return String(m.1)
            }
            return nil
        }()
        return PickupInfo(code: code, station: signatureTitle, carrier: carrier, place: place)
    }

    var signatureTitle: String? { SMSAnalysisCache.shared.analysis(for: self).signatureTitle }
    var displaySender: String { SMSAnalysisCache.shared.analysis(for: self).displaySender }
    var isCallReminder: Bool { SMSAnalysisCache.shared.analysis(for: self).isCallReminder }
    var isOutgoingCall: Bool { SMSAnalysisCache.shared.analysis(for: self).isOutgoingCall }
    var isCarrierService: Bool { SMSAnalysisCache.shared.analysis(for: self).isCarrierService }
    var category: SMSCategory { SMSAnalysisCache.shared.analysis(for: self).category }
    var code: String? { SMSAnalysisCache.shared.analysis(for: self).code }
    var pickup: PickupInfo? { SMSAnalysisCache.shared.analysis(for: self).pickup }

    private static let linkRegex: NSRegularExpression = {
        let pattern = #"(?:https?://[^\s\p{Han}<>"'‘’“”（）【】《》，。；！？、]+|(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:cn|com|net|org|co|cc|me|io|im|tv|hk|tw|app|xyz|vip|top|icu|shop|gov|edu|site|link|work|club|info|biz|la|gg|to|ly|gl|be|in|jp|uk|de|fr)(?:\.[a-z]{2})?(?:/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]*)?)"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    static func extractLinks(in text: String) -> [SMSLink] {
        let ns = text as NSString
        let matches = linkRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [SMSLink] = []
        let trimChars = CharacterSet(charactersIn: ".,;:!?)]}")
        for m in matches {
            guard var range = Range(m.range, in: text) else { continue }
            if range.lowerBound > text.startIndex {
                let prev = text[text.index(before: range.lowerBound)]
                if prev == "@" || prev == "/" || prev == "." || prev == "_" || prev == "-" || prev.isASCII && (prev.isLetter || prev.isNumber) {
                    continue
                }
            }
            var raw = String(text[range])
            while let last = raw.unicodeScalars.last, trimChars.contains(last) {
                raw.removeLast()
                range = range.lowerBound..<text.index(before: range.upperBound)
            }
            guard !raw.isEmpty else { continue }
            let lower = raw.lowercased()
            let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
            if !hasScheme && !lower.hasPrefix("www.") && !raw.contains("/") {
                continue
            }
            let urlString = hasScheme ? raw : "https://\(raw)"
            guard let url = URL(string: urlString), url.host != nil else { continue }
            out.append(SMSLink(displayText: raw, url: url, range: range))
        }
        return out
    }

    var links: [SMSLink] { Self.extractLinks(in: body) }
}

struct Inbox: Codable, Equatable {
    let messages: [SMS]
    let bark: Bool

    var has_more: Bool? = nil
    var lines: [String: String]? = nil

    var threads: [[SMS]] {
        InboxThreadCache.shared.threads(for: messages)
    }

    private var currentReports: [SMS] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = Date()
        return messages.filter {
            $0.sender == "10086" && calendar.isDate($0.date, equalTo: now, toGranularity: .month)
        }.sorted { ($0.received_at, $0.id) > ($1.received_at, $1.id) }
    }

    private static func gigabytes(_ number: Substring, _ unit: Substring) -> Double? {
        guard let amount = Double(number), amount.isFinite else { return nil }
        switch unit.uppercased().first {
        case "M": return amount / 1024
        case "K": return amount / (1024 * 1024)
        default: return amount
        }
    }

    private static func parseMobileData(_ sms: SMS) -> (total: Double, left: Double)? {
        guard sms.body.contains("通用流量") else { return nil }
        let text = sms.body.uppercased().filter { !$0.isWhitespace }
        guard let match = text.firstMatch(of: /(?:国内)?通用流量(?:总量|合计|共计|共|总计|为)?[：:]?([0-9]+(?:\.[0-9]+)?)(GB?|MB?|KB?)[,，、;；。]?(?:已用[0-9.]+[GMK]B?[,，、;；。]?)?(?:剩余|可用|还剩)(?:流量)?[：:]?([0-9]+(?:\.[0-9]+)?)(GB?|MB?|KB?)/)
        else { return nil }
        guard let total = gigabytes(match.1, match.2), let left = gigabytes(match.3, match.4),
              total > 0, left <= total else { return nil }
        return (total, left)
    }

    private static func parseTelecomData(_ sms: SMS) -> (total: Double, left: Double)? {
        let lines = sms.body.components(separatedBy: CharacterSet(charactersIn: "\n；;"))
        var total: Double = 0
        var used: Double = 0
        var matched = 0
        for raw in lines {
            let line = raw.filter { !$0.isWhitespace }
            guard line.contains("上网") || line.contains("流量") else { continue }
            guard !line.contains("定向") else { continue }
            guard let m = line.firstMatch(of: /共([0-9]+(?:\.[0-9]+)?)(GB?|MB?|KB?)[,，、]?已用([0-9]+(?:\.[0-9]+)?)(GB?|MB?|KB?)/.ignoresCase()) else {
                continue
            }
            guard let itemTotal = gigabytes(m.1, m.2), let itemUsed = gigabytes(m.3, m.4),
                  itemTotal > 0, itemUsed <= itemTotal else { continue }
            total += itemTotal
            used += itemUsed
            matched += 1
        }
        guard matched > 0, total > 0 else { return nil }
        return (total, max(0, total - used))
    }

    private static func parseData(_ sms: SMS) -> (total: Double, left: Double)? {
        if sms.body.contains("通用流量") {
            return parseMobileData(sms)
        }
        if sms.sender == "10001" || sms.body.contains("套餐内免费量") {
            return parseTelecomData(sms)
        }
        return nil
    }

    private static func parseBill(_ sms: SMS) -> (spent: String?, balance: String)? {
        guard sms.body.contains("余额") else { return nil }
        let text = sms.body.filter { !$0.isWhitespace }
        guard let balance = text.firstMatch(of: /(?:可用|账户|话费|当前|帐户)?余额(?:为|是)?[：:]?(-?[0-9]+(?:\.[0-9]+)?)元/) else { return nil }
        let spent = text.firstMatch(of: /本月(?:已产生|产生|已用|消费)?话费(?:为|是)?[：:]?([0-9]+(?:\.[0-9]+)?)元/)
        return (spent.map { String($0.1) }, String(balance.1))
    }

    var dataReport: (total: Double, left: Double, date: Date)? {
        guard let sms = currentReports.first(where: { $0.body.contains("通用流量") }),
              let parsed = Self.parseMobileData(sms) else { return nil }
        return (parsed.total, parsed.left, sms.date)
    }

    var bill: (spent: String?, balance: String, date: Date)? {
        guard let sms = currentReports.first(where: { $0.body.contains("余额") }),
              let parsed = Self.parseBill(sms) else { return nil }
        return (parsed.spent, parsed.balance, sms.date)
    }

    var usageReportsByLine: [LineUsageReport] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = Date()
        let carrierSenders: Set<String> = ["10086", "10001", "10010"]
        let current = messages.filter {
            carrierSenders.contains($0.sender) && calendar.isDate($0.date, equalTo: now, toGranularity: .month)
        }.sorted { ($0.received_at, $0.id) > ($1.received_at, $1.id) }

        let order: [SIMLine] = [.tail1001, .tail2002]
        return order.compactMap { line in
            let group = current.filter { $0.simLine == line }
            let dataSMS = group.first(where: { $0.body.contains("通用流量") || $0.body.contains("套餐内免费量") || ($0.sender == "10001" && $0.body.contains("国内上网")) })
            let dataParsed = dataSMS.flatMap(Self.parseData)
            let billSMS = group.first(where: { Self.parseBill($0) != nil })
            let billParsed = billSMS.flatMap(Self.parseBill)
            guard dataParsed != nil || billParsed != nil else { return nil }
            return LineUsageReport(
                line: line,
                dataTotal: dataParsed?.total,
                dataLeft: dataParsed?.left,
                dataDate: dataParsed != nil ? dataSMS?.date : nil,
                dataSender: dataParsed != nil ? dataSMS?.sender : nil,
                balance: billParsed?.balance,
                spent: billParsed?.spent,
                billDate: billParsed != nil ? billSMS?.date : nil,
                billSender: billParsed != nil ? billSMS?.sender : nil
            )
        }
    }

    func appending(_ older: Inbox) throws -> Inbox {
        guard let before = messages.map(\.id).min(),
              older.messages.allSatisfy({ $0.id < before }),
              !older.messages.isEmpty || older.has_more != true else {
            throw URLError(.cannotParseResponse)
        }
        return Inbox(messages: messages + older.messages, bark: bark,
                     has_more: older.has_more, lines: lines ?? older.lines)
    }
}

private final class InboxThreadCache: @unchecked Sendable {
    static let shared = InboxThreadCache()
    private let cache = YoriLockedCache<[[SMS]]>()

    func threads(for messages: [SMS]) -> [[SMS]] {
        let key = messages.map { "\($0.id):\($0.received_at):\($0.sender):\($0.sim_slot ?? "")" }.joined(separator: "|")
        return cache.value(for: key) {
            Dictionary(grouping: messages, by: \.threadKey).values.sorted {
                ($0.first?.date ?? .distantPast) > ($1.first?.date ?? .distantPast)
            }
        }
    }
}

actor AuthCoordinator {
    static let shared = AuthCoordinator()

    private var generation: UInt64 = 0
    private var inFlightRefresh: Task<Bool, Never>?

    func currentGeneration() -> UInt64 { generation }
    func isCurrent(_ gen: UInt64) -> Bool { generation == gen }

    static func clearRelayCookies() {
        guard let cookies = HTTPCookieStorage.shared.cookies else { return }
        for cookie in cookies where cookie.domain.lowercased() == API.root.host {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    enum LoginError: Error {
        case persistenceFailed
    }

    func login(password: String) async throws -> Bool {
        generation &+= 1
        let startGen = generation
        let previous = inFlightRefresh
        inFlightRefresh = nil
        previous?.cancel()
        _ = await previous?.value
        guard generation == startGen else { throw CancellationError() }
        _ = try await API.request("login", password: password)
        guard generation == startGen else {
            Self.clearRelayCookies()
            throw URLError(.userAuthenticationRequired)
        }
        guard KeychainStore.save(password, for: .inboxPassword) else {
            throw LoginError.persistenceFailed
        }
        return true
    }

    func logout() async -> Bool {
        generation &+= 1
        let previous = inFlightRefresh
        inFlightRefresh = nil
        previous?.cancel()
        let inboxCleared = KeychainStore.delete(.inboxPassword)
        _ = await previous?.value
        _ = try? await API.request("logout")
        Self.clearRelayCookies()
        return inboxCleared
    }

    func reauthenticateIfNeeded() async -> Bool {
        if let existing = inFlightRefresh {
            let session = generation
            let refreshed = await existing.value
            return session == generation && refreshed
        }
        let startGen = generation
        guard let saved = KeychainStore.load(.inboxPassword), !saved.isEmpty else {
            return false
        }
        let task = Task<Bool, Never> {
            do {
                _ = try await API.request("login", password: saved)
                return true
            } catch URLError.userAuthenticationRequired {
                guard generation == startGen else { return false }
                KeychainStore.delete(.inboxPassword)
                return false
            } catch {
                return false
            }
        }
        inFlightRefresh = task
        let ok = await task.value
        guard generation == startGen else { return false }
        inFlightRefresh = nil
        return ok
    }
}

struct RelayHealth: Decodable, Sendable {
    struct Checks: Decodable, Sendable {
        struct Simple: Decodable, Sendable { let ok: Bool }
        struct Configured: Decodable, Sendable { let configured: Bool; let ok: Bool?; let encrypted: Bool? }
        struct Delivery: Decodable, Sendable { let ok: Bool; let running: Bool; let pending: Int; let failed: Int }
        struct TLS: Decodable, Sendable { let ok: Bool; let remaining_days: Int }

        let database: Simple
        let bark: Configured
        let delivery: Delivery
        let k40: Configured?
        let pbox: Configured?
                let dns: Configured
        let filters: Simple
        let tls: TLS
    }

    let status: String
    let checks: Checks
}

struct K40BatteryStatus: Decodable, Sendable {
    struct Info: Decodable, Sendable {
        let level: String?
        let status: String?
        let plugged: String?
        let temperature: String?
        let voltage: String?
        let health: String?
    }
    let configured: Bool
    let online: Bool
    let data: Info?
    let error: String?

    var summaryText: String {
        if !configured { return "未配置 K40 隧道" }
        if !online { return "红米 K40 离线" }
        let parts = [data?.level, data?.status, data?.temperature].compactMap { v -> String? in
            guard let t = v?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t != "未知" else { return nil }
            return t
        }
        return parts.isEmpty ? "红米 K40 在线" : "K40 在线 · " + parts.joined(separator: " · ")
    }
}

struct K40CallRecord: Decodable, Identifiable, Sendable {
    let name: String?
    let number: String?
    let dateLong: Int64?
    let duration: Int?
    let type: Int?
    let simId: Int?

    var id: String { "\(number ?? "")-\(dateLong ?? 0)-\(duration ?? 0)" }
    var displayName: String {
        if let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, n != number {
            return "\(n) (\(number ?? ""))"
        }
        return number ?? "未知号码"
    }
    var date: Date? {
        guard let ms = dateLong, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }
    var typeLabel: String {
        switch type {
        case 1: "呼入"
        case 2: "呼出"
        case 3: "未接"
        case 5: "拒接"
        default: "通话"
        }
    }
    var isMissed: Bool { type == 3 || type == 5 }
}

struct PboxAttachment: Codable, Sendable, Equatable {
    let name: String
    let mime: String
    let size: Int
    let previewable: Bool?

    var isImage: Bool { mime.lowercased().hasPrefix("image/") }
    var formattedSize: String {
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return String(format: "%.1f KB", Double(size) / 1024.0) }
        return String(format: "%.1f MB", Double(size) / (1024.0 * 1024.0))
    }
}

struct PboxItem: Codable, Identifiable, Sendable, Equatable {
    let id: Int
    let text: String?
    let source_label: String?
    let created_at: Int
    var read_at: Int?
    let link_title: String?
    var ai_status: String?
    let ai_summary: String?
    let attachment: PboxAttachment?

    var date: Date { Date(timeIntervalSince1970: Double(created_at)) }
    var isUnread: Bool { (read_at ?? 0) == 0 }
}

struct PboxListResponse: Decodable, Sendable {
    let items: [PboxItem]
    let has_more: Bool?
}

enum LocalCache {
    private static let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("yori-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private static func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name)
    }

    private final class EpochCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        func current() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func advance() {
            lock.lock()
            value &+= 1
            lock.unlock()
        }
    }

    private static let ioQueue = DispatchQueue(label: "com.example.yori.localcache.io", qos: .utility)
    private static let epochCounter = EpochCounter()

    private static func currentEpoch() -> UInt64 {
        epochCounter.current()
    }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = try? Data(contentsOf: fileURL(for: key)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func loadAsync<T: Decodable & Sendable>(_ type: T.Type, key: String) async -> T? {
        await Task.detached(priority: .utility) {
            load(type, key: key)
        }.value
    }

    static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let captured = currentEpoch()
        ioQueue.sync {
            guard captured == currentEpoch() else { return }
            try? data.write(to: fileURL(for: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        scheduleCleanup()
    }

    static func saveAsync<T: Encodable & Sendable>(_ value: T, key: String) {
        let captured = currentEpoch()
        guard let data = try? JSONEncoder().encode(value) else { return }
        ioQueue.async {
            guard captured == currentEpoch() else { return }
            try? data.write(to: fileURL(for: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            cleanupLocked()
        }
    }

    static func loadData(key: String) -> Data? {
        try? Data(contentsOf: fileURL(for: key))
    }

    static func saveData(_ data: Data, key: String) {
        let captured = currentEpoch()
        ioQueue.sync {
            guard captured == currentEpoch() else { return }
            try? data.write(to: fileURL(for: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        scheduleCleanup()
    }

    static func loadDataAsync(key: String) async -> Data? {
        await Task.detached(priority: .utility) {
            loadData(key: key)
        }.value
    }

    static func saveDataAsync(_ data: Data, key: String) {
        let captured = currentEpoch()
        ioQueue.async {
            guard captured == currentEpoch() else { return }
            try? data.write(to: fileURL(for: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            cleanupLocked()
        }
    }

    private static func scheduleCleanup() {
        let captured = currentEpoch()
        ioQueue.async {
            guard captured == currentEpoch() else { return }
            cleanupLocked()
        }
    }

    private static func cleanupLocked() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let now = Date()
        let valid = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize,
                  let modified = values.contentModificationDate else { return nil }
            if now.timeIntervalSince(modified) > 14 * 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return (url, size, modified)
        }.sorted { $0.2 < $1.2 }
        var total = valid.reduce(0) { $0 + $1.1 }
        for item in valid where total > 64 * 1024 * 1024 {
            try? FileManager.default.removeItem(at: item.0)
            total -= item.1
        }
    }

    static func clearAll() {
        epochCounter.advance()
        ioQueue.sync {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

struct API {
    static let root: URL = {
        if let env = ProcessInfo.processInfo.environment["YORI_API_ROOT"], let url = URL(string: env) {
            return url
        }
        return URL(string: "https://yori.example.com:19443/api/")!
    }()

    static func request(_ path: String, password: String? = nil, before: Int? = nil, ids: [Int]? = nil) async throws -> Data {
        var url = root.appendingPathComponent(path)
        if let before { url.append(queryItems: [URLQueryItem(name: "before", value: String(before))]) }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        if path != "messages" && path != "health" { request.httpMethod = "POST" }
        if let ids {
            request.httpBody = try JSONEncoder().encode(["ids": ids])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let password {
            request.httpBody = try JSONEncoder().encode(["password": password])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let prepared = request
        let (data, statusCode) = try await APIClient.perform(
            { prepared },
            retryUnauthorized: path != "login" && path != "logout"
        )
        switch statusCode {
        case 200, 204: return data
        case 401: throw URLError(.userAuthenticationRequired)
        default: throw URLError(.badServerResponse)
        }
    }

    static func messages(before: Int? = nil) async throws -> Inbox {
        let data: Data
        do {
            data = try await request("messages", before: before)
        } catch URLError.userAuthenticationRequired {
            guard await AuthCoordinator.shared.reauthenticateIfNeeded() else {
                if KeychainStore.load(.inboxPassword) != nil { throw URLError(.cannotConnectToHost) }
                throw URLError(.userAuthenticationRequired)
            }
            data = try await request("messages", before: before)
        }
        return try JSONDecoder().decode(Inbox.self, from: data)
    }

    static func health() async throws -> RelayHealth {
        func fetchOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: root.appendingPathComponent("health"))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http.statusCode)
        }

        var (data, code) = try await fetchOnce()
        if code == 401 {
            guard await AuthCoordinator.shared.reauthenticateIfNeeded() else {
                if KeychainStore.load(.inboxPassword) != nil { throw URLError(.cannotConnectToHost) }
                throw URLError(.userAuthenticationRequired)
            }
            (data, code) = try await fetchOnce()
        }
        guard code == 200 || code == 503 else {
            if code == 401 { throw URLError(.userAuthenticationRequired) }
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(RelayHealth.self, from: data)
    }

    static func k40Battery() async throws -> K40BatteryStatus {
        func fetchOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: root.appendingPathComponent("k40/battery"))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 12
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http.statusCode)
        }
        var (data, code) = try await fetchOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            (data, code) = try await fetchOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(K40BatteryStatus.self, from: data)
    }

    static func k40Calls() async throws -> [K40CallRecord] {
        struct Wrapper: Decodable {
            let ok: Bool?
            let data: [K40CallRecord]?
            let error: String?
        }
        func fetchOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: root.appendingPathComponent("k40/calls"))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 12
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http.statusCode)
        }
        var (data, code) = try await fetchOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            (data, code) = try await fetchOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        let wrapped = try? JSONDecoder().decode(Wrapper.self, from: data)
        guard code == 200, wrapped?.ok == true else {
            throw NSError(domain: "K40Calls", code: code, userInfo: [
                NSLocalizedDescriptionKey: wrapped?.error ?? "无法读取 K40 通话记录（HTTP \(code)）"
            ])
        }
        return wrapped?.data ?? []
    }

    static func sendK40SMS(to number: String, body: String, simSlot: Int = 1) async throws -> String {
        struct SendPayload: Encodable {
            let phone_numbers: String
            let msg_content: String
            let sim_slot: Int
        }
        struct SendResponse: Decodable {
            let ok: Bool?
            let msg: String?
            let error: String?
        }
        let encoded = try JSONEncoder().encode(SendPayload(phone_numbers: number, msg_content: body, sim_slot: simSlot))
        func sendOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: root.appendingPathComponent("k40/sms/send"))
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = encoded
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http.statusCode)
        }

        var (data, code) = try await sendOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            (data, code) = try await sendOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        let parsed = try? JSONDecoder().decode(SendResponse.self, from: data)
        guard code == 200, parsed?.ok == true else {
            let reason = parsed?.error ?? "K40 发信失败（HTTP \(code)）"
            throw NSError(domain: "K40SMS", code: code, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        return parsed?.msg ?? "已提交 K40 发送"
    }

    static func setPickedUp(id: Int, pickedUp: Bool) async throws {
        struct Payload: Encodable {
            let id: Int
            let picked_up: Bool
        }
        let body = try JSONEncoder().encode(Payload(id: id, picked_up: pickedUp))
        func sendOnce() async throws -> Int {
            var request = URLRequest(url: root.appendingPathComponent("pickup"))
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        var code = try await sendOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            code = try await sendOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 || code == 204 else { throw URLError(.badServerResponse) }
    }

    static func deleteMessages(ids: [Int]) async throws {
        guard !ids.isEmpty else { return }
        let body = try JSONEncoder().encode(["ids": ids])
        func sendOnce() async throws -> Int {
            var request = URLRequest(url: root.appendingPathComponent("messages/delete"))
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        var code = try await sendOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            code = try await sendOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 || code == 204 else { throw URLError(.badServerResponse) }
    }

    static func pboxItems(limit: Int = 40, search: String = "") async throws -> [PboxItem] {
        var components = URLComponents(url: root.appendingPathComponent("pbox/items"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "search", value: trimmed)) }
        components.queryItems = items
        let url = components.url!
        func fetchOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        var (data, code) = try await fetchOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            (data, code) = try await fetchOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(PboxListResponse.self, from: data).items
    }

    static func sendPbox(text: String, fileData: Data? = nil, fileName: String? = nil, mimeType: String? = nil) async throws {
        let requestID = UUID().uuidString
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = root.appendingPathComponent("pbox/items")
        let contentType: String
        let body: Data
        if let fileData, let fileName {
            let boundary = "----SMSStationBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            contentType = "multipart/form-data; boundary=\(boundary)"
            var payload = Data()
            func append(_ s: String) { payload.append(Data(s.utf8)) }
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"request_id\"\r\n\r\n\(requestID)\r\n")
            if !trimmed.isEmpty {
                append("--\(boundary)\r\nContent-Disposition: form-data; name=\"text\"\r\n\r\n\(trimmed)\r\n")
            }
            let safeName = fileName.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\n", with: "_")
            let mime = (mimeType?.isEmpty == false ? mimeType! : "application/octet-stream")
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(mime)\r\n\r\n")
            payload.append(fileData)
            append("\r\n--\(boundary)--\r\n")
            body = payload
        } else {
            contentType = "application/json; charset=utf-8"
            body = try JSONEncoder().encode(["text": trimmed, "request_id": requestID])
        }
        func sendOnce() async throws -> Int {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 120
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        var code = try await sendOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            code = try await sendOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 || code == 201 else { throw URLError(.badServerResponse) }
    }

    static func pboxAction(path: String, method: String = "POST") async throws {
        let url = root.appendingPathComponent(path)
        func sendOnce() async throws -> Int {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        var code = try await sendOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            code = try await sendOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard (200...299).contains(code) else { throw URLError(.badServerResponse) }
    }

    static func appRelease() async throws -> AppReleaseInfo {
        let url = root.appendingPathComponent("app/release")
        func fetchOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        var (data, code) = try await fetchOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            (data, code) = try await fetchOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(AppReleaseInfo.self, from: data)
    }

    static func downloadPboxFile(id: Int, suggestedName: String) async throws -> URL {
        let url = root.appendingPathComponent("pbox/items/\(id)/file")
        func fetchOnce() async throws -> (Data, Int) {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 120
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        var (data, code) = try await fetchOnce()
        if code == 401, await AuthCoordinator.shared.reauthenticateIfNeeded() {
            (data, code) = try await fetchOnce()
        }
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard code == 200 else { throw URLError(.badServerResponse) }
        let normalized = suggestedName
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let candidate = normalized.isEmpty ? "" : URL(fileURLWithPath: normalized).lastPathComponent
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = (candidate.isEmpty || candidate == "." || candidate == "..") ? "item-\(id)" : candidate
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pbox-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(safeName)
        try data.write(to: dest, options: .atomic)
        return dest
    }

    static func listenEvents(
        path: String = "events",
        onUnauthorized: (@Sendable () async -> Void)? = nil,
        onMessage: @escaping @Sendable () async -> Void
    ) async {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = URLSession.shared.configuration.httpCookieStorage
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 75
        config.timeoutIntervalForResource = 0
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var backoffSeconds: UInt64 = 1
        var hadConnectedBefore = false

        while !Task.isCancelled {
            var request = URLRequest(url: root.appendingPathComponent(path))
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if http.statusCode == 401 {
                    if await AuthCoordinator.shared.reauthenticateIfNeeded() {
                        continue
                    }
                    await onUnauthorized?()
                    return
                }
                guard http.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                backoffSeconds = 1
                if hadConnectedBefore {
                    await onMessage()
                }
                hadConnectedBefore = true
                var pendingNotification = false
                var lastNotification = ContinuousClock.now
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if line.hasPrefix("data:") {
                        pendingNotification = true
                        let now = ContinuousClock.now
                        if now - lastNotification >= .milliseconds(250) {
                            await onMessage()
                            pendingNotification = false
                            lastNotification = now
                        }
                    }
                }
                if pendingNotification { await onMessage() }
            } catch is CancellationError {
                return
            } catch {
                // Reconnect with short exponential backoff while app stays in foreground.
            }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(backoffSeconds))
            backoffSeconds = min(backoffSeconds * 2, 5)
        }
    }
}
