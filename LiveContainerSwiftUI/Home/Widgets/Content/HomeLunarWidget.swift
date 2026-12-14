//
//  HomeLunarWidget.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The almanac widget: the Gregorian day large, the lunar month and day
/// under it, the year's stem, branch and zodiac, and the solar term —
/// today's in red, or the next one coming with how many days away it is.
/// It redraws every minute, so the day is always today's.
struct HomeLunarWidget: View {
    /// The widget's size on screen.
    let frameSize: CGSize

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(on: context.date)
        }
        .background { HomeWidgetBackground() }
    }

    private func content(on date: Date) -> some View {
        let lunar = HomeLunarCalendar.lunarDay(for: date)
        let term = HomeLunarCalendar.solarTerm(around: date)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(date.formatted(.dateTime.day()))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                VStack(alignment: .leading, spacing: 0) {
                    Text(date.formatted(.dateTime.weekday(.wide)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Text(date.formatted(.dateTime.year().month(.wide)))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let lunar {
                Text(verbatim: "\(lunar.monthName)\(lunar.dayName)")
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .padding(.top, 4)
                Text(verbatim: "\(lunar.stemBranch)年 · \(lunar.zodiac)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 1)
            }
            Spacer(minLength: 0)
            if let term {
                termLine(term, on: date)
            }
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    /// The solar term: today's in a red pill, or the next one's name and
    /// how many days away it is.
    @ViewBuilder
    private func termLine(_ term: (term: HomeLunarCalendar.SolarTerm, isToday: Bool), on date: Date) -> some View {
        if term.isToday {
            Text(verbatim: term.term.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.red, in: .capsule)
        } else {
            let days = Calendar.current.dateComponents(
                [.day],
                from: Calendar.current.startOfDay(for: date),
                to: Calendar.current.startOfDay(for: term.term.date)
            ).day ?? 0
            Text("zc.widget.lunar.nextTerm %@ %lld".localizeWithFormat(term.term.name, days))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
