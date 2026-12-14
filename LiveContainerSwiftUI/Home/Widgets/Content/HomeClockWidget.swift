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

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(on: context.date)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(date.formatted(.dateTime.hour().minute()))
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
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
                hourRing(progress: hourProgress, diameter: 29, lineWidth: 3, dotSize: 5)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
            Text(date.formatted(.dateTime.year().month(.wide)))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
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
    /// today circled in the ring's orange.
    private func weekStrip(on date: Date) -> some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }

        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: date)
                VStack(spacing: 3) {
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isToday ? Color(uiColor: .systemOrange) : .secondary)
                        .lineLimit(1)
                    Text(day.formatted(.dateTime.day()))
                        .font(.system(size: 13, weight: isToday ? .bold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? .white : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 22, height: 22)
                        .background {
                            if isToday {
                                Circle()
                                    .fill(Color(uiColor: .systemOrange))
                            }
                        }
                }
                .frame(maxWidth: .infinity)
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
