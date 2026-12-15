# Daybreak landscape and optional weather

Use `DaybreakLandscape()` as the background of a sized header. It fills the
proposal, draws no labels, and ignores hit testing and accessibility. Keep
navigation, gestures and accessible header text in the host. For example:

```swift
header
    .foregroundStyle(DaybreakLandscape.foreground)
    .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
    .background { DaybreakLandscape() }
```

Use the opaque `#143733` foreground, including at night and in dark mode.
Keep text in the left 48% of the width and top 65% of the height. At 390×160
and 950×160 the minimum sampled contrast there was 7.67:1 across all 16 scenes.
Grow the header or give overflowing text a solid backing at large text sizes.
The sky uses the device’s clock: dawn 05:00–09:00, day 09:00–17:00, dusk
17:00–20:00, night otherwise. It does not use the selected city's time zone.

Present `.sheet(isPresented: $showWeather) { WeatherSettingsView() }`.
The sheet owns its navigation stack and Done button. Both views share
`DaybreakWeather.shared`; neither requires an environment object, third-party
SDK, location usage string, nor background capability. A sandboxed Mac app
needs outgoing connections (`com.apple.security.network.client`). Include
app-only UserDefaults use in the app's privacy manifest (reason `CA92.1`
when applicable).

## Data flow

- Off by default. Enabling alone makes no request. Explicit Search sends the
  submitted city to the [Open-Meteo geocoder](https://open-meteo.com/en/docs/geocoding-api).
  Manual coordinates bypass city search. No GPS, IP geolocation, or permission prompt.
- Selecting a result or applying coordinates sends latitude and longitude
  rounded to 0.1° to the [forecast endpoint](https://open-meteo.com/en/docs)
  for `current=weather_code`. As with any direct HTTPS request the provider
  sees the network IP. No task, account, or authentication data is attached.
  The illustration groups WMO codes into clear, cloudy (including fog), rain
  (including thunderstorms), and snow. It is not an alerts service.
- App-local UserDefaults key `daybreak.weather.v1` holds opt-in, the chosen
  place (city label if applicable and rounded coordinates), and the latest
  condition and fetch time. Search text and unrounded coordinates are not
  persisted by this feature. The ephemeral session has no URL cache or cookie
  store. Changing place drops the previous reading; switching off cancels the
  forecast and removes the key.
- Refresh on selection and while active with the landscape or settings shown,
  at most hourly after success. After failure, retry after 15 minutes and use
  a cached condition less than six hours old. Otherwise show the local
  clear-sky illustration. No periodic background job is registered.

## Attribution and release

**Non-commercial preview only.** The settings sheet credits
[Open-Meteo](https://open-meteo.com/) and [GeoNames](https://www.geonames.org/)
and identifies the illustrated adaptation under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
Keep a visible linked weather credit near any presentation of forecast data
outside the label-free artwork. The host can check `DaybreakWeather.shared.enabled`.
Review [Open-Meteo terms, limits and privacy](https://open-meteo.com/en/terms)
and the app's privacy disclosures before distribution. Commercial use requires
an appropriate provider agreement and endpoint; don't ship a paid API key in
the client.
