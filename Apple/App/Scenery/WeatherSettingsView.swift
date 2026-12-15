import SwiftUI

struct WeatherSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    private let weather = DaybreakWeather.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Show weather in the landscape", isOn: Binding(
                        get: { weather.enabled }, set: { weather.setEnabled($0) }
                    ))
                } footer: {
                    Text("The sky follows your device’s clock. Weather is optional and never uses Location Services. Turning it off removes the saved place and weather from this device.")
                }

                if weather.enabled {
                    if let place = weather.place {
                        Section("Current place") {
                            Text(place.label)
                            TimelineView(.everyMinute) { time in
                                status(at: .now)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .onChange(of: time.date, initial: true) {
                                        if scenePhase == .active { weather.refreshIfNeeded() }
                                    }
                            }
                        }
                    }
                    WeatherPlaceEntry(weather: weather)
                }

                Section("Weather sources") {
                    Text("Non-commercial preview. The illustration adapts current weather data from [Open-Meteo](https://open-meteo.com/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). City data by [GeoNames](https://www.geonames.org/).")
                    Text("[Open-Meteo terms and privacy](https://open-meteo.com/en/terms)")
                }
                .font(.footnote)
            }
            .formStyle(.grouped)
            .navigationTitle("Landscape weather")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 500)
        #endif
    }

    @ViewBuilder
    private func status(at date: Date) -> some View {
        if weather.loading {
            ProgressView("Updating weather…")
        } else if let reading = weather.reading(at: date) {
            Text("\(reading.condition.rawValue.capitalized) · Updated \(reading.fetched, style: .time)")
            if weather.failed { Text("Couldn’t refresh. Showing saved weather.") }
        } else if weather.failed {
            Text("Weather unavailable. Showing the local sky until the next update.")
        }
    }
}

private struct WeatherPlaceEntry: View {
    let weather: DaybreakWeather
    @State private var useCoordinates = false
    @State private var city = ""
    @State private var submitted: String?
    @State private var results: [WeatherPlace] = []
    @State private var message: String?
    @State private var latitude = ""
    @State private var longitude = ""

    var body: some View {
        Section {
            Picker("Choose by", selection: $useCoordinates) {
                Text("City").tag(false)
                Text("Coordinates").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: useCoordinates) { clearSearch() }

            if useCoordinates {
                TextField("Latitude (−90 to 90)", text: $latitude)
                TextField("Longitude (−180 to 180)", text: $longitude)
                Button("Use coordinates") {
                    if let coordinates { use(coordinates) }
                }
                .disabled(coordinates == nil)
            } else {
                HStack {
                    TextField("City name", text: $city)
                        .onSubmit { search() }
                        .onChange(of: city) { clearSearch() }
                    Button("Search") { search() }
                        .disabled(query.count < 2 || submitted != nil)
                }
                if submitted != nil { ProgressView("Searching…") }
                if let message { Text(message).foregroundStyle(.secondary) }
                ForEach(results.indices, id: \.self) { index in
                    let place = results[index]
                    Button(place.label) { use(place) }
                }
            }
        } header: {
            Text(weather.place == nil ? "Choose a place" : "Change place")
        } footer: {
            Text("Search sends the city name to Open-Meteo. Choosing a place saves it here and sends coordinates rounded to 0.1° to Open-Meteo for hourly updates. No tasks or account details are sent.")
        }
        .task(id: submitted) {
            guard let submitted, weather.enabled else { return }
            do {
                let places = try await OpenMeteo.search(submitted)
                guard !Task.isCancelled, weather.enabled else { return }
                results = places
                if places.isEmpty { message = "No matching cities. Try another spelling." }
            } catch {
                guard !Task.isCancelled, weather.enabled else { return }
                message = "City search unavailable. Try again or enter coordinates."
            }
            self.submitted = nil
        }
    }

    private var query: String { city.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var coordinates: WeatherPlace? {
        func number(_ value: String) -> Double? {
            Double(value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: "−", with: "-"))
        }
        guard let lat = number(latitude), let lon = number(longitude) else { return nil }
        return WeatherPlace(latitude: lat, longitude: lon)
    }

    private func search() {
        guard query.count >= 2, submitted == nil else { return }
        clearSearch()
        submitted = query
    }

    private func clearSearch() {
        submitted = nil
        results = []
        message = nil
    }

    private func use(_ place: WeatherPlace) {
        weather.select(place)
        clearSearch()
        city = ""
        latitude = ""
        longitude = ""
    }
}

private extension WeatherPlace {
    var label: String { city ?? "\(latitude)°, \(longitude)°" }
}
