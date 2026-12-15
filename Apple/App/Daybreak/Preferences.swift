import SwiftUI
import ImageIO
import UniformTypeIdentifiers

extension ToodleList {
    var tint: Color {
        switch color {
        case "lagoon": return .accentColor
        case "ocean": return .blue
        case "iris": return .purple
        case "honey": return .orange
        case "berry": return .pink
        default: return .secondary
        }
    }
}

struct NavigationSlots: Codable, Equatable {
    private(set) var ids = ["today", "work", "", "", ""]

    mutating func assign(_ id: String, at index: Int) {
        if !id.isEmpty, let other = ids.firstIndex(of: id) {
            ids.swapAt(index, other)
        } else {
            ids[index] = id
        }
    }

    mutating func reconcile(_ available: Set<String>) {
        ids = ids.map { available.contains($0) ? $0 : "" }
    }
}

enum RowAction: String, CaseIterable {
    case complete, delete, star, none
}

@MainActor
final class Preferences: ObservableObject {
    @Published var slots: NavigationSlots {
        didSet { defaults.set(try? JSONEncoder().encode(slots), forKey: "navigation.v1") }
    }
    @Published var smart: [ToodleList] {
        didSet { defaults.set(try? JSONEncoder().encode(smart), forKey: "smart.v1") }
    }
    @Published var photo: Data? {
        didSet { defaults.set(photo, forKey: "avatar") }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        smart = ToodleList.smart
        slots = NavigationSlots()
        photo = defaults.data(forKey: "avatar")
        if let data = defaults.data(forKey: "navigation.v1"),
           let saved = try? JSONDecoder().decode(NavigationSlots.self, from: data), saved.ids.count == 5 {
            slots = saved
        }
        if let data = defaults.data(forKey: "smart.v1"),
           let saved = try? JSONDecoder().decode([ToodleList].self, from: data),
           saved.map(\.id) == ToodleList.smart.map(\.id) {
            smart = saved
        }
    }

    func all(_ lists: [ToodleList]) -> [ToodleList] {
        let ordered = lists.sorted { left, right in
            let seed = ToodleList.initial.map(\.id)
            let a = seed.firstIndex(of: left.id) ?? seed.count
            let b = seed.firstIndex(of: right.id) ?? seed.count
            return a == b ? left.name.localizedStandardCompare(right.name) == .orderedAscending : a < b
        }
        return [smart[0]] + ordered + smart.dropFirst()
    }

    func selectPhoto(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try setThumbnail(CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    func selectPhoto(_ data: Data) throws {
        try setThumbnail(CGImageSourceCreateWithData(data as CFData, nil))
    }

    private func setThumbnail(_ source: CGImageSource?) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320
        ]
        let data = NSMutableData()
        guard let source,
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(output, bitmap, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        photo = data as Data
    }
}

struct Avatar: View {
    @EnvironmentObject var prefs: Preferences
    @AppStorage("displayName") var name = "Me"
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let data = prefs.photo,
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                let initials = name.split(separator: " ").prefix(2).compactMap(\.first)
                Text(String(initials).uppercased())
                    .font(.system(size: size * 0.37, weight: .semibold))
                    .foregroundStyle(Color(red: 0.35, green: 0.2, blue: 0.09))
            }
        }
        .frame(width: size, height: size)
        .background(Color(red: 1, green: 0.87, blue: 0.67))
        .clipShape(Circle())
        .overlay(Circle().stroke(.white.opacity(0.88), lineWidth: 2))
        .accessibilityHidden(true)
    }
}

struct ListBadge: View {
    let list: ToodleList

    var body: some View {
        Label(list.name, systemImage: list.symbol)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(list.tint)
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(list.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
    }
}
