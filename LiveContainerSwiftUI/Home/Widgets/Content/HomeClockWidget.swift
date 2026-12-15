//
//  HomeClockWidget.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The clock widget, on frosted glass: the time large, the date and the
/// day of the week under it, and a thin ring that fills as the hour goes,
/// as a clock's hand sweeps. The medium widget gives the ring room and
/// adds the week under the time, today circled. It redraws every minute.
struct HomeClockWidget: View {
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
        let calendar = Calendar.current
        let minute = calendar.component(.minute, from: date)
        let second = calendar.component(.second, from: date)
        let hourProgress = (Double(minute) + Double(second) / 60) / 60

        if size == .small {
            smallContent(on: date, hourProgress: hourProgress)
        } else {
            mediumContent(on: date, hourProgress: hourProgress)
        }
    }

    private func smallContent(on date: Date, hourProgress: Double) -> some View {
        let calendar = Calendar.current
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(date.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 42, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(date.formatted(.dateTime.month().day().weekday(.wide)))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            // The ring stands at the bottom right, clear of
            // the time's digits (beside them it touched a
            // two-digit hour), and the bottom left carries
            // the week and the day of the year instead of
            // repeating the month above.
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("zc.widget.clock.weekOfYear %lld".localizeWithFormat(calendar.component(.weekOfYear, from: date)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("zc.widget.clock.dayOfYear %lld".localizeWithFormat(calendar.ordinality(of: .day, in: .year, for: date) ?? 0))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                hourRing(progress: hourProgress, diameter: 38, lineWidth: 4, dotSize: 6)
            }
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    private func mediumContent(on date: Date, hourProgress: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(date.formatted(.dateTime.hour().minute()))
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(date.formatted(.dateTime.year().month().day().weekday(.wide)))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.top, 2)
                }
                Spacer(minLength: 12)
                hourRing(progress: hourProgress, diameter: 56, lineWidth: 5, dotSize: 7)
                    .padding(.top, 2)
            }
            Spacer(minLength: 4)
            weekStrip(on: date)
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    /// The week the date falls in: each day's letter over its number,
    /// today circled in the ring's orange. Each day gets an
    /// explicit seventh of the width the widget actually has,
    /// and the number's size comes from that cell, so a
    /// two-digit day can never truncate to「1…」at any widget
    /// width (2.0.0.44).
    private func weekStrip(on date: Date) -> some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        let cellWidth = max((frameSize.width - HomeWidgetDesign.contentInset * 2) / 7, 1)
        let circle = min(26, cellWidth)
        let numberSize = min(13, circle * 0.55)

        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: date)
                VStack(spacing: 3) {
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isToday ? Color(uiColor: .systemOrange) : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    // The bare day number: the formatted day
                    // carries a suffix in some locales (「15日」)
                    // that never fits the circle.
                    Text(verbatim: "\(calendar.component(.day, from: day))")
                        .font(.system(size: numberSize, weight: isToday ? .bold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? .white : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: circle, height: circle)
                        .background {
                            if isToday {
                                Circle()
                                    .fill(Color(uiColor: .systemOrange))
                            }
                        }
                }
                .frame(width: cellWidth)
            }
        }
        .accessibilityHidden(true)
    }

    /// A ring that fills as the hour goes by, with a dot where it is.
    private func hourRing(progress: Double, diameter: Double, lineWidth: Double, dotSize: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color(uiColor: .systemOrange), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(Color(uiColor: .systemOrange))
                .frame(width: dotSize, height: dotSize)
                .offset(y: -(diameter / 2 - lineWidth / 2))
                .rotationEffect(.degrees(progress * 360))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}
