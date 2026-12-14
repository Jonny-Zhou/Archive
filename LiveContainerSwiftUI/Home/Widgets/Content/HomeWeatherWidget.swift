//
//  HomeWeatherWidget.swift
//  LiveContainerSwiftUI
//

import CoreLocation
import SwiftUI

/// The weather widget: where you are (or a chosen city), the temperature
/// large, the sky's symbol and words, and today's high and low. It asks
/// where you are when it first shows, unless a city is chosen; tapping it
/// while it has neither opens the city picker, as its long-press menu's
/// Edit Widget does.
struct HomeWeatherWidget: View {
    /// The widget this shows, whose city says where its weather is.
    let widget: HomeWidget
    /// The widget's item on the Home Screen, or nil in the gallery.
    let item: HomeItem?
    /// The widget's size on screen.
    let frameSize: CGSize

    @Environment(HomeScreenModel.self) private var model

    var body: some View {
        content
            .background { HomeWidgetBackground() }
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
            weather(HomeWeather(placeName: "zc.widget.weather.exampleCity".loc, latitude: 0, longitude: 0, temperature: 21, high: 26, low: 15, code: 1, isDay: true, fetchedAt: .now))
        } else if let place, let reading = HomeWeatherService.shared.reading(latitude: place.latitude, longitude: place.longitude) {
            weather(reading)
        } else if place != nil {
            loading
        } else {
            needsPlace
        }
    }

    private func weather(_ reading: HomeWeather) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: reading.placeName.isEmpty ? "—" : reading.placeName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(verbatim: "\(Int(reading.temperature.rounded()))°")
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.top, -2)
                }
                Spacer(minLength: 0)
                Image(systemName: reading.symbol)
                    .font(.system(size: 26))
                    .symbolRenderingMode(.multicolor)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            Text(verbatim: reading.condition)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Text("zc.widget.weather.highLow %lld %lld".localizeWithFormat(Int(reading.high.rounded()), Int(reading.low.rounded())))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 1)
        }
        .padding(HomeWidgetDesign.contentInset)
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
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
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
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
            .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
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
