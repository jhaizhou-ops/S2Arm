// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 清单上的时间：语言跟 App，12 / 24 小时制跟系统。
import Foundation

enum LauncherClock {
    /// `language`：App 的语言代号
    static func locale(_ language: String, hours: Locale.HourCycle = Locale.current.hourCycle) -> Locale {
        var parts = Locale.Components(identifier: language)
        parts.hourCycle = hours
        return Locale(components: parts)
    }

    /// 跟通讯软件的聊天清单一样：今天写几点，昨天写「昨天」，7 天内写星期，更早写月日，不是今年加年份
    static func short(_ date: Date, now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let f = DateFormatter(); f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone; f.formattingContext = .standalone
        switch days {
        case ...0: f.setLocalizedDateFormatFromTemplate("jmm")
        case 1:   // 系统只认真正的今天，照它算出来的「昨天」拿那个词
            f.dateStyle = .short; f.doesRelativeDateFormatting = true
            return f.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? date)
        case 2..<7: f.setLocalizedDateFormatFromTemplate("EEE")
        default: f.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "Md" : "yMd")
        }
        return f.string(from: date)
    }

    /// 完整的：几月几日几点；不是今年加年份
    static func full(_ date: Date, now: Date = Date(), locale: Locale, calendar: Calendar = .current) -> String {
        let f = DateFormatter(); f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMMdjmm" : "yMMMdjmm")
        return f.string(from: date)
    }
}
