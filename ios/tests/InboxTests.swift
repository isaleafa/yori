import Foundation

@main
struct InboxTests {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let first = Int(calendar.dateInterval(of: .month, for: Date())!.start.timeIntervalSince1970)
        func message(_ id: Int, _ body: String, _ sender: String = "10086") -> SMS {
            SMS(id: id, sender: sender, body: body, received_at: first + id - 2)
        }
        let old = message(1, "当前可用余额99元，本月国内通用流量共100GB，剩余99GB")
        let previous = Inbox(messages: [old], bark: true)
        precondition(previous.bill == nil && previous.dataReport == nil)
        let sms = message(2, "当前可用余额-10.00元，本月产生话费90.00元，本月国内通用流量共100 GB，剩余500 MB")
        let current = Inbox(messages: [sms, old], bark: true)
        precondition(current.bill?.balance == "-10.00" && current.bill?.spent == "90.00")
        precondition(current.dataReport?.left == 500.0 / 1024)
        let example = message(3, "本月国内通用流量共630.00GB，剩余401.60GB，定向流量剩余30.00GB")
        precondition(Inbox(messages: [example], bark: true).dataReport?.left == 401.6)
        let bad = message(4, "通用流量共2GB，剩余3GB。余额待更新")
        let invalid = Inbox(messages: [sms, bad], bark: true)
        precondition(invalid.dataReport == nil && invalid.bill == nil)
        let spoof = message(5, sms.body, "106")
        precondition(Inbox(messages: [spoof], bark: false).bill == nil)
        let page = Inbox(messages: [example], bark: false, has_more: true)
        let combined = try page.appending(current)
        precondition(combined.messages.map(\.id) == [3, 2, 1])
        do {
            _ = try page.appending(page)
            fatalError("Overlapping cursor accepted")
        } catch URLError.cannotParseResponse {}
        let legacy = Data(#"{"messages":[{"sender":"10086","body":"test","id":1,"received_at":100}],"bark":true}"#.utf8)
        let decoded = try JSONDecoder().decode(Inbox.self, from: legacy)
        precondition(decoded.messages.first?.read == nil && decoded.has_more == nil)
        precondition(decoded.messages.first?.simLine == .tail1001)
        let telecomSMS = SMS(id: 2, sender: "10001", body: "hi", received_at: 200, source: "k40", sim_slot: "2002")
        precondition(telecomSMS.simLine == .tail2002 && telecomSMS.sourceBadgeTitle == "尾号 2002")
        precondition(SIMLine.tail1001.simSlot(swapped: false) == 1 && SIMLine.tail1001.simSlot(swapped: true) == 2)
        precondition(SIMLine.tail2002.simSlot(swapped: false) == 2 && SIMLine.tail2002.simSlot(swapped: true) == 1)

        // Pickup code extraction & anti-false-positive checks
        let sf1 = SMS(id: 10, sender: "106942200288720", body: "【驿小哥】您好，您的顺丰快递5907已到海思路999号华东理工顺丰合作点，可凭76-2-2016到店上海...", received_at: 300, source: "k40", sim_slot: "1001")
        precondition(sf1.pickup?.code == "76-2-2016")
        precondition(sf1.pickup?.carrier == "顺丰")
        precondition(sf1.displaySender == "驿小哥")
        let sf2 = SMS(id: 11, sender: "+8618916933549", body: "【驿小哥】您好，您的顺丰快递8037已到海思路999号华东理工顺丰合作点，可凭87-3-3239到店上海...", received_at: 301, source: "k40", sim_slot: "1001")
        precondition(sf2.pickup?.code == "87-3-3239")
        let fc = SMS(id: 12, sender: "10690001", body: "【丰巢】凭取件码629184到丰巢快递柜取件", received_at: 302)
        precondition(fc.pickup?.code == "629184")
        let cn = SMS(id: 13, sender: "10690002", body: "【菜鸟驿站】您的韵达包裹已到阳光驿站，请凭取件码 A-12-304 领取", received_at: 303)
        precondition(cn.pickup?.code == "A-12-304" && cn.pickup?.carrier == "韵达")
        let exam = SMS(id: 14, sender: "106939630000465", body: "【华东理工大学】研究生招生考试监考老师，您好！请务必今天下午4点准时到考务室（四教102）参加考区培训", received_at: 304)
        precondition(exam.pickup == nil && exam.displaySender == "华东理工大学")
        let postStatus = SMS(id: 15, sender: "106871005311183", body: "【中国邮政速递物流】感谢您的耐心等待，您受理编号为FX2026120807121的出入境证件已制作完毕，将由邮政寄出", received_at: 305)
        precondition(postStatus.pickup == nil)
        let zto = SMS(id: 16, sender: "10690003", body: "【中通快递】凭38-3-5113到阳光花园菜鸟驿站取尾号1001包裹", received_at: 306)
        precondition(zto.pickup?.code == "38-3-5113" && zto.pickup?.place == "阳光花园菜鸟驿站")

        // Multi-line usage reports (10086 + 10001)
        let ctData = SMS(
            id: 18,
            sender: "10001",
            body: "尊敬的用户，套餐内免费量使用情况为：\n1、国内上网含5GB（群组共享）共5120.0MB，已用0.0MB；\n2、国内上网含5GB（群组共享）（上月结转）共5120.0MB，已用0.0MB；\n3、国内上网含25GB《可选包》（赠送免费量）共25.0GB，已用2.29GB；\n4、定向流量国内上网含30GB共30720.0MB，已用1.36MB；",
            received_at: first + 200,
            source: "k40",
            sim_slot: "2002"
        )
        let ctBill = SMS(id: 19, sender: "10001", body: "尊敬的客户,截止2026年12月18日00时15分您的当前账户余额是6.26元。[中国电信]", received_at: first + 210, source: "k40", sim_slot: "2002")
        let multiInbox = Inbox(messages: [example, ctBill, ctData], bark: true)
        let reports = multiInbox.usageReportsByLine
        precondition(reports.count == 2)
        precondition(reports[0].line == .tail1001 && abs((reports[0].dataLeft ?? 0) - 401.6) < 0.01)
        precondition(reports[1].line == .tail2002 && abs((reports[1].dataTotal ?? 0) - 35.0) < 0.01 && abs((reports[1].dataLeft ?? 0) - 32.71) < 0.01 && reports[1].balance == "6.26")

        // Enhanced OTP extraction & carrier classification
        let googleOTP = SMS(id: 20, sender: "1068599211752", body: "【谷歌信息技术】G-878010 是您的 Google 验证码。请勿与任何人分享此码。", received_at: 400)
        precondition(googleOTP.code == "878010")
        let cmccOTP = SMS(id: 21, sender: "106589666300", body: "【中国移动】(验证密码)282565。尊敬的客户，您好！", received_at: 401)
        precondition(cmccOTP.code == "282565" && !cmccOTP.isCarrierService)
        let luckinOTP = SMS(id: 22, sender: "10694951300000000016", body: "【瑞幸咖啡】验证码 ：486884，2分钟后即失效", received_at: 402)
        precondition(luckinOTP.code == "486884")
        let appleOTP = SMS(id: 23, sender: "106907126088003", body: "【APPLE】Your Apple Account Code is: 834680. Don't share it.", received_at: 403)
        precondition(appleOTP.code == "834680")
        let frozen = SMS(id: 24, sender: "10687100110757900", body: "【华东理工大学】用户09665由于当前账号会话异常，将被冻结：2026-12-18 10:59:25", received_at: 404)
        precondition(frozen.code == nil)
        let carrierUsage = SMS(id: 25, sender: "10086", body: "【流量查询】您本月国内通用流量共100.1GB，剩余29.21GB。", received_at: 405)
        precondition(carrierUsage.isCarrierService)
        let carrierOTP = SMS(id: 26, sender: "10086", body: "您的登录验证码是 654321，5分钟有效。", received_at: 406)
        precondition(!carrierOTP.isCarrierService && carrierOTP.code == "654321")
        precondition(carrierOTP.category == .otp)
        precondition(frozen.category == .normal)
        let callSMS = SMS(id: 27, sender: "13800138000", body: "通话类型：未接来电", received_at: 407)
        precondition(callSMS.category == .call)
        let pickupWithOTP = SMS(id: 28, sender: "10690001", body: "【中通快递】凭38-3-5113到阳光花园菜鸟驿站取件，验证码123456", received_at: 408)
        precondition(pickupWithOTP.category == .pickup)

        // Scheme-less & full URL extraction
        let cmbLinks = SMS.extractLinks(in: "【招商银行】可点 cmbt.cn/F8ZkdE 或登录掌上生活APP")
        precondition(cmbLinks.count == 1 && cmbLinks[0].displayText == "cmbt.cn/F8ZkdE" && cmbLinks[0].url.absoluteString == "https://cmbt.cn/F8ZkdE")
        let surveyLinks = SMS.extractLinks(in: "【网易调研】welk.co/8I4vbUWQn3符合条件即可领取，详情 https://example.com/a?x=1。")
        precondition(surveyLinks.count == 2 && surveyLinks[0].displayText == "welk.co/8I4vbUWQn3" && surveyLinks[1].url.absoluteString == "https://example.com/a?x=1")
        precondition(SMS.extractLinks(in: "余额47.82元，版本v2.7.2，联系 foo@cmbt.cn 或 app.cn").isEmpty)

        // Runtime line phone formatting & non-colliding cache keys (B4, S6)
        let lines = ["1001": "13800001001", "2002": "13900002002"]
        precondition(SIMLine.tail1001.displayNumber(from: lines) == "13800001001")
        precondition(SIMLine.tail1001.displayNumber(from: nil) == "尾号 1001")
        LocalCache.clearAll()
        LocalCache.saveData(Data("甲".utf8), key: "thumb_signout_甲.jpg")
        LocalCache.saveData(Data("乙".utf8), key: "thumb_signout_乙.jpg")
        precondition(LocalCache.loadData(key: "thumb_signout_甲.jpg") == Data("甲".utf8))
        precondition(LocalCache.loadData(key: "thumb_signout_乙.jpg") == Data("乙".utf8))
        LocalCache.clearAll()

        print("Inbox tests passed")
    }
}
