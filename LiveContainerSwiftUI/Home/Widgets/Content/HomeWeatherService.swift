//
//  HomeWeatherService.swift
//  LiveContainerSwiftUI
//

import CoreLocation
import Foundation

/// The weather a weather widget shows: where, how warm, what the sky is
/// doing, and today's high and low. It comes from Open-Meteo, which needs
/// no key, and is kept for half an hour so the Home Screen doesn't ask
/// again on every look.
struct HomeWeather: Codable, Equatable {
    /// The place's name as the widget shows it.
    var placeName: String
    var latitude: Double
    var longitude: Double
    /// The temperature now, in Celsius.
    var temperature: Double
    /// Today's high and low, in Celsius.
    var high: Double
    var low: Double
    /// Open-Meteo's weather code (WMO), which picks the symbol and words.
    var code: Int
    /// Whether it's day where the weather is.
    var isDay: Bool
    /// When this was fetched.
    var fetchedAt: Date

    /// The symbol for the weather, day or night as it is there.
    var symbol: String {
        switch code {
        case 0:
            isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1:
            isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 2:
            isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3:
            "cloud.fill"
        case 45, 48:
            "cloud.fog.fill"
        case 51, 53, 55, 56, 57:
            "cloud.drizzle.fill"
        case 61, 63, 65, 66, 67, 80, 81, 82:
            "cloud.rain.fill"
        case 71, 73, 75, 77, 85, 86:
            "cloud.snow.fill"
        case 95, 96, 99:
            "cloud.bolt.rain.fill"
        default:
            "cloud.fill"
        }
    }

    /// The weather in words, as the widget says it.
    var condition: String {
        switch code {
        case 0:
            "zc.widget.weather.clear".loc
        case 1:
            "zc.widget.weather.mostlyClear".loc
        case 2:
            "zc.widget.weather.partlyCloudy".loc
        case 3:
            "zc.widget.weather.overcast".loc
        case 45, 48:
            "zc.widget.weather.fog".loc
        case 51, 53, 55:
            "zc.widget.weather.drizzle".loc
        case 56, 57:
            "zc.widget.weather.freezingDrizzle".loc
        case 61, 63, 65:
            "zc.widget.weather.rain".loc
        case 66, 67:
            "zc.widget.weather.freezingRain".loc
        case 71, 73, 75, 77:
            "zc.widget.weather.snow".loc
        case 80, 81, 82:
            "zc.widget.weather.showers".loc
        case 85, 86:
            "zc.widget.weather.snowShowers".loc
        case 95:
            "zc.widget.weather.thunderstorm".loc
        case 96, 99:
            "zc.widget.weather.thunderstormHail".loc
        default:
            "zc.widget.weather.overcast".loc
        }
    }
}

/// Fetches and keeps the weather widgets' weather, one reading per place,
/// refreshed when it's more than half an hour old.
@MainActor
@Observable
final class HomeWeatherService {
    static let shared = HomeWeatherService()

    /// The last weather fetched for each place, by its key.
    private(set) var readings: [String: HomeWeather] = [:]
    /// Places being fetched now, so a place is asked for once at a time.
    @ObservationIgnored private var fetching: Set<String> = []

    private static let cacheKey = "ZCWidgetWeatherCache"
    private static let freshness: TimeInterval = 30 * 60

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([String: HomeWeather].self, from: data) {
            readings = cached
        }
    }

    /// The key a place's weather is kept under: its coordinates, rounded
    /// so nearby places share a reading.
    static func key(latitude: Double, longitude: Double) -> String {
        String(format: "%.2f,%.2f", latitude, longitude)
    }

    /// The weather kept for a place, however old.
    func reading(latitude: Double, longitude: Double) -> HomeWeather? {
        readings[Self.key(latitude: latitude, longitude: longitude)]
    }

    /// Fetches a place's weather if what's kept is stale or missing.
    /// `placeName` names it when the caller knows it (a chosen city);
    /// for where you are, the name is looked up from the coordinate.
    func refresh(latitude: Double, longitude: Double, placeName: String?) {
        let key = Self.key(latitude: latitude, longitude: longitude)
        if let kept = readings[key], Date().timeIntervalSince(kept.fetchedAt) < Self.freshness {
            return
        }
        guard !fetching.contains(key) else {
            return
        }
        fetching.insert(key)
        Task {
            defer { fetching.remove(key) }
            guard let weather = await Self.fetch(latitude: latitude, longitude: longitude, placeName: placeName) else {
                return
            }
            readings[key] = weather
            if let data = try? JSONEncoder().encode(readings) {
                UserDefaults.standard.set(data, forKey: Self.cacheKey)
            }
        }
    }

    /// Asks Open-Meteo for a place's weather now and today's range.
    private static func fetch(latitude: Double, longitude: Double, placeName: String?) async -> HomeWeather? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(latitude)),
            URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1"),
        ]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return nil
        }
        var name = placeName
        if name == nil {
            name = await Self.placeName(for: CLLocation(latitude: latitude, longitude: longitude))
        }
        return HomeWeather(
            placeName: name ?? "",
            latitude: latitude,
            longitude: longitude,
            temperature: response.current.temperature,
            high: response.daily.high.first ?? response.current.temperature,
            low: response.daily.low.first ?? response.current.temperature,
            code: response.current.code,
            isDay: response.current.isDay == 1,
            fetchedAt: Date()
        )
    }

    /// A place's name from its coordinate, its city or district.
    private static func placeName(for location: CLLocation) async -> String? {
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        let placemark = placemarks?.first
        return placemark?.locality ?? placemark?.subAdministrativeArea ?? placemark?.administrativeArea
    }

    /// Open-Meteo's answer, the parts the widget shows.
    private struct Response: Decodable {
        struct Current: Decodable {
            var temperature: Double
            var code: Int
            var isDay: Int

            enum CodingKeys: String, CodingKey {
                case temperature = "temperature_2m"
                case code = "weather_code"
                case isDay = "is_day"
            }
        }

        struct Daily: Decodable {
            var high: [Double]
            var low: [Double]

            enum CodingKeys: String, CodingKey {
                case high = "temperature_2m_max"
                case low = "temperature_2m_min"
            }
        }

        var current: Current
        var daily: Daily
    }
}

/// Finds cities by name for the weather widget's city picker, through
/// Open-Meteo's geocoding.
enum HomeWeatherGeocoding {
    /// Cities matching a name, best first.
    static func search(_ name: String) async -> [HomeWeatherCity] {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "count", value: "8"),
            URLQueryItem(name: "language", value: "zh"),
            URLQueryItem(name: "format", value: "json"),
        ]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return []
        }
        return (response.results ?? []).map { result in
            HomeWeatherCity(
                name: [result.name, result.admin1].compactMap { $0 }.joined(separator: " "),
                latitude: result.latitude,
                longitude: result.longitude
            )
        }
    }

    private struct Response: Decodable {
        struct Result: Decodable {
            var name: String
            var admin1: String?
            var latitude: Double
            var longitude: Double
        }

        var results: [Result]?
    }
}
