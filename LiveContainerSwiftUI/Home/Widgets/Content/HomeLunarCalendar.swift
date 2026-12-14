//
//  HomeLunarCalendar.swift
//  LiveContainerSwiftUI
//

import Foundation

/// The Chinese lunar calendar's day for a Gregorian date, and the solar
/// terms around it: the lunar year (with its stem, branch and zodiac),
/// month and day, and which of the 24 solar terms falls today or comes
/// next. The lunar months come from the standard 1900–2100 table of month
/// lengths and leap months; the terms are found from the sun's ecliptic
/// longitude, which crosses a multiple of 15 degrees at each term.
enum HomeLunarCalendar {
    struct Day: Equatable {
        /// The lunar year, as a number (2026 for the year beginning in
        /// Gregorian 2026).
        let year: Int
        /// The lunar month, 1 to 12.
        let month: Int
        /// The lunar day, 1 to 30.
        let day: Int
        /// Whether the month is a leap month.
        let isLeapMonth: Bool

        /// The year's stem and branch, as 丙午.
        var stemBranch: String {
            let stems = ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]
            let branches = ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"]
            let offset = year - 4
            return stems[(offset % 10 + 10) % 10] + branches[(offset % 12 + 12) % 12]
        }

        /// The year's zodiac animal.
        var zodiac: String {
            let animals = ["鼠", "牛", "虎", "兔", "龙", "蛇", "马", "羊", "猴", "鸡", "狗", "猪"]
            let offset = year - 4
            return animals[(offset % 12 + 12) % 12]
        }

        /// The month's name, as 正月, with 闰 before a leap month.
        var monthName: String {
            let names = ["正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
            return (isLeapMonth ? "闰" : "") + names[min(max(month, 1), 12) - 1]
        }

        /// The day's name, as 初一 or 廿三.
        var dayName: String {
            let tens = ["初", "十", "廿", "三"]
            let ones = ["十", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
            switch day {
            case 10:
                return "初十"
            case 20:
                return "二十"
            case 30:
                return "三十"
            default:
                return tens[min(day / 10, 3)] + ones[day % 10]
            }
        }
    }

    /// A solar term and the Gregorian date it falls on.
    struct SolarTerm: Equatable {
        let name: String
        let date: Date
    }

    /// The 24 solar terms in the order the sun reaches them, from the
    /// winter solstice (longitude 270°) onward.
    private static let termNames = [
        "冬至", "小寒", "大寒", "立春", "雨水", "惊蛰", "春分", "清明",
        "谷雨", "立夏", "小满", "芒种", "夏至", "小暑", "大暑", "立秋",
        "处暑", "白露", "秋分", "寒露", "霜降", "立冬", "小雪", "大雪",
    ]

    /// The lunar day for a Gregorian date, or nil outside 1900–2100.
    static func lunarDay(for date: Date) -> Day? {
        let calendar = Calendar(identifier: .gregorian)
        let base = calendar.date(from: DateComponents(year: 1900, month: 1, day: 31))!
        let startOfDay = calendar.startOfDay(for: date)
        var offset = calendar.dateComponents([.day], from: base, to: startOfDay).day ?? 0
        guard offset >= 0 else {
            return nil
        }

        var year = 1900
        while year <= 2100 {
            let yearDays = daysInLunarYear(year)
            if offset < yearDays {
                break
            }
            offset -= yearDays
            year += 1
        }
        guard year <= 2100 else {
            return nil
        }

        let leap = leapMonth(of: year)
        var month = 1
        var isLeap = false
        while month <= 12 {
            let monthDays = isLeap ? leapMonthDays(of: year) : monthDays(of: year, month: month)
            if offset < monthDays {
                break
            }
            offset -= monthDays
            if leap == month, !isLeap {
                isLeap = true
            } else {
                isLeap = false
                month += 1
            }
        }
        return Day(year: year, month: month, day: offset + 1, isLeapMonth: isLeap)
    }

    /// The solar term that falls on a date, or the next one coming, with
    /// whether it is today's.
    static func solarTerm(around date: Date) -> (term: SolarTerm, isToday: Bool)? {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        let year = calendar.component(.year, from: date)
        // This year's terms and the first of next year's, so a date late
        // in December still finds the next term.
        var terms: [SolarTerm] = []
        for termYear in [year, year + 1] {
            terms += solarTerms(in: termYear)
        }
        terms.sort { $0.date < $1.date }
        for term in terms {
            let termDay = calendar.startOfDay(for: term.date)
            if termDay == today {
                return (term, true)
            }
            if termDay > today {
                return (term, false)
            }
        }
        return nil
    }

    /// The solar terms coming from a date on, today's first when one
    /// falls today: the next `count` of them, in order.
    static func upcomingTerms(from date: Date, count: Int) -> [SolarTerm] {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        let year = calendar.component(.year, from: date)
        var terms: [SolarTerm] = []
        for termYear in [year, year + 1] {
            terms += solarTerms(in: termYear)
        }
        return Array(
            terms
                .filter { calendar.startOfDay(for: $0.date) >= today }
                .sorted { $0.date < $1.date }
                .prefix(count)
        )
    }

    /// The 24 solar terms of a Gregorian year, found by walking the sun's
    /// longitude day by day and noting each 15-degree crossing.
    private static func solarTerms(in year: Int) -> [SolarTerm] {
        let calendar = Calendar(identifier: .gregorian)
        guard var day = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else {
            return []
        }
        var terms: [SolarTerm] = []
        var previous = solarLongitude(on: day)
        for _ in 0..<366 {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else {
                break
            }
            let longitude = solarLongitude(on: next)
            // A term is crossed when the longitude passes a multiple of 15.
            // The crossing's own moment decides its day: the samples are a
            // day apart, so the term's day is where between them the
            // longitude reaches the multiple, not simply the later sample.
            let target = (previous / 15).rounded(.down) * 15 + 15
            let crossed = longitude >= target || (previous > longitude && target >= 360)
            if crossed {
                let span = longitude >= previous ? longitude - previous : longitude + 360 - previous
                let fraction = span > 0 ? (target - previous) / span : 0
                let moment = day.addingTimeInterval(min(max(fraction, 0), 1) * 86400)
                let index = Int(target.truncatingRemainder(dividingBy: 360) / 15) % 24
                // Index 0 is longitude 0 (春分); the names run from 冬至.
                let name = termNames[(index + 6) % 24]
                terms.append(SolarTerm(name: name, date: moment))
            }
            previous = longitude
            day = next
            if calendar.component(.year, from: day) != year {
                break
            }
        }
        return terms
    }

    /// The sun's apparent ecliptic longitude in degrees, 0 to 360, by the
    /// low-precision algorithm (good to about a hundredth of a degree,
    /// which puts a term on its right day).
    private static func solarLongitude(on date: Date) -> Double {
        let julianDay = date.timeIntervalSince1970 / 86400 + 2440587.5
        let centuries = (julianDay - 2451545.0) / 36525
        let meanLongitude = 280.46646 + centuries * (36000.76983 + 0.0003032 * centuries)
        let meanAnomaly = 357.52911 + centuries * (35999.05029 - 0.0001537 * centuries)
        let anomalyRadians = meanAnomaly * .pi / 180
        let equationOfCenter = (1.914602 - centuries * (0.004817 + 0.000014 * centuries)) * sin(anomalyRadians)
            + (0.019993 - 0.000101 * centuries) * sin(2 * anomalyRadians)
            + 0.000289 * sin(3 * anomalyRadians)
        var longitude = (meanLongitude + equationOfCenter).truncatingRemainder(dividingBy: 360)
        if longitude < 0 {
            longitude += 360
        }
        return longitude
    }

    // MARK: The lunar year table

    /// Each lunar year 1900–2100 in one number: the low 4 bits are the
    /// leap month (0 for none), the next 12 bits the lengths of months
    /// 1–12 (1 for 30 days), and bit 16 the leap month's length.
    private static let lunarInfo: [Int] = [
        0x04bd8, 0x04ae0, 0x0a570, 0x054d5, 0x0d260, 0x0d950, 0x16554, 0x056a0, 0x09ad0, 0x055d2,
        0x04ae0, 0x0a5b6, 0x0a4d0, 0x0d250, 0x1d255, 0x0b540, 0x0d6a0, 0x0ada2, 0x095b0, 0x14977,
        0x04970, 0x0a4b0, 0x0b4b5, 0x06a50, 0x06d40, 0x1ab54, 0x02b60, 0x09570, 0x052f2, 0x04970,
        0x06566, 0x0d4a0, 0x0ea50, 0x06e95, 0x05ad0, 0x02b60, 0x186e3, 0x092e0, 0x1c8d7, 0x0c950,
        0x0d4a0, 0x1d8a6, 0x0b550, 0x056a0, 0x1a5b4, 0x025d0, 0x092d0, 0x0d2b2, 0x0a950, 0x0b557,
        0x06ca0, 0x0b550, 0x15355, 0x04da0, 0x0a5b0, 0x14573, 0x052b0, 0x0a9a8, 0x0e950, 0x06aa0,
        0x0aea6, 0x0ab50, 0x04b60, 0x0aae4, 0x0a570, 0x05260, 0x0f263, 0x0d950, 0x05b57, 0x056a0,
        0x096d0, 0x04dd5, 0x04ad0, 0x0a4d0, 0x0d4d4, 0x0d250, 0x0d558, 0x0b540, 0x0b6a0, 0x195a6,
        0x095b0, 0x049b0, 0x0a974, 0x0a4b0, 0x0b27a, 0x06a50, 0x06d40, 0x0af46, 0x0ab60, 0x09570,
        0x04af5, 0x04970, 0x064b0, 0x074a3, 0x0ea50, 0x06b58, 0x055c0, 0x0ab60, 0x096d5, 0x092e0,
        0x0c960, 0x0d954, 0x0d4a0, 0x0da50, 0x07552, 0x056a0, 0x0abb7, 0x025d0, 0x092d0, 0x0cab5,
        0x0a950, 0x0b4a0, 0x0baa4, 0x0ad50, 0x055d9, 0x04ba0, 0x0a5b0, 0x15176, 0x052b0, 0x0a930,
        0x07954, 0x06aa0, 0x0ad50, 0x05b52, 0x04b60, 0x0a6e6, 0x0a4e0, 0x0d260, 0x0ea65, 0x0d530,
        0x05aa0, 0x076a3, 0x096d0, 0x04afb, 0x04ad0, 0x0a4d0, 0x1d0b6, 0x0d250, 0x0d520, 0x0dd45,
        0x0b5a0, 0x056d0, 0x055b2, 0x049b0, 0x0a577, 0x0a4b0, 0x0aa50, 0x1b255, 0x06d20, 0x0ada0,
        0x14b63, 0x09370, 0x049f8, 0x04970, 0x064b0, 0x168a6, 0x0ea50, 0x06b20, 0x1a6c4, 0x0aae0,
        0x0a2e0, 0x0d2e3, 0x0c960, 0x0d557, 0x0d4a0, 0x0da50, 0x05d55, 0x056a0, 0x0a6d0, 0x055d4,
        0x052d0, 0x0a9b8, 0x0a950, 0x0b4a0, 0x0b6a6, 0x0ad50, 0x055a0, 0x0aba4, 0x0a5b0, 0x052b0,
        0x0b273, 0x06930, 0x07337, 0x06aa0, 0x0ad50, 0x14b55, 0x04b60, 0x0a570, 0x054e4, 0x0d160,
        0x0e968, 0x0d520, 0x0daa0, 0x16aa6, 0x056d0, 0x04ae0, 0x0a9d4, 0x0a2d0, 0x0d150, 0x0f252,
        0x0d520,
    ]

    private static func info(of year: Int) -> Int {
        lunarInfo[min(max(year, 1900), 2100) - 1900]
    }

    private static func leapMonth(of year: Int) -> Int {
        info(of: year) & 0xF
    }

    private static func leapMonthDays(of year: Int) -> Int {
        leapMonth(of: year) == 0 ? 0 : (info(of: year) & 0x10000) != 0 ? 30 : 29
    }

    private static func monthDays(of year: Int, month: Int) -> Int {
        (info(of: year) & (0x10000 >> month)) != 0 ? 30 : 29
    }

    private static func daysInLunarYear(_ year: Int) -> Int {
        var days = 348
        var mask = 0x8000
        while mask > 0x8 {
            if (info(of: year) & mask) != 0 {
                days += 1
            }
            mask >>= 1
        }
        return days + leapMonthDays(of: year)
    }
}
