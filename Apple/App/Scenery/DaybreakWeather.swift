import Foundation
import Observation

enum DaybreakCondition: String, Codable, Sendable {
    case clear, cloudy, rain, snow

    init?(weatherCode: Int) {
        switch weatherCode {
        case 0, 1: self = .clear
        case 2, 3, 45, 48: self = .cloudy
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 99: self = .rain
        case 71, 73, 75, 77, 85, 86: self = .snow
        default: return nil
        }
    }
}

struct WeatherPlace: Codable, Equatable, Sendable {
    let city: String?
    let latitude: Double
    let longitude: Double

    init?(city: String? = nil, latitude: Double, longitude: Double) {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.city = city
        self.latitude = (latitude * 10).rounded() / 10
        self.longitude = (longitude * 10).rounded() / 10
    }
}

struct OpenMeteo {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    private static func get<Response: Decodable>(
        _ endpoint: String, query: [URLQueryItem]
    ) async throws -> Response {
        var components = URLComponents(string: endpoint)
        components?.queryItems = query
        guard let url = components?.url else { throw URLError(.badURL) }
        try Task.checkCancellation()
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    static func search(_ city: String) async throws -> [WeatherPlace] {
        struct Results: Decodable {
            struct City: Decodable {
                let name: String
                let admin1: String?
                let country: String?
                let latitude: Double
                let longitude: Double
            }
            let results: [City]?
        }
        let response: Results = try await get("https://geocoding-api.open-meteo.com/v1/search", query: [
            URLQueryItem(name: "name", value: city),
            URLQueryItem(name: "count", value: "5"),
        ])
        return (response.results ?? []).compactMap { result in
            let label = [result.name, result.admin1, result.country].compactMap { $0 }.joined(separator: ", ")
            return WeatherPlace(city: label, latitude: result.latitude, longitude: result.longitude)
        }
    }

    static func condition(at place: WeatherPlace) async throws -> DaybreakCondition {
        struct Forecast: Decodable {
            struct Current: Decodable { let weather_code: Int }
            let current: Current
        }
        let forecast: Forecast = try await get("https://api.open-meteo.com/v1/forecast", query: [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "weather_code"),
        ])
        guard let condition = DaybreakCondition(weatherCode: forecast.current.weather_code) else {
            throw URLError(.cannotParseResponse)
        }
        return condition
    }
}

/// One opt-in and one in-flight forecast shared by all windows, independent of task sync.
@MainActor @Observable
final class DaybreakWeather {
    static let shared = DaybreakWeather()

    struct Reading: Codable {
        let condition: DaybreakCondition
        let fetched: Date
    }

    private struct Preferences: Codable {
        var place: WeatherPlace?
        var reading: Reading?
    }

    private let key = "daybreak.weather.v1"
    private let defaults: UserDefaults
    private let forecast: (WeatherPlace) async throws -> DaybreakCondition
    private var preferences: Preferences?
    private var request: Task<Void, Never>?
    private var failedAt: Date?

    init(defaults: UserDefaults = .standard,
         forecast: @escaping (WeatherPlace) async throws -> DaybreakCondition = OpenMeteo.condition) {
        self.defaults = defaults
        self.forecast = forecast
        if let data = defaults.data(forKey: key) {
            preferences = try? JSONDecoder().decode(Preferences.self, from: data)
        }
    }

    var enabled: Bool { preferences != nil }
    var place: WeatherPlace? { preferences?.place }
    var loading: Bool { request != nil }
    var failed: Bool { failedAt != nil }

    func reading(at date: Date) -> Reading? {
        guard let reading = preferences?.reading,
              (0..<6 * 3600).contains(date.timeIntervalSince(reading.fetched)) else { return nil }
        return reading
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        reset(to: enabled ? Preferences() : nil)
    }

    func select(_ place: WeatherPlace) {
        guard enabled else { return }
        if place != self.place { reset(to: Preferences(place: place)) }
        refreshIfNeeded()
    }

    private func reset(to value: Preferences?) {
        request?.cancel()
        request = nil
        failedAt = nil
        preferences = value
        persist()
    }

    private func persist() {
        if let preferences {
            defaults.set(try? JSONEncoder().encode(preferences), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    func refreshIfNeeded() {
        guard let place, !loading else { return }
        let now = Date.now
        if let latest = reading(at: now), now.timeIntervalSince(latest.fetched) < 3600 { return }
        if let failedAt, (0..<900).contains(now.timeIntervalSince(failedAt)) { return }
        request = Task {
            do {
                let condition = try await forecast(place)
                // Disabling or changing the place cancels this request, even if the
                // response is already queued on the main actor.
                guard !Task.isCancelled else { return }
                preferences?.reading = Reading(condition: condition, fetched: .now)
                failedAt = nil
                persist()
            } catch {
                guard !Task.isCancelled else { return }
                failedAt = .now
            }
            request = nil
        }
    }
}
