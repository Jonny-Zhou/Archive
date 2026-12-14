//
//  HomeClockWidget.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The clock widget: the time large, the date and the day of the week
/// under it, and a thin ring that fills as the hour goes, as a clock's
/// hand sweeps. It redraws every minute.
struct HomeClockWidget: View {
    /// The widget's size on screen.
    let frameSize: CGSize

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(on: context.date)
        }
        .background { HomeWidgetBackground() }
    }

    private func content(on date: Date) -> some View {
        let calendar = Calendar.current
        let minute = calendar.component(.minute, from: date)
        let second = calendar.component(.second, from: date)
        let hourProgress = (Double(minute) + Double(second) / 60) / 60

        return VStack(alignment: .leading, spacing: 0) {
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
                        .padding(.top, 2)
                }
                Spacer(minLength: 0)
                hourRing(progress: hourProgress)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
            Text(date.formatted(.dateTime.year().month(.wide)))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    /// A ring that fills as the hour goes by, with a dot where it is.
    private func hourRing(progress: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color(uiColor: .systemOrange), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(Color(uiColor: .systemOrange))
                .frame(width: 5, height: 5)
                .offset(y: -13)
                .rotationEffect(.degrees(progress * 360))
        }
        .frame(width: 29, height: 29)
        .accessibilityHidden(true)
    }
}
