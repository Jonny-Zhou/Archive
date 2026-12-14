//
//  HomeWeatherWidget.swift
//  LiveContainerSwiftUI
//

import CoreLocation
import SwiftUI

/// The weather widget, on frosted glass: where you are (or a chosen
/// city), the temperature large, the sky's symbol and words, and today's
/// high and low. The medium widget adds the hours ahead and the next
/// days beside the weather now. It asks where you are when it first
/// shows, unless a city is chosen; tapping it while it has neither opens
/// the city picker, as its long-press menu's Edit Widget does.
struct HomeWeatherWidget: View {
    /// The widget this shows, whose city says where its weather is.
    let widget: HomeWidget
    /// The widget's item on the Home Screen, or nil in the gallery.
    let item: HomeItem?
    /// The widget's size, which picks its layout.
    let size: HomeWidgetSize
    /// The widget's size on screen.
    let frameSize: CGSize

    @Environment(HomeScreenModel.self) private var model

    var body: some View {
        content
            .background { HomeWidgetGlassBackground() }
            .onAppear {
                HomeMapLocation.shared.widgetAppeared()
                refresh()
            }
            .onDisappear {
                HomeMapLocation.shared.widgetDisappeared()
            }
            .onChange(of: coordinateKey) {
                refresh()
            }
    }

    /// Where the weather is for: the chosen city, or where you are.
    private var place: (latitude: Double, longitude: Double, name: String?)? {
        if let city = widget.city {
            return (city.latitude, city.longitude, city.name)
        }
        if let coordinate = HomeMapLocation.shared.coordinate {
            return (coordinate.latitude, coordinate.longitude, nil)
        }
        return nil
    }

    /// What `place` is, as a value that changes when the place does.
    private var coordinateKey: String {
        guard let place else {
            return "none"
        }
        return HomeWeatherService.key(latitude: place.latitude, longitude: place.longitude)
    }

    private func refresh() {
        guard item != nil, let place else {
            return
        }
        HomeWeatherService.shared.refresh(latitude: place.latitude, longitude: place.longitude, placeName: place.name)
    }

    @ViewBuilder
    private var content: some View {
        if item == nil {
            // The gallery's preview: a place and its weather, as an
            // example of what the widget shows.
            weather(Self.example)
        } else if let place, let reading = HomeWeatherService.shared.reading(latitude: place.latitude, longitude: place.longitude) {
            weather(reading)
        } else if place != nil {
            loading
        } else {
            needsPlace
        }
    }

    /// The weather the gallery shows as an example.
    private static var example: HomeWeather {
        HomeWeather(
            placeName: "zc.widget.weather.exampleCity".loc,
            latitude: 0,
            longitude: 0,
            temperature: 21,
            high: 26,
            low: 15,
            code: 1,
            isDay: true,
            fetchedAt: .now,
            hourly: [
                HomeWeatherHour(hour: 14, temperature: 21, code: 1, isDay: true),
                HomeWeatherHour(hour: 15, temperature: 22, code: 1, isDay: true),
                HomeWeatherHour(hour: 16, temperature: 22, code: 2, isDay: true),
                HomeWeatherHour(hour: 17, temperature: 20, code: 2, isDay: true),
                HomeWeatherHour(hour: 18, temperature: 19, code: 1, isDay: true),
            ],
            daily: [
                HomeWeatherDay(weekday: 3, high: 26, low: 15, code: 1),
                HomeWeatherDay(weekday: 4, high: 24, low: 14, code: 61),
                HomeWeatherDay(weekday: 5, high: 23, low: 13, code: 2),
                HomeWeatherDay(weekday: 6, high: 25, low: 15, code: 0),
            ]
        )
    }

    @ViewBuilder
    private func weather(_ reading: HomeWeather) -> some View {
        if size == .small {
            smallWeather(reading)
        } else {
            mediumWeather(reading)
        }
    }

    private func smallWeather(_ reading: HomeWeather) -> some View {
        // Type scales with the widget's side so the stack
        // fits the smallest screens and fills the largest.
        let scale = max(frameSize.width / HomeWidgetDesign.referenceSide, 0.95)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: reading.placeName.isEmpty ? "—" : reading.placeName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(verbatim: "\(Int(reading.temperature.rounded()))°")
                        .font(.system(size: 33 * scale, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.top, -2)
                }
                Spacer(minLength: 0)
                Image(systemName: reading.symbol)
                    .font(.system(size: 26))
                    .symbolRenderingMode(.multicolor)
                    .padding(.top, 2)
            }
            // The next hours fill the middle the small widget
            // used to leave empty; without them (a reading
            // from before forecasts), today's range bar
            // anchors the bottom instead.
            if let hourly = reading.hourly, !hourly.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(hourly.prefix(4).enumerated()), id: \.offset) { _, hour in
                        VStack(spacing: 0) {
                            Text(verbatim: "\(hour.hour)时")
                                .font(.system(size: 10 * scale))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: hour.symbol)
                                .font(.system(size: 11 * scale))
                                .symbolRenderingMode(.multicolor)
                            Text(verbatim: "\(Int(hour.temperature.rounded()))°")
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.top, 3)
            }
            Spacer(minLength: 2)
            Text(verbatim: reading.condition)
                .font(.system(size: 12.5 * scale, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text("zc.widget.weather.highLow %lld %lld".localizeWithFormat(Int(reading.high.rounded()), Int(reading.low.rounded())))
                .font(.system(size: 11.5 * scale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.top, 1)
            if reading.hourly?.isEmpty ?? true {
                rangeBar(reading)
                    .padding(.top, 5)
            }
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    /// The medium widget: the weather now on the left, and on the right
    /// the hours ahead over the next days — or, while a reading has no
    /// forecast yet, the sky's symbol large over today's range.
    private func mediumWeather(_ reading: HomeWeather) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: reading.placeName.isEmpty ? "—" : reading.placeName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(verbatim: "\(Int(reading.temperature.rounded()))°")
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.top, -2)
                Spacer(minLength: 4)
                Text(verbatim: reading.condition)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("zc.widget.weather.highLow %lld %lld".localizeWithFormat(Int(reading.high.rounded()), Int(reading.low.rounded())))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 1)
            }
            .frame(width: 112, alignment: .leading)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 0.5)
                .frame(maxHeight: .infinity)

            if let hourly = reading.hourly, !hourly.isEmpty, let daily = reading.daily, daily.count > 1 {
                forecast(hourly: hourly, daily: Array(daily.dropFirst().prefix(3)))
            } else {
                currentDetail(reading)
            }
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    /// The hours ahead in a row, and the next days under them, a line
    /// each: its weekday, its sky, and its low and high.
    private func forecast(hourly: [HomeWeatherHour], daily: [HomeWeatherDay]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(hourly.prefix(5).enumerated()), id: \.offset) { _, hour in
                    VStack(spacing: 2) {
                        Text(verbatim: "\(hour.hour)时")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: hour.symbol)
                            .font(.system(size: 13))
                            .symbolRenderingMode(.multicolor)
                        Text(verbatim: "\(Int(hour.temperature.rounded()))°")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 0.5)
                .padding(.vertical, 5)
            VStack(spacing: 3) {
                ForEach(Array(daily.enumerated()), id: \.offset) { _, day in
                    HStack(spacing: 6) {
                        Text(verbatim: Self.weekdayName(day.weekday))
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Image(systemName: day.symbol)
                            .font(.system(size: 13))
                            .symbolRenderingMode(.multicolor)
                        Spacer(minLength: 4)
                        Text(verbatim: "\(Int(day.low.rounded()))°–\(Int(day.high.rounded()))°")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A weekday's short name, 1 for Sunday to 7 for Saturday.
    private static func weekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.shortWeekdaySymbols
        guard symbols.indices.contains(weekday - 1) else {
            return ""
        }
        return symbols[weekday - 1]
    }

    /// The weather now, wide: the sky's symbol large, and where the
    /// temperature sits in today's range under it.
    private func currentDetail(_ reading: HomeWeather) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: reading.symbol)
                .font(.system(size: 46))
                .symbolRenderingMode(.multicolor)
            Spacer(minLength: 8)
            rangeBar(reading)
            HStack(spacing: 0) {
                Text(verbatim: "\(Int(reading.low.rounded()))°")
                Spacer(minLength: 0)
                Text(verbatim: "\(Int(reading.high.rounded()))°")
            }
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Today's range as a bar from cold to warm, with the temperature
    /// now marked on it.
    private func rangeBar(_ reading: HomeWeather) -> some View {
        let span = max(reading.high - reading.low, 1)
        let share = min(max((reading.temperature - reading.low) / span, 0), 1)

        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: [.blue, .cyan, .green, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 5)
                Circle()
                    .fill(.white)
                    .overlay {
                        Circle()
                            .stroke(.black.opacity(0.2), lineWidth: 0.5)
                    }
                    .frame(width: 9, height: 9)
                    .offset(x: geometry.size.width * share - 4.5)
            }
            .frame(height: 9)
        }
        .frame(height: 9)
        .accessibilityHidden(true)
    }

    private var loading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "cloud.sun.fill")
                .font(.system(size: 26))
                .symbolRenderingMode(.multicolor)
            Text("zc.widget.weather.loading".loc)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: size == .small ? .topLeading : .center)
    }

    /// No place yet: where you are isn't known or allowed, and no city is
    /// chosen. Tapping opens the city picker.
    private var needsPlace: some View {
        Button {
            if let item {
                model.weatherEditItem = item
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "location.slash.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                Text("zc.widget.weather.chooseCity".loc)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .padding(HomeWidgetDesign.contentInset)
            .frame(width: frameSize.width, height: frameSize.height, alignment: size == .small ? .topLeading : .center)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The weather widget's city picker: follow where you are, a short list of
/// cities, or search for one. Choosing writes the widget's city; following
/// where you are clears it.
struct HomeWeatherCityPicker: View {
    /// The widget being edited.
    let item: HomeItem

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [HomeWeatherCity] = []
    @State private var isSearching = false

    /// Cities offered without searching.
    private static let presets: [HomeWeatherCity] = [
        HomeWeatherCity(name: "北京", latitude: 39.9042, longitude: 116.4074),
        HomeWeatherCity(name: "上海", latitude: 31.2304, longitude: 121.4737),
        HomeWeatherCity(name: "天津", latitude: 39.3434, longitude: 117.3616),
        HomeWeatherCity(name: "广州", latitude: 23.1291, longitude: 113.2644),
        HomeWeatherCity(name: "深圳", latitude: 22.5431, longitude: 114.0579),
        HomeWeatherCity(name: "成都", latitude: 30.5728, longitude: 104.0668),
        HomeWeatherCity(name: "杭州", latitude: 30.2741, longitude: 120.1551),
        HomeWeatherCity(name: "武汉", latitude: 30.5928, longitude: 114.3055),
        HomeWeatherCity(name: "西安", latitude: 34.3416, longitude: 108.9398),
        HomeWeatherCity(name: "南京", latitude: 32.0603, longitude: 118.7969),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        choose(nil)
                    } label: {
                        Label("zc.widget.weather.followLocation".loc, systemImage: "location.fill")
                    }
                }
                if !results.isEmpty {
                    Section("zc.widget.weather.searchResults".loc) {
                        ForEach(results, id: \.self) { city in
                            cityRow(city)
                        }
                    }
                } else {
                    Section("zc.widget.weather.cities".loc) {
                        ForEach(Self.presets, id: \.self) { city in
                            cityRow(city)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "zc.widget.weather.searchCity".loc)
            .onSubmit(of: .search) {
                search()
            }
            .onChange(of: query) {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    results = []
                }
            }
            .overlay {
                if isSearching {
                    ProgressView()
                }
            }
            .navigationTitle("zc.widget.weather.chooseCityTitle".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func cityRow(_ city: HomeWeatherCity) -> some View {
        Button {
            choose(city)
        } label: {
            HStack {
                Text(verbatim: city.name)
                    .foregroundStyle(.primary)
                Spacer()
                if model.widget(for: item)?.city == city {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
    }

    private func choose(_ city: HomeWeatherCity?) {
        model.setWeatherCity(city, for: item)
        dismiss()
    }

    private func search() {
        let name = query.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            return
        }
        isSearching = true
        Task {
            results = await HomeWeatherGeocoding.search(name)
            isSearching = false
        }
    }
}
