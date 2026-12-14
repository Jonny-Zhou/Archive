//
//  HomeLunarWidget.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The almanac widget, on frosted glass: the Gregorian day large, the
/// lunar month and day under it, the year's stem, branch and zodiac, and
/// the solar term — today's in red, or the next one coming with how many
/// days away it is. The medium widget sets the date and the lunar
/// calendar side by side, with the term after next along the bottom. It
/// redraws every minute, so the day is always today's.
struct HomeLunarWidget: View {
    /// The widget's size, which picks its layout.
    let size: HomeWidgetSize
    /// The widget's size on screen.
    let frameSize: CGSize

    @Environment(\.homeWidgetFrozen) private var frozen
    @State private var frozenDate: Date?

    var body: some View {
        Group {
            if frozen {
                content(on: frozenDate ?? .now)
            } else {
                TimelineView(.everyMinute) { context in
                    content(on: context.date)
                }
            }
        }
        .onChange(of: frozen) { _, isFrozen in
            frozenDate = isFrozen ? .now : nil
        }
        .background { HomeWidgetGlassBackground() }
    }

    @ViewBuilder
    private func content(on date: Date) -> some View {
        if size == .small {
            smallContent(on: date)
        } else {
            mediumContent(on: date)
        }
    }

    private func smallContent(on date: Date) -> some View {
        let lunar = HomeLunarCalendar.lunarDay(for: date)
        let term = HomeLunarCalendar.solarTerm(around: date)

        return VStack(alignment: .leading, spacing: 0) {
            dateBlock(on: date, daySize: 40)
            if let lunar {
                Text(verbatim: "\(lunar.monthName)\(lunar.dayName)")
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 4)
                Text(verbatim: "\(lunar.stemBranch)年 · \(lunar.zodiac)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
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

    private func mediumContent(on date: Date) -> some View {
        let lunar = HomeLunarCalendar.lunarDay(for: date)
        let term = HomeLunarCalendar.solarTerm(around: date)
        // The term after the one the bottom line talks about.
        let following = HomeLunarCalendar.upcomingTerms(from: date, count: 2).dropFirst().first

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                dateBlock(on: date, daySize: 52)
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 0.5, height: 76)
                if let lunar {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: "\(lunar.monthName)\(lunar.dayName)")
                            .font(.system(size: 24, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(verbatim: "\(lunar.stemBranch)年 · \(lunar.zodiac)")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.top, 3)
                        Text(date.formatted(.dateTime.year().month().day()))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.top, 8)
                    }
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 8)
            HStack(alignment: .center, spacing: 12) {
                if let term {
                    termLine(term, on: date)
                }
                Spacer(minLength: 0)
                if let following {
                    Text(verbatim: "\(following.name) · \(following.date.formatted(.dateTime.month().day()))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    /// The Gregorian day large, with the weekday and the year and month
    /// beside it. The day takes the width it needs and is never cut
    /// short — the words beside it give way and shrink instead, so a
    /// two-digit day always shows whole.
    private func dateBlock(on date: Date, daySize: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // The bare day number: the formatted day carries
            // a suffix in some locales (「15日」) that starved
            // the words beside it into ellipses.
            Text(verbatim: "\(Calendar.current.component(.day, from: date))")
                .font(.system(size: daySize, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            VStack(alignment: .leading, spacing: 0) {
                Text(date.formatted(.dateTime.weekday(.wide)))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(date.formatted(.dateTime.year().month(.wide)))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    /// The solar term: today's in a red pill, or the next one's name and
    /// how many days away it is.
    @ViewBuilder
    private func termLine(_ term: (term: HomeLunarCalendar.SolarTerm, isToday: Bool), on date: Date) -> some View {
        if term.isToday {
            Text(verbatim: term.term.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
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
                .minimumScaleFactor(0.7)
        }
    }
}
