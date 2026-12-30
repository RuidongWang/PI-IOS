import Foundation
import PIiOSCore

struct TokenTotals: Equatable, Sendable {
    // 一批任务的累计值可能超过单次上报的整数范围。
    var total: Decimal = 0
    var input: Decimal = 0
    var output: Decimal = 0
    var cacheRead: Decimal = 0
    var cacheWrite: Decimal = 0
    var turns = 0
    var botsTotal: Decimal = 0
    var botsCalls = 0
    var botsMissing = 0
    var partial = 0
    var missing = 0

    var hasUsage: Bool { turns > 0 || botsCalls > 0 }
    var hasRecords: Bool { hasUsage || missing > 0 || partial > 0 }
    var hasBots: Bool { botsCalls > 0 || botsMissing > 0 }
    var sessionTotal: Decimal { total - botsTotal }

    init() {}

    init(_ sample: TokenSample) {
        guard let tokens = sample.tokens else {
            missing = 1
            if sample.source == .bots { botsMissing = 1 }
            return
        }
        total = Decimal(tokens.total)
        input = Decimal(tokens.input)
        output = Decimal(tokens.output)
        cacheRead = Decimal(tokens.cacheRead)
        cacheWrite = Decimal(tokens.cacheWrite)
        if sample.source == .bots {
            botsTotal = total
            botsCalls = 1
        } else {
            turns = 1
        }
        partial = sample.partial ? 1 : 0
    }

    static func += (sum: inout Self, next: Self) {
        sum.total += next.total
        sum.input += next.input
        sum.output += next.output
        sum.cacheRead += next.cacheRead
        sum.cacheWrite += next.cacheWrite
        sum.turns += next.turns
        sum.botsTotal += next.botsTotal
        sum.botsCalls += next.botsCalls
        sum.botsMissing += next.botsMissing
        sum.partial += next.partial
        sum.missing += next.missing
    }
}

struct TokenActivity: Sendable {
    struct Period: Sendable {
        let start: Date
        let end: Date
        let usage: TokenTotals
        var amount: Double { NSDecimalNumber(decimal: usage.total).doubleValue }
    }

    struct Series: Sendable {
        var days: [Period] = []
        var weeks: [Period] = []
        var cumulative: [Period] = []
    }

    let calendar: Calendar
    let today: Date
    let years: [Int]
    let total: TokenTotals
    let activeDays: Int
    private let byDay: [Date: TokenTotals]

    init(samples: some Sequence<TokenSample>, now: Date = .now, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        self.today = today
        var days: [Date: TokenTotals] = [:]
        var sum = TokenTotals()
        for sample in samples {
            guard let date = sample.date else { continue }
            let day = calendar.startOfDay(for: date)
            guard day <= today else { continue }
            let usage = TokenTotals(sample)
            days[day, default: TokenTotals()] += usage
            sum += usage
        }
        byDay = days
        total = sum
        activeDays = days.values.filter(\.hasUsage).count
        let years = Set(days.keys.map { calendar.component(.year, from: $0) })
        self.years = years.union([calendar.component(.year, from: today)]).sorted(by: >)
    }

    /// 每周从周一开始，首尾周只取本年度截至今天的日期。累计值承接往年记录。
    func periods(in year: Int) -> Series {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let nextYear = calendar.date(byAdding: .year, value: 1, to: start) else { return Series() }
        var running = TokenTotals()
        for (date, usage) in byDay where date < start { running += usage }
        var series = Series()
        var day = start
        var weekStart = day
        var weekly = TokenTotals()
        while day <= today, day < nextYear {
            let usage = byDay[day] ?? TokenTotals()
            series.days.append(Period(start: day, end: day, usage: usage))
            running += usage
            series.cumulative.append(Period(start: day, end: day, usage: running))
            weekly += usage
            guard let tomorrow = calendar.dateInterval(of: .day, for: day)?.end, tomorrow > day else { break }
            if calendar.component(.weekday, from: tomorrow) == calendar.firstWeekday || day == today || tomorrow >= nextYear {
                series.weeks.append(Period(start: weekStart, end: day, usage: weekly))
                weekStart = tomorrow
                weekly = TokenTotals()
            }
            day = tomorrow
        }
        return series
    }
}
