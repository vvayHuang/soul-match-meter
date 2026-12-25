import Foundation
import Observation
import SwiftUI

// MARK: - Screens

enum Screen: Int, CaseIterable, Identifiable {
    case boot = 0
    /// The first run's introduction, between boot and home. Numbered apart,
    /// so the screens after it keep theirs.
    case intro = 99
    case home = 1
    case serial
    case calibration
    case hold
    case receipt
    case report
    case settings
    case history
    /// A finished report reopened from the log.
    case historyReport

    var id: Int { rawValue }

    var no: String {
        switch self {
        case .intro: "00b"
        case .historyReport: "08c"
        default: String(format: "%02d", rawValue)
        }
    }

    var label: String {
        switch self {
        case .boot: "開機動畫"
        case .intro: "第一次使用說明"
        case .home: "待機觀景窗"
        case .serial: "輸入對方序號"
        case .calibration: "校正問題 ×3"
        case .hold: "按住測量"
        case .receipt: "快照收據"
        case .report: "配對報告"
        case .settings: "設定（全是假的）"
        case .history: "歷史紀錄／空狀態"
        case .historyReport: "紀錄 · 配對報告"
        }
    }

    var tag: String {
        switch self {
        case .boot: "BOOT"
        case .intro: "GUIDE"
        case .home: "HOME"
        case .serial: "SERIAL"
        case .calibration: "CALIB"
        case .hold: "HOLD"
        case .receipt: "RECEIPT"
        case .report: "REPORT"
        case .settings: "SETUP"
        case .history, .historyReport: "LOG"
        }
    }
}

// MARK: - Content

struct CalibrationQuestion {
    let text: String
    let options: [String]
    /// The report metric this question feeds.
    let metric: String
    /// For "difference" metrics a matching answer reads low, not high.
    var lowerIsBetter = false
}

struct ResultTier {
    let min: Int
    let title: String
}

struct HistoryEntry: Identifiable, Codable, Equatable {
    /// waiting → unread → done, waiting → expired after 24 h, or waiting →
    /// ended when the host ends the round. A guest's entry is written as done.
    /// A reply that arrives through the pairing server moves its entry to unread.
    enum Status: String, Codable {
        case waiting, unread, done, expired, ended
    }

    /// How long a handed-off serial stays answerable.
    static let validFor: TimeInterval = 24 * 60 * 60

    var id = UUID()
    /// The host's serial while waiting; the pair once the reply is in. A
    /// serial someone else already has open is minted again (see `openRound`).
    var serial: String
    /// When it was measured, as the log's row shows it.
    let meta: String
    var status: Status
    /// When the reading locked; its 24 h start then. Set on waiting entries only.
    var sentAt: Date? = nil
    /// The finished report, kept as shown so reopening it never drifts. Nil
    /// while waiting for the peer (and on entries saved before reports were kept).
    var report: MatchReport? = nil
    /// The palette its snapshot was taken in, so the row (and the receipt a
    /// waiting entry reopens) keep it when the setting changes.
    let palette: ThermalPalette
    /// A waiting host's own heat grid. Set only when the pair photo was on.
    var heat: String? = nil
    /// Whether the round is open on the pairing server yet, and its id there.
    var filed = false
    var pairingId: String? = nil
    /// Whether it was logged for the pairing server. Entries from before it
    /// went through the relay, which this app no longer asks: they are left
    /// to run out their 24 h.
    var usesServer = false
    /// Whether the serial has left this phone, shared or copied. Home's plate
    /// tells a round still to hand out from one waiting on the guest.
    var handedOff = true

    /// Whether tapping it leads anywhere (see `MeterModel.open`). Done entries
    /// saved before reports were kept have nothing to reopen.
    var canOpen: Bool {
        switch status {
        case .waiting: true
        case .unread, .done: report != nil
        case .expired, .ended: false
        }
    }

    func isPastValidity(at now: Date) -> Bool {
        guard let sentAt else { return false }
        return now >= sentAt.addingTimeInterval(Self.validFor)
    }

    /// Whole hours left to reply, rounded up and never below 1.
    func hoursLeft(at now: Date) -> Int {
        guard let sentAt else { return 1 }
        let left = sentAt.addingTimeInterval(Self.validFor).timeIntervalSince(now)
        return max(1, Int((left / 3600).rounded(.up)))
    }
}

extension HistoryEntry {
    private enum LegacyKeys: String, CodingKey { case state }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        serial = try c.decode(String.self, forKey: .serial)
        meta = try c.decode(String.self, forKey: .meta)
        sentAt = try c.decodeIfPresent(Date.self, forKey: .sentAt)
        report = try c.decodeIfPresent(MatchReport.self, forKey: .report)
        // Saved before entries kept their palette: the report's, else the factory one.
        palette = (try? c.decode(ThermalPalette.self, forKey: .palette)) ?? report?.palette ?? .iron
        heat = try? c.decodeIfPresent(String.self, forKey: .heat)
        filed = (try? c.decodeIfPresent(Bool.self, forKey: .filed)) ?? false
        pairingId = try? c.decodeIfPresent(String.self, forKey: .pairingId)
        usesServer = (try? c.decodeIfPresent(Bool.self, forKey: .usesServer)) ?? false
        // Saved before it was kept: relay entries were logged once copied, and
        // the first server ones can't tell, so neither asks to be handed out.
        handedOff = (try? c.decodeIfPresent(Bool.self, forKey: .handedOff)) ?? true
        if let status = try c.decodeIfPresent(Status.self, forKey: .status) {
            self.status = status
            return
        }
        // Saved before entries had a status: the row's label was stored instead,
        // and "等待回傳" was the only pending one. The send time wasn't kept, so
        // its 24 h start from the first launch that reads it.
        let state = try decoder.container(keyedBy: LegacyKeys.self).decode(String.self, forKey: .state)
        if state == "等待回傳" {
            status = .waiting
            sentAt = .now
        } else {
            status = .done
        }
    }
}

/// Everything a report screen shows, frozen.
struct MatchReport: Codable, Equatable {
    let pair: String
    let score: Int
    let title: String
    let metrics: [Metric]
    /// The palette it was shown in, so changing the setting later doesn't
    /// repaint it in the log.
    let palette: ThermalPalette
    /// Each side's heat grid, when the pair photo was on: this phone's, and
    /// the other person's once it has come through the pairing server.
    var heat: String? = nil
    var peerHeat: String? = nil
}

extension MatchReport {
    /// Reports saved before they kept their palette fall back to the factory one.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pair = try c.decode(String.self, forKey: .pair)
        score = try c.decode(Int.self, forKey: .score)
        title = try c.decode(String.self, forKey: .title)
        metrics = try c.decode([Metric].self, forKey: .metrics)
        palette = (try? c.decode(ThermalPalette.self, forKey: .palette)) ?? .iron
        heat = try? c.decodeIfPresent(String.self, forKey: .heat)
        peerHeat = try? c.decodeIfPresent(String.self, forKey: .peerHeat)
    }
}

/// A guest's finished round on its way to the pairing server, retried until
/// the server has answered it.
struct UnsentReply: Codable {
    let host: String
    let guest: String
    /// When the guest finished measuring.
    let since: Date
    /// The guest's own grid, with the pair photo on.
    var heat: String? = nil
    /// The host's round on the server.
    let pairing: String
}

struct ReceiptRow: Identifiable {
    var id: String { key }
    let key: String
    let value: String
}

struct Metric: Identifiable, Codable, Equatable {
    var id: String { key }
    let key: String
    let value: String
    let amount: Double
}

// MARK: - Model

/// The instrument's whole state. The pairing server only carries serials:
/// each serial carries its owner's answers (see `SerialCodec`), and the
/// report is computed only from the two serials, so both phones agree.
@MainActor
@Observable
final class MeterModel {

    enum Mode: String, Codable { case host, guest }

    // Demo knob — the prototype exposed this as a prop.
    /// 0 means "derive the score from the answers".
    let scoreOverride: Int = 0

    // Navigation
    var screen: Screen = .boot
    var mode: Mode = .host

    // Serial entry
    var input = ""
    var codeError = ""
    /// The error line's way out, when there is one: a serial gone stale
    /// leaves the guest free to start a round of their own.
    var codeErrorOffersHost = false
    /// The serial is being checked with the pairing server.
    var joining = false

    // Calibration
    var questionIndex = 0
    var answers: [Int?] = [nil, nil, nil]
    /// Which three bank questions this exchange uses. The host draws them;
    /// the guest reads them out of the host's serial.
    var questionSet: [Int] = [0, 1, 2]

    // Hold
    var holding = false
    var holdPct: Double = 0
    var dropped = false
    /// Bumped on every hold tick; drives the continuous buzz while pressing.
    var buzzTick = 0

    // Receipt / peer
    var copied = false
    var shared = false
    var sent = false
    /// 05b: the reply to the receipt on screen came in while it was showing.
    var replyArrived: HistoryEntry.ID?
    /// Empty until this phone has finished a measurement.
    var myCode = ""
    /// The other person's serial, once entered and validated.
    var peerCode: String?
    /// The host's round on the pairing server, while a guest answers it.
    var pairingId: String?
    /// The palette this measurement was taken in. Its receipt and report keep
    /// it, even if the setting changes while it waits for the reply.
    var snapshotPalette: ThermalPalette = .iron
    /// This measurement's heat grid. Nil when the pair photo was off when it
    /// was taken.
    var myHeat: String?
    /// Where the receipt's back button leads: the log when the receipt was
    /// reopened from it, home otherwise.
    private var receiptOrigin: Screen = .home

    // Report
    var barsOn = false
    var scoreAnim: Int?
    /// The report 06 / 08c shows: this exchange's, once recorded, or a log entry's.
    var viewing: MatchReport?

    // Settings — none of these change a result.
    var palette: ThermalPalette = .iron {
        didSet { ThermalCamera.shared.setPalette(palette) }
    }
    var holdSeconds: Double = 5
    var shutter = true
    /// Swap heat grids with the other person, so reports show the pair. It
    /// sends a grid off the phone; on by default, as the privacy policy says.
    var pairPhoto = true

    // Log
    var history: [HistoryEntry] = []

    // Chrome
    var toast = ""
    var confirming = false
    /// Home's questions: end this waiting round, or end it to start another.
    var confirmingEnd: HistoryEntry.ID?
    var confirmingNewRound = false
    /// Home: joining someone else's round has to end the one still waiting first.
    var confirmingJoin = false
    /// 04: whether dropping the measurement under way waits on an answer.
    var confirmingAbandon = false
    /// 08: whether emptying the log waits on an answer.
    var confirmingClear = false
    /// The pairing server didn't answer the last try (offline, or it is down).
    /// Shown, with a way to try again, while something is waiting on it.
    var offline = false
    /// The first run's introduction is still to be shown.
    private var introPending = false
    /// A line on home about the round just left: the host ended it, or
    /// someone else got there first.
    var notice = ""

    // Timing runs on main-actor tasks rather than Timers: the model is
    // @MainActor, so there is nothing to hop and nothing to make Sendable.
    private var bootTask: Task<Void, Never>?
    private var holdTask: Task<Void, Never>?
    private var scoreTask: Task<Void, Never>?
    /// Set while a picked answer settles before the next question.
    private var answerTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // Pairing server
    /// A guest's finished round the server hasn't answered yet; retried until
    /// it has, and kept across launches so closing the app doesn't strand the host.
    private var unsentReply: UnsentReply? {
        didSet { persistUnsentReply() }
    }
    private var lastSend = Date.distantPast
    private var lastAsk = Date.distantPast
    private var asking = false
    /// A waiting round not yet open on the server is retried the same way.
    private var lastFile = Date.distantPast
    private var filing = false
    /// Waiting rounds a guest is answering right now.
    private(set) var answeringIds: Set<HistoryEntry.ID> = []
    /// The host's grid, when it came back before the guest's report was recorded.
    private var arrivedHeat: (pair: String, heat: String)?

    init() {
        restore()
        restoreUnsentReply()
        // Someone who has measured here before has already found their way.
        if !history.isEmpty { UserDefaults.standard.set(true, forKey: Self.introSeenKey) }
        introPending = !UserDefaults.standard.bool(forKey: Self.introSeenKey)
        expireStale()
        // Once a second, like the instrument's other readings. The task doesn't
        // run while the app is suspended; the first tick after resuming catches up.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.expireStale()
                self.tickServer()
            }
        }
    }

    // MARK: Static content

    let questionBank: [CalibrationQuestion] = [
        .init(
            text: "你現在最像哪種動物？",
            options: ["烏龜", "貓", "恐龍", "企鵝"],
            metric: "動物相容"
        ),
        .init(
            text: "手機剩 1% 電，你會？",
            options: ["直接關機裝死", "先傳「我電要沒了」", "邊充邊講兩小時", "問陌生人借線"],
            metric: "電量焦慮差",
            lowerIsBetter: true
        ),
        .init(
            text: "半夜肚子餓，你是？",
            options: ["鹹酥雞", "泡麵加蛋", "冰箱裡的剩菜", "忍住然後失眠"],
            metric: "宵夜同步"
        ),
        .init(
            text: "收到一句「在嗎？」，你會？",
            options: ["秒回「在」", "三小時後再回", "已讀然後忘記", "回「不在」"],
            metric: "回覆同步"
        ),
        .init(
            text: "週末的理想起床時間？",
            options: ["鬧鐘響之前", "早上十點", "中午以後", "週末沒有早上"],
            metric: "作息時差",
            lowerIsBetter: true
        ),
        .init(
            text: "出門前的最後一件事？",
            options: ["檢查瓦斯", "找鑰匙", "照鏡子", "回去拿忘記的東西"],
            metric: "出門延遲差",
            lowerIsBetter: true
        ),
        .init(
            text: "打開外送 App 之後，你會？",
            options: ["點上次那家", "滑二十分鐘再關掉", "專看評價最低的", "讓對方決定"],
            metric: "選擇障礙同步"
        ),
        .init(
            text: "你的手機桌布是？",
            options: ["預設桌布", "寵物", "某個風景", "一整片黑"],
            metric: "桌布相容"
        ),
        .init(
            text: "突然下雨又沒帶傘，你會？",
            options: ["直接衝", "等雨停", "買一把新的", "假裝很享受"],
            metric: "淋雨協議"
        ),
        .init(
            text: "朋友唱歌走音，你會？",
            options: ["跟著一起走音", "默默把伴唱調大", "鼓掌最大聲", "偷偷切下一首"],
            metric: "社交噪音差",
            lowerIsBetter: true
        ),
    ]

    /// The three questions in play, in serial order.
    var questions: [CalibrationQuestion] {
        questionSet.map { questionBank[$0] }
    }

    let resultTiers: [ResultTier] = [
        .init(min: 95, title: "同一顆腦袋"),
        .init(min: 90, title: "出廠設定一樣"),
        .init(min: 84, title: "共用一條充電線"),
        .init(min: 78, title: "鹹酥雞搭檔"),
        .init(min: 72, title: "同一個 Wi-Fi 的兩台裝置"),
        .init(min: 66, title: "會互相按讚的鄰居"),
        .init(min: 60, title: "室友級靈魂"),
        .init(min: 54, title: "排隊剛好站前後"),
        .init(min: 48, title: "同一台電梯的陌生人"),
        .init(min: 42, title: "時差六小時"),
        .init(min: 36, title: "兩隻不同品種的貓"),
        .init(min: 0, title: "不同頻道的兩台電視"),
    ]

    // MARK: Derived values

    /// The two serials in a fixed order, so A×B and B×A are the same pair.
    private var pairCodes: [String] {
        [myCode, peerCode ?? ""].sorted()
    }

    /// Everything on the report comes from this — and it only depends on the
    /// two serials, never on which phone is asking.
    var hash: Int {
        SerialCodec.stableHash(pairCodes.joined(separator: "|"))
    }

    /// Both people's answers, read back out of the serials. Only comparable
    /// when both answered the same draw.
    private var pairAnswers: (a: [Int], b: [Int])? {
        guard let a = SerialCodec.decode(pairCodes[0]),
              let b = SerialCodec.decode(pairCodes[1]),
              a.questions == b.questions else { return nil }
        return (a.answers, b.answers)
    }

    private func sameAnswer(_ slot: Int) -> Bool {
        guard let p = pairAnswers else { return false }
        return p.a[slot] == p.b[slot]
    }

    private var matchCount: Int {
        (0..<SerialCodec.questionCount).filter { sameAnswer($0) }.count
    }

    /// Score bands by identical answers (0…3). Neighbouring bands overlap so
    /// the tier isn't fixed by the count, but three matches always read high.
    private static let scoreBands: [ClosedRange<Int>] = [30...59, 45...74, 60...89, 85...100]

    /// A point inside the match-count band, picked by the pair hash.
    var score: Int {
        guard scoreOverride == 0 else { return scoreOverride }
        let band = Self.scoreBands[min(matchCount, Self.scoreBands.count - 1)]
        return band.lowerBound + hash % band.count
    }

    var resultTier: ResultTier {
        resultTiers.first { score >= $0.min } ?? resultTiers[resultTiers.count - 1]
    }

    var currentQuestion: CalibrationQuestion {
        questions[min(questionIndex, questions.count - 1)]
    }

    var answeredCount: Int { answers.compactMap { $0 }.count }

    /// 0…1 of the way from the 23.6 °C floor to the 41.8 °C white-hot peak.
    var holdFraction: Double { holdPct / 100 }

    var liveTemperature: Double { 23.6 + holdFraction * 18.2 }

    /// Shown on the receipt, before any peer exists — so it's from my serial only.
    var imageNumber: String { "IMG_0\(372914 + SerialCodec.stableHash(myCode) % 80)" }

    var pairLabel: String {
        pairCodes.map { $0.isEmpty ? "SM-??????" : $0 }.joined(separator: " × ")
    }

    var receiptRows: [ReceiptRow] {
        [
            .init(key: "HOLD TIME", value: String(format: "%.1fs", holdSeconds)),
            .init(key: "PEAK TEMP", value: "41.8 °C"),
            .init(key: "EMISSIVITY", value: "0.80"),
            .init(key: "ANSWERS", value: answers.enumerated()
                .map { index, answer in
                    guard let answer else { return "—" }
                    return String(questions[index].options[answer].prefix(2))
                }
                .joined(separator: " / ")),
            .init(key: "VALID FOR", value: "24H"),
        ]
    }

    /// One bar per question in the draw. Same answer → the bar looks "right":
    /// high for a match metric, low for a difference metric.
    var metrics: [Metric] {
        let h = hash
        let spread = [1, 3, 7]
        return questions.enumerated().map { slot, question in
            let v = h * spread[slot % spread.count]
            let value = question.lowerIsBetter
                ? (sameAnswer(slot) ? v % 12 : 35 + v % 60)
                : (sameAnswer(slot) ? 82 + v % 18 : 18 + v % 50)
            return Metric(key: question.metric, value: "\(value)%", amount: Double(value) / 100)
        }
    }

    /// This exchange's report, as the report screen shows it.
    var liveReport: MatchReport {
        MatchReport(
            pair: pairLabel, score: score, title: resultTier.title, metrics: metrics, palette: snapshotPalette,
            heat: myHeat
        )
    }

    /// This phone's frozen frame for a grid: the camera's own snapshot while
    /// it is still the one in memory, else the grid repainted.
    private func ownFrame(_ grid: String?, palette: ThermalPalette, fallback: CGImage?) -> CGImage? {
        guard let grid else { return fallback }
        let camera = ThermalCamera.shared
        return grid == camera.snapshotGrid ? camera.snapshot : HeatFrames.image(grid, palette: palette)
    }

    /// The receipt's field: the frame frozen at the end of the hold.
    var receiptField: FieldPreset {
        .receipt(frame: ownFrame(myHeat, palette: snapshotPalette, fallback: ThermalCamera.shared.snapshot))
    }

    /// A report's field: this phone's frozen frame over the peer's, with the
    /// stills standing in where there is none. A report from the log
    /// (`archived`) has only what was saved with it.
    func reportField(_ report: MatchReport, archived: Bool) -> FieldPreset {
        .report(
            top: ownFrame(report.heat, palette: report.palette, fallback: archived ? nil : ThermalCamera.shared.snapshot),
            peer: HeatFrames.image(report.peerHeat, palette: report.palette)
        )
    }

    // MARK: Navigation

    /// `report` is what 06 / 08c will show; without one, 06 records this
    /// exchange's report and shows that.
    func go(_ next: Screen, viewing report: MatchReport? = nil) {
        clearAll()
        toastTask?.cancel()
        screen = next
        viewing = report
        holding = false
        holdPct = 0
        dropped = false
        shared = false
        replyArrived = nil
        toast = ""
        confirming = false
        confirmingEnd = nil
        confirmingNewRound = false
        confirmingJoin = false
        confirmingAbandon = false
        confirmingClear = false
        if next != .home { notice = "" }

        switch next {
        case .boot: armBoot()
        case .report: runReport()
        case .historyReport: runCountUp(to: (viewing ?? liveReport).score)
        default: break
        }
    }

    func onAppear() {
        switch screen {
        case .boot: armBoot()
        case .report: runReport()
        default: break
        }
    }

    func clearAll() {
        bootTask?.cancel()
        holdTask?.cancel()
        scoreTask?.cancel()
        answerTask?.cancel()
        answerTask = nil
    }

    /// The boot sequence runs 2.4 s; with reduced motion it holds its last
    /// frame and leaves at 1.6 s.
    func armBoot(after seconds: Double = 2.4) {
        bootTask?.cancel()
        bootTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finishBoot()
        }
    }

    /// Leaves the boot screen for home, by way of the introduction on the
    /// first run. An exchange still waiting on its reply is picked up from
    /// the plate there (01b).
    func finishBoot() {
        go(introPending ? .intro : .home)
    }

    private static let introSeenKey = "meter.introSeen.v1"

    /// The introduction's 開始 or 略過: it is shown once.
    func finishIntro() {
        introPending = false
        UserDefaults.standard.set(true, forKey: Self.introSeenKey)
        go(.home)
    }

    // MARK: Flow entry points

    /// One round waits at a time: starting another while one is still out
    /// asks first, then ends the old one (see `confirmNewRound`).
    func startHost() {
        guard !history.contains(where: { $0.status == .waiting }) else {
            confirmingNewRound = true
            return
        }
        beginHost()
    }

    func confirmNewRound() {
        confirmingNewRound = false
        guard let waiting = history.first(where: { $0.status == .waiting }) else {
            beginHost()
            return
        }
        Task { [weak self] in
            guard let self, await self.endRound(waiting.id) else { return }
            // Ended, unless something else came up while it was being ended.
            guard self.screen == .home else { return }
            self.beginHost()
        }
    }

    private func beginHost() {
        mode = .host
        peerCode = nil
        pairingId = nil
        notice = ""
        questionSet = SerialCodec.randomQuestions()
        // A new measurement supersedes whatever was waiting.
        myCode = ""
        sent = false
        copied = false
        questionIndex = 0
        answers = [nil, nil, nil]
        go(.calibration)
    }

    /// Joining someone else's round while one of this phone's own is still
    /// out asks first, then ends it (see `confirmJoin`).
    func startGuest() {
        guard !history.contains(where: { $0.status == .waiting }) else {
            confirmingJoin = true
            return
        }
        beginGuest()
    }

    func confirmJoin() {
        confirmingJoin = false
        guard let waiting = history.first(where: { $0.status == .waiting }) else {
            beginGuest()
            return
        }
        Task { [weak self] in
            guard let self, await self.endRound(waiting.id) else { return }
            // Ended, unless something else came up while it was being ended.
            guard self.screen == .home else { return }
            self.beginGuest()
        }
    }

    private func beginGuest() {
        mode = .guest
        peerCode = nil
        pairingId = nil
        myCode = ""
        sent = false
        copied = false
        input = ""
        codeError = ""
        codeErrorOffersHost = false
        go(.serial)
    }

    /// The error line's way out: a serial that has gone stale leaves the
    /// guest free to start a round of their own. Home asks first if a round
    /// of theirs is still waiting.
    func startHostInstead() {
        go(.home)
        startHost()
    }

    func serialBack() {
        go(.home)
    }

    /// Back from the receipt, to wherever it was opened from.
    func receiptBack() {
        go(receiptOrigin)
    }

    // MARK: Serial entry

    func tapKey(_ label: String) {
        switch label {
        case "DEL":
            input = String(input.dropLast())
        default:
            guard input.count < SerialCodec.length else { return }
            input += label
        }
        fail("")
    }

    private func fail(_ message: String, offeringHost: Bool = false) {
        codeError = message
        codeErrorOffersHost = offeringHost
    }

    private static let errOwn = "ERR 11 · 這是你自己的序號"
    private static let errOffline = "ERR 21 · 連不上配對伺服器，稍後再試"

    func submitCode() {
        guard !joining else { return }
        guard input.count >= SerialCodec.length else {
            return fail("ERR 07 · 序號不足 \(SerialCodec.length) 碼")
        }
        let code = SerialCodec.prefix + input
        guard SerialCodec.decode(code) != nil else {
            return fail("ERR 09 · 校驗失敗，這個靈魂不存在")
        }
        // This phone's own serial, or one of its rounds still out.
        guard code != myCode,
              !history.contains(where: { $0.status == .waiting && $0.serial == code }) else {
            return fail(Self.errOwn)
        }
        joinRound(code)
    }

    /// The guest takes the host's round on the pairing server. Nobody else
    /// can while they measure; walking away gives it back (see `closeCalibration`).
    private func joinRound(_ code: String) {
        joining = true
        fail("")
        Task { [weak self] in
            let answer = await PairingServer.join(code: code)
            guard let self else { return }
            self.heard(answer)
            self.joining = false
            // Typed over or left while it was being checked.
            guard self.screen == .serial, SerialCodec.prefix + self.input == code else { return }
            guard let answer else { return self.fail(Self.errOffline) }
            guard answer.ok else {
                switch answer.error {
                case "not_found": return self.fail("ERR 15 · 序號錯誤，找不到這一輪")
                case "own_code": return self.fail(Self.errOwn)
                case "used": return self.fail("ERR 17 · 這組序號已經被用過了")
                case "gone": return self.fail("ERR 19 · 這組序號已失效", offeringHost: true)
                case "too_many": return self.fail("ERR 23 · 輸入太多次，一小時後再試")
                default: return self.fail(Self.errOffline)
                }
            }
            guard let pairing = answer.id, let host = answer.hostCode, let reading = SerialCodec.decode(host) else {
                return self.fail("ERR 09 · 校驗失敗，這個靈魂不存在")
            }
            // Answer whatever the host drew.
            self.pairingId = pairing
            self.peerCode = host
            self.questionSet = reading.questions
            self.questionIndex = 0
            self.answers = [nil, nil, nil]
            self.go(.calibration)
        }
    }

    // MARK: Calibration

    /// Leaving the questions. A guest gives the host's round back, so it can
    /// be picked up again.
    func closeCalibration() {
        if mode == .guest, let pairing = pairingId {
            pairingId = nil
            Task { await PairingServer.leave(id: pairing) }
        }
        go(.home)
    }

    func pick(option index: Int) {
        // A second tap while the first settles is ignored. A question already
        // answered, come back to, takes a new answer.
        guard answerTask == nil else { return }
        answers[questionIndex] = index
        let wasLast = questionIndex >= questions.count - 1
        answerTask = Task { [weak self] in
            // Long enough for the selected row to read as selected before moving on.
            try? await Task.sleep(for: .seconds(IR.durAdvance))
            guard !Task.isCancelled, let self else { return }
            self.answerTask = nil
            if wasLast {
                self.go(.hold)
            } else {
                self.questionIndex += 1
            }
        }
    }

    /// Back a question, to change its answer: it shows what was picked, and a
    /// pick moves on again. Also undoes a pick still settling.
    func previousQuestion() {
        guard questionIndex > 0 else { return }
        answerTask?.cancel()
        answerTask = nil
        questionIndex -= 1
    }

    // MARK: Hold

    func startHold() {
        guard holdPct < 100 else { return }
        holding = true
        dropped = false
        holdTask?.cancel()

        holdTask = Task { [weak self] in
            // 50ms ticks, matching the instrument's reading cadence.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                let next = min(100, self.holdPct + 100 / (self.holdSeconds * 20))
                guard next >= 100 else {
                    self.holdPct = next
                    self.buzzTick += 1
                    continue
                }
                self.holdPct = 100
                if self.shutter { ShutterSound.play() }
                self.holding = false
                // The serial is minted only now, so it can carry the answers.
                self.myCode = SerialCodec.make(
                    questions: self.questionSet,
                    answers: self.answers.map { $0 ?? 0 },
                    avoiding: self.peerCode
                )
                self.snapshotPalette = self.palette
                // Freeze the frame the moment the reading locks; the receipt
                // prints it. With the pair photo off, nothing of it is kept or sent.
                let grid = ThermalCamera.shared.takeSnapshot()
                self.myHeat = self.pairPhoto ? grid : nil
                // A fresh serial hasn't been handed to anyone yet. (Kept across
                // other navigation so backing out of serial entry keeps the state.)
                self.sent = false
                self.copied = false
                self.receiptOrigin = .home
                let locked = Date.now
                var outcome = FinishOutcome.report
                if self.peerCode != nil {
                    // The guest finishes the host's round, and only then sees
                    // the report: the host may have ended it meanwhile.
                    outcome = await self.finishRound()
                } else {
                    // The host's round opens as soon as there is a serial to
                    // hand out, so it is never handed out before it can be used.
                    self.logSnapshot()
                    self.tickServer()
                }
                // Hold the locked reading on screen before moving on.
                let left = 0.52 - Date.now.timeIntervalSince(locked)
                if left > 0 { try? await Task.sleep(for: .seconds(left)) }
                guard !Task.isCancelled, self.screen == .hold else { return }
                switch outcome {
                case .report:
                    // The host gets a receipt to hand out. The guest's serial is
                    // already with the host, so they go straight to the report.
                    self.go(self.peerCode == nil ? .receipt : .report)
                case .ended, .used:
                    // Nothing to report: the round is over without this measurement.
                    self.notice = outcome == .ended ? "對方已結束這一輪" : "這組序號已經被別人用過了"
                    self.myCode = ""
                    self.peerCode = nil
                    self.pairingId = nil
                    self.mode = .host
                    self.go(.home)
                }
                return
            }
        }
    }

    func endHold() {
        guard holdPct < 100, holding else { return }
        holdTask?.cancel()
        holding = false
        holdPct = 0
        dropped = true
    }

    /// 04's close asks before dropping the measurement. A press under way
    /// stops without the cooled-off warning; 繼續 starts it over from 0.0s.
    /// Once the reading locks there is nothing left to drop.
    func askAbandon() {
        guard holdPct < 100 else { return }
        holdTask?.cancel()
        holding = false
        holdPct = 0
        dropped = false
        confirmingAbandon = true
    }

    /// Dropped: the same way out as closing the questions, so a guest gives
    /// the host's round back.
    func confirmAbandon() {
        closeCalibration()
    }

    // MARK: Peer exchange

    /// The serial has left this phone: shared or copied now, or on an earlier visit.
    var handedOff: Bool { sent || copied }

    /// The receipt's round, while it waits.
    private var receiptEntry: HistoryEntry? {
        history.first { $0.serial == myCode && $0.status == .waiting }
    }

    /// A guest is answering the receipt's round right now.
    var answering: Bool {
        receiptEntry.map { answeringIds.contains($0.id) } ?? false
    }

    /// The receipt's round isn't open on the pairing server yet: the serial
    /// can't be answered until it is (it keeps trying in the background).
    var opening: Bool {
        receiptEntry.map { $0.usesServer && !$0.filed } ?? false
    }

    /// The receipt's other way out: the serial alone, for pasting anywhere.
    /// Copying it counts as handing it off.
    func copyCode() {
        UIPasteboard.general.string = myCode
        copied = true
        // Once the reply is in, the entry holds the pair; nothing to log.
        if replyArrived == nil { logSnapshot() }
        markHandedOff(myCode)
        showToast("序號已複製。去聊天室貼給他。")
    }

    /// The receipt's way out first: the share sheet, with the serial and a
    /// link that opens the web version with it filled in. Sending counts as
    /// handing it off; closing the sheet doesn't.
    func shareCode() {
        let code = myCode
        share(code) { [weak self] in
            guard let self, self.myCode == code else { return }
            self.sent = true
            if self.replyArrived == nil { self.logSnapshot() }
            self.markHandedOff(code)
        }
    }

    /// Home's 再傳一次, on a round already handed out.
    func shareAgain(_ entry: HistoryEntry) {
        share(entry.serial) {}
    }

    /// Where a shared serial's link leads: the web version, which fills the
    /// serial in from `?s=`. Without the app it is the only way in.
    private static let playPage = "https://vvayhuang.github.io/soul-match-meter/play/"

    private func share(_ code: String, sent: @escaping () -> Void) {
        // The link goes in as its own item; the app it is sent to puts it
        // after the pointing hand.
        var items: [Any] = ["我測好了，序號 \(code)。點連結直接開始 👉"]
        // LINE opens links in its own browser unless told otherwise; elsewhere
        // the extra parameter does nothing, and the page drops it once read.
        if let link = URL(string: "\(Self.playPage)?s=\(code)&openExternalBrowser=1") { items.append(link) }
        SharePresenter.share(items) { completed in
            if completed { sent() }
        }
    }

    /// The serial went out: home's plate stops asking to hand it out.
    private func markHandedOff(_ code: String) {
        guard let index = history.firstIndex(where: { $0.serial == code && $0.status == .waiting }),
              !history[index].handedOff else { return }
        history[index].handedOff = true
    }

    /// A log row's second line: when it was measured, on this phone's clock.
    /// Entries from before this was kept still say what they said then.
    private static func measuredAt(_ now: Date = .now) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: now)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0
        )
    }

    /// Logs the host's measurement as soon as it locks, so its round can open
    /// on the pairing server; its 24 h start then.
    private func logSnapshot() {
        guard !history.contains(where: { $0.serial == myCode }) else { return }
        history.insert(
            HistoryEntry(
                serial: myCode, meta: Self.measuredAt(), status: .waiting, sentAt: .now, palette: snapshotPalette,
                heat: myHeat, usesServer: true, handedOff: handedOff
            ),
            at: 0
        )
        lastFile = .distantPast
    }

    /// Files the finished pair at the top of the log, replacing the row that
    /// was waiting on it.
    @discardableResult
    private func recordReport() -> MatchReport {
        var report = liveReport
        if let arrived = arrivedHeat, arrived.pair == report.pair { report.peerHeat = arrived.heat }
        arrivedHeat = nil
        history.removeAll { $0.serial == myCode || $0.serial == report.pair }
        history.insert(
            HistoryEntry(
                serial: report.pair, meta: Self.measuredAt(), status: .done, report: report, palette: report.palette
            ),
            at: 0
        )
        return report
    }

    /// The other side's grid came in for a report already in the log.
    @discardableResult
    private func attachPeerHeat(_ heat: String, to pair: String) -> Bool {
        guard HeatGrid.isGrid(heat),
              let index = history.firstIndex(where: { $0.report != nil && $0.serial == pair }) else { return false }
        if history[index].report?.peerHeat == nil {
            history[index].report?.peerHeat = heat
        }
        // The report on screen is a copy of the log's.
        if viewing?.pair == pair, viewing?.peerHeat == nil {
            viewing?.peerHeat = heat
        }
        return true
    }

    /// 01b / 01c: the newest exchange still waiting on its reply or its reading.
    var pending: HistoryEntry? {
        history.first { $0.status == .waiting || $0.status == .unread }
    }

    /// Home's plate: the exchange still in flight, else a round that ran out
    /// its 24 h unanswered, until another round takes its place on top.
    var plate: HistoryEntry? {
        pending ?? history.first.flatMap { $0.status == .expired ? $0 : nil }
    }

    /// A log row or the home plate. Waiting picks up at the receipt, unread
    /// opens 06, done reopens 08c; expired and ended go nowhere.
    func open(_ entry: HistoryEntry) {
        switch entry.status {
        case .waiting:
            resume(entry)
        case .unread:
            guard let report = entry.report,
                  let index = history.firstIndex(where: { $0.id == entry.id }) else { return }
            history[index].status = .done
            go(.report, viewing: report)
        case .done:
            guard let report = entry.report else { return }
            go(.historyReport, viewing: report)
        case .expired, .ended:
            return
        }
    }

    /// Back to a waiting receipt: still to hand out, or waiting for the reply.
    /// The serial carries the draw and the answers, so they come back out of it.
    private func resume(_ entry: HistoryEntry) {
        guard let reading = SerialCodec.decode(entry.serial) else { return }
        mode = .host
        myCode = entry.serial
        peerCode = nil
        questionSet = reading.questions
        answers = reading.answers.map { Optional($0) }
        snapshotPalette = entry.palette
        myHeat = entry.heat
        sent = entry.handedOff
        copied = false
        // Picked up from the log or from home's plate; back returns there.
        receiptOrigin = screen == .history ? .history : .home
        go(.receipt)
    }

    // MARK: Ending a round

    /// Home's 結束這一輪 on a waiting entry, and its confirmation.
    func askEndRound(_ entry: HistoryEntry) {
        confirmingEnd = entry.id
    }

    func confirmEndRound() {
        guard let id = confirmingEnd else { return }
        confirmingEnd = nil
        Task { [weak self] in await self?.endRound(id) }
    }

    /// The host ends a waiting round: its serial can't be used any more.
    /// False when it couldn't be ended: offline, or the guest finished first
    /// (the result is then fetched straight away).
    @discardableResult
    private func endRound(_ id: HistoryEntry.ID) async -> Bool {
        guard let entry = history.first(where: { $0.id == id && $0.status == .waiting }) else { return true }
        if let pairing = entry.pairingId {
            let answer = await PairingServer.cancel(id: pairing, pressed: true)
            heard(answer)
            guard let answer else {
                showToast("連不上配對伺服器，稍後再試")
                return false
            }
            if !answer.ok && answer.error == "done" {
                lastAsk = .distantPast
                showToast("對方剛好測完了，結果馬上出來")
                return false
            }
        }
        // A round not yet open on the server is cancelled once it opens (see `openRound`).
        guard let index = history.firstIndex(where: { $0.id == id }), history[index].status == .waiting else {
            return true
        }
        history[index].status = .ended
        history[index].heat = nil
        answeringIds.remove(id)
        return true
    }

    // MARK: Pairing server

    /// How often a waiting round asks the server: briskly while its receipt
    /// is on screen, slowly from anywhere else.
    private static let askEvery: (onReceipt: TimeInterval, elsewhere: TimeInterval) = (5, 20)
    private static let resendEvery: TimeInterval = 10
    /// The server's clock and this phone's needn't agree to the second.
    private static let clockSlack: TimeInterval = 10 * 60
    /// How long the guest's locked reading waits on the server before the
    /// report shows anyway; the round then keeps going in the background.
    private static let finishWait: Duration = .milliseconds(2500)

    /// What became of a guest's finished round.
    enum FinishOutcome {
        /// Filed, or still on its way (it is retried): show the report.
        case report
        /// The host ended the round first.
        case ended
        /// Someone else took it.
        case used
    }

    /// The guest's finished round goes to the server. Answers as soon as the
    /// server does, or after `finishWait` with `.report` while it keeps trying.
    private func finishRound() async -> FinishOutcome {
        guard let host = peerCode, let pairing = pairingId else { return .report }
        let sending = UnsentReply(host: host, guest: myCode, since: .now, heat: myHeat, pairing: pairing)
        unsentReply = sending
        lastSend = .now
        // Settled whenever it answers, even after the report went ahead without it.
        let finishing = Task { [weak self] () -> FinishOutcome in
            let answer = await PairingServer.finish(id: pairing, code: sending.guest, heat: sending.heat)
            return self?.settleFinish(sending, answer) ?? .report
        }
        return await withTaskGroup(of: FinishOutcome?.self) { group in
            group.addTask { await finishing.value }
            group.addTask {
                try? await Task.sleep(for: Self.finishWait)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .report
        }
    }

    /// What the server said to a guest's finished round. Nil (no answer yet)
    /// leaves it to be sent again.
    @discardableResult
    private func settleFinish(_ sending: UnsentReply, _ answer: PairingServer.Answer?) -> FinishOutcome {
        heard(answer)
        guard let answer else { return .report }
        if unsentReply?.guest == sending.guest { unsentReply = nil }
        guard answer.ok else {
            switch answer.error {
            case "ended": return .ended
            case "used": return .used
            // Refused for some other reason: nothing more to send.
            default: return .report
            }
        }
        if let heat = answer.hostHeat, HeatGrid.isGrid(heat) {
            let pair = [sending.host, sending.guest].sorted().joined(separator: " × ")
            if !attachPeerHeat(heat, to: pair) { arrivedHeat = (pair, heat) }
        }
        return .report
    }

    /// Whether the pairing server answered: nil is no answer (offline, or it
    /// is down); anything else, even a refusal, means it can be reached.
    private func heard(_ answer: PairingServer.Answer?) {
        let none = answer == nil
        if offline != none { offline = none }
    }

    /// Something is waiting on the pairing server: a round to open or to ask
    /// after, or a guest's finished round to send.
    private var awaitingServer: Bool {
        unsentReply != nil || history.contains { $0.status == .waiting && $0.usesServer }
    }

    /// 網路不穩，重試中: the server didn't answer, and something is waiting on it.
    var retrying: Bool { offline && awaitingServer }

    /// The guest's finished round hasn't reached the server yet, for want of an answer.
    var replyStuck: Bool { offline && unsentReply != nil }

    /// 網路不穩's 重試: everything waiting on the server goes now, instead of
    /// at the next turn of the background timers. A sign-in that failed waits
    /// only as long as it would for a pressed button.
    func retryNow() {
        PairingServer.hurry()
        lastFile = .distantPast
        lastAsk = .distantPast
        lastSend = .distantPast
        tickServer()
    }

    /// Runs once a second: sends a guest's finished round on, opens the
    /// host's new rounds, and asks after the ones waiting.
    private func tickServer() {
        let now = Date.now

        if let reply = unsentReply, now.timeIntervalSince(lastSend) >= Self.resendEvery {
            lastSend = now
            Task { [weak self] in
                let answer = await PairingServer.finish(id: reply.pairing, code: reply.guest, heat: reply.heat)
                self?.settleFinish(reply, answer)
            }
        }

        let waiting = history.filter { $0.status == .waiting && $0.usesServer }

        let unfiled = waiting.filter { !$0.filed }
        if !unfiled.isEmpty, !filing, now.timeIntervalSince(lastFile) >= Self.resendEvery {
            lastFile = now
            filing = true
            Task { [weak self] in
                for entry in unfiled.prefix(3) {
                    await self?.openRound(entry.id)
                }
                self?.filing = false
            }
        }

        askServer(waiting, now: now)
    }

    /// Opens a waiting entry's round on the server. A serial someone else has
    /// open already is minted again, while it is still only on this screen.
    private func openRound(_ id: HistoryEntry.ID) async {
        guard let entry = history.first(where: { $0.id == id }), !entry.filed else { return }
        let answer = await PairingServer.create(code: entry.serial, heat: entry.heat)
        heard(answer)
        // Too many rounds this hour: it opens once there is room again.
        guard let answer, answer.error != "too_many",
              let index = history.firstIndex(where: { $0.id == id }) else { return }
        if answer.ok, let pairing = answer.id {
            history[index].pairingId = pairing
            history[index].filed = true
            // Ended while it was opening.
            if history[index].status != .waiting {
                Task { _ = await PairingServer.cancel(id: pairing) }
            }
            return
        }
        if answer.error == "code_taken", let reading = SerialCodec.decode(entry.serial),
           entry.serial == myCode, !handedOff {
            let fresh = SerialCodec.make(questions: reading.questions, answers: reading.answers, avoiding: entry.serial)
            history[index].serial = fresh
            myCode = fresh
            lastFile = .distantPast
            return
        }
        // Can't be opened: nobody will be able to answer it.
        guard history[index].status == .waiting else { return }
        history[index].status = .expired
    }

    /// Asks the server after the waiting rounds: the one on screen briskly,
    /// the rest slowly.
    private func askServer(_ waiting: [HistoryEntry], now: Date) {
        let open = waiting.filter { $0.filed && $0.pairingId != nil }
        guard !open.isEmpty, !asking else { return }
        let shown = screen == .receipt ? open.first { $0.serial == myCode } : nil
        let every = shown == nil ? Self.askEvery.elsewhere : Self.askEvery.onReceipt
        guard now.timeIntervalSince(lastAsk) >= every else { return }
        lastAsk = now
        asking = true
        // The one on screen, or else the newest few.
        let entries = shown.map { [$0] } ?? Array(open.prefix(3))
        Task { [weak self] in
            for entry in entries {
                guard let pairing = entry.pairingId else { continue }
                let answer = await PairingServer.status(id: pairing)
                self?.heard(answer)
                guard let answer else { continue }
                self?.settleStatus(answer, for: entry.id)
            }
            self?.asking = false
        }
    }

    private static let finishedAtFormat: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()

    /// What the server said about a waiting round.
    private func settleStatus(_ answer: PairingServer.Answer, for id: HistoryEntry.ID) {
        guard let index = history.firstIndex(where: { $0.id == id }), history[index].status == .waiting else { return }
        let status = answer.ok ? (answer.status ?? "waiting") : "expired"
        switch status {
        case "done":
            guard let guest = answer.guestCode else { return }
            answeringIds.remove(id)
            let at = answer.finishedAt.flatMap { Self.finishedAtFormat.date(from: $0) }
            receive(guest: guest, at: at, for: id, peerHeat: answer.guestHeat)
        case "cancelled", "expired":
            history[index].status = status == "cancelled" ? .ended : .expired
            history[index].heat = nil
            answeringIds.remove(id)
        default:
            // Waiting, or the guest is measuring: the receipt says which.
            if status == "answering" {
                answeringIds.insert(id)
            } else {
                answeringIds.remove(id)
            }
        }
    }

    /// A reply came back through the server: the waiting entry becomes the
    /// finished pair, unread. On its own receipt, that turns 05a into 05b.
    private func receive(guest: String, at: Date?, for id: HistoryEntry.ID, peerHeat: String? = nil) {
        guard let index = history.firstIndex(where: { $0.id == id }),
              history[index].status == .waiting else { return }
        let entry = history[index]
        // Same checks as a serial typed in on 02, plus: it can't predate the serial.
        guard guest != entry.serial,
              let own = SerialCodec.decode(entry.serial),
              let theirs = SerialCodec.decode(guest),
              own.questions == theirs.questions else { return }
        if let sentAt = entry.sentAt, let at, at < sentAt.addingTimeInterval(-Self.clockSlack) {
            return
        }

        var report = report(host: entry.serial, guest: guest, questions: own.questions, palette: entry.palette)
        // The grid lives on the report now.
        report.heat = entry.heat
        report.peerHeat = HeatGrid.isGrid(peerHeat) ? peerHeat : nil
        var paired = HistoryEntry(
            serial: report.pair, meta: entry.meta, status: .unread, report: report, palette: entry.palette
        )
        paired.id = entry.id
        history[index] = paired
        if screen == .receipt && myCode == entry.serial {
            withAnimation(IR.uiCurve) { replyArrived = entry.id }
        }
    }

    /// The report for a pair other than the exchange in progress. The derived
    /// values read the exchange's state, so it is borrowed and put back.
    private func report(host: String, guest: String, questions: [Int], palette: ThermalPalette) -> MatchReport {
        let kept = (myCode, peerCode, questionSet, snapshotPalette, myHeat)
        defer { (myCode, peerCode, questionSet, snapshotPalette, myHeat) = kept }
        (myCode, peerCode, questionSet, snapshotPalette, myHeat) = (host, guest, questions, palette, nil)
        return liveReport
    }

    private static let unsentReplyKey = "meter.unsentReply.v1"

    private func persistUnsentReply() {
        guard let unsentReply, let data = try? JSONEncoder().encode(unsentReply) else {
            UserDefaults.standard.removeObject(forKey: Self.unsentReplyKey)
            return
        }
        UserDefaults.standard.set(data, forKey: Self.unsentReplyKey)
    }

    /// Picks up a reply the last launch didn't get out. Past 24 h the host's
    /// serial has expired, so there is no one left to send it to.
    private func restoreUnsentReply() {
        guard let data = UserDefaults.standard.data(forKey: Self.unsentReplyKey),
              let reply = try? JSONDecoder().decode(UnsentReply.self, from: data),
              Date.now < reply.since.addingTimeInterval(HistoryEntry.validFor) else {
            UserDefaults.standard.removeObject(forKey: Self.unsentReplyKey)
            return
        }
        unsentReply = reply
    }

    /// 05b's button: straight to the report that just came in.
    func openArrivedReply() {
        guard let entry = history.first(where: { $0.id == replyArrived }) else { return }
        open(entry)
    }

    /// A serial is good for 24 h. Past that, a waiting entry can't be picked up again.
    private func expireStale() {
        let now = Date.now
        for index in history.indices
        where history[index].status == .waiting && history[index].isPastValidity(at: now) {
            history[index].status = .expired
        }
    }

    // MARK: Report

    /// 06 shows the report it was opened with, or records this exchange's.
    private func runReport() {
        if viewing == nil {
            viewing = recordReport()
        }
        runCountUp(to: (viewing ?? liveReport).score)
    }

    private func runCountUp(to target: Int) {
        barsOn = false
        scoreAnim = 0

        scoreTask?.cancel()
        scoreTask = Task { [weak self] in
            guard let self else { return }
            // Count the percentage up over ~26 frames, eased out; the bars
            // start filling 90ms in.
            var t = 0.0
            var elapsed = 0
            while !Task.isCancelled {
                if elapsed >= 90, !self.barsOn {
                    withAnimation(IR.hud(IR.durLock)) { self.barsOn = true }
                }
                elapsed += 34
                try? await Task.sleep(for: .milliseconds(34))
                guard !Task.isCancelled else { return }
                t += 1.0 / 26
                guard t < 1 else {
                    self.scoreAnim = nil
                    return
                }
                let eased = 1 - pow(1 - t, 3)
                self.scoreAnim = Int((Double(target) * eased).rounded())
            }
        }
    }

    /// 06's 再測一次: a new round as the one who measures first, straight
    /// into the questions. Home asks first if a round of theirs is still waiting.
    func again() {
        myCode = ""
        peerCode = nil
        pairingId = nil
        mode = .host
        questionIndex = 0
        answers = [nil, nil, nil]
        input = ""
        confirming = false
        go(.home)
        startHost()
    }

    // MARK: Persistence

    /// The part of the state that survives relaunching the app: the log and
    /// the settings. Every launch starts at home, so the exchange in progress
    /// isn't kept; a waiting one is reopened from its log entry, whose serial
    /// carries the questions and answers.
    struct Saved: Codable, Equatable {
        var history: [HistoryEntry]
        var palette: ThermalPalette
        var holdSeconds: Double
        var shutter: Bool
        var pairPhoto: Bool
    }

    /// v2: serials also carry the question draw; v1 serials don't decode.
    private static let savedKey = "meter.saved.v2"

    var saved: Saved {
        Saved(history: history, palette: palette, holdSeconds: holdSeconds, shutter: shutter, pairPhoto: pairPhoto)
    }

    func persist() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        UserDefaults.standard.set(data, forKey: Self.savedKey)
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.savedKey),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        history = saved.history
        palette = saved.palette
        holdSeconds = saved.holdSeconds
        shutter = saved.shutter
        pairPhoto = saved.pairPhoto
    }

    // MARK: Settings

    /// Turning the shutter on plays it once, so you know what you turned on.
    func setShutter(_ on: Bool) {
        shutter = on
        if on { ShutterSound.play() }
    }

    func factoryReset() {
        palette = .iron
        holdSeconds = 5
        shutter = true
        pairPhoto = true
        showToast("已回復原廠設定")
    }

    func clearHistory() {
        confirmingClear = false
        // Rounds still out can't be answered once they are gone from here.
        for entry in history where entry.status == .waiting {
            guard let pairing = entry.pairingId else { continue }
            Task { _ = await PairingServer.cancel(id: pairing) }
        }
        answeringIds.removeAll()
        history.removeAll()
        showToast("紀錄已清空")
    }

    // MARK: Toast

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(IR.uiCurve) { toast = message }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, let self else { return }
            withAnimation(IR.uiCurve) { self.toast = "" }
        }
    }
}

extension MeterModel.Saved {
    /// Saves from before the settings were kept (or with a value this build
    /// doesn't know) fall back to the factory settings rather than losing the log.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        history = try c.decode([HistoryEntry].self, forKey: .history)
        palette = (try? c.decode(ThermalPalette.self, forKey: .palette)) ?? .iron
        holdSeconds = (try? c.decode(Double.self, forKey: .holdSeconds)) ?? 5
        shutter = (try? c.decode(Bool.self, forKey: .shutter)) ?? true
        pairPhoto = (try? c.decode(Bool.self, forKey: .pairPhoto)) ?? true
    }
}
