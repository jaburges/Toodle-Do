import SwiftUI

struct DayHeader: View {
    let count: Int
    let date: Date
    let next: ToodleList
    let choose: (AccountPage) -> Void
    let page: (Int) -> Void
    @AppStorage("seenSwipeIntro") private var seen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var sliding = false
    @State private var pressed = false
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var compact: Bool { verticalSizeClass == .compact }
    #else
    private let compact = false
    #endif
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 165

    var body: some View {
        ZStack(alignment: .topLeading) {
            DaybreakLandscape()
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("My Day").font(.system(compact ? .headline : .largeTitle, design: .rounded, weight: .bold))
                    if !compact {
                        Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
                            .font(.subheadline.weight(.medium))
                        Label("^[\(count) task](inflect: true) left", systemImage: "checkmark.circle")
                            .font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.white.opacity(0.58), in: Capsule()).padding(.top, 4)
                    }
                }
                .foregroundStyle(DaybreakLandscape.foreground)
                Spacer()
                #if os(iOS)
                AccountMenu(choose: choose)
                #endif
            }
            .padding(.horizontal, 20).padding(.top, 12)
            if DaybreakWeather.shared.enabled {
                Link("Weather: Open-Meteo", destination: URL(string: "https://open-meteo.com/")!)
                    .font(.caption2).padding(4).background(.thinMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(6)
            }
            #if os(iOS)
            if !seen && !compact { guide }
            #endif
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(height: compact ? 76 : min(max(height, 165), 245))
        .clipped()
        .listPaging(page)
        .simultaneousGesture(DragGesture(minimumDistance: 1).onChanged { _ in if !seen { seen = true } })
    }

    private var guide: some View {
        ZStack(alignment: .bottom) {
            if !reduceMotion && !voiceOver {
                ListBadge(list: next).padding(10).background(.regularMaterial, in: Capsule())
                    .offset(x: sliding ? 112 : 285, y: -63)
                Image(systemName: "hand.point.up.fill")
                    .font(.system(size: 34)).foregroundStyle(.white)
                    .overlay(alignment: .top) {
                        Circle().stroke(.white, lineWidth: 2).frame(width: 26, height: 26)
                            .offset(x: -5, y: -12).opacity(pressed ? 1 : 0)
                    }
                    .shadow(radius: 3).scaleEffect(pressed ? 0.9 : 1)
                    .offset(x: sliding ? -22 : 94, y: -48)
                    .accessibilityHidden(true)
            }
            HStack {
                Text("Swipe the scenery to switch lists").font(.caption.weight(.medium))
                Button("Skip") { seen = true }.font(.caption.bold())
            }
            .padding(.vertical, 7).padding(.horizontal, 13)
            .background(.regularMaterial, in: Capsule()).padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .task(id: reduceMotion || voiceOver) {
            sliding = false
            pressed = false
            guard !reduceMotion, !voiceOver else { return }
            do {
                try await Task.sleep(for: .milliseconds(650))
                withAnimation(.easeIn(duration: 0.2)) { pressed = true }
                try await Task.sleep(for: .milliseconds(260))
                withAnimation(.easeInOut(duration: 0.85)) { sliding = true }
                try await Task.sleep(for: .milliseconds(1100))
                withAnimation(.spring(duration: 0.5)) { sliding = false; pressed = false }
                try await Task.sleep(for: .seconds(2))
                seen = true
            } catch { return }
        }
    }
}

struct ListHeading: View {
    let list: ToodleList
    let page: (Int) -> Void
    let picker: () -> Void
    let add: () -> Void
    let search: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: search) {
                Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
            }.accessibilityLabel("Search all tasks").foregroundStyle(.secondary)
                .keyboardShortcut("f")
            Spacer(minLength: 0)
            Button { page(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }.accessibilityLabel("Previous list")
            Button(action: picker) {
                Text(list.name).font(.system(.title2, design: .rounded, weight: .bold))
                    .lineLimit(1).frame(minHeight: 44)
            }
            .accessibilityHint("Opens all lists and list settings")
            .foregroundStyle(.primary)
            Button { page(1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }.accessibilityLabel("Next list")
            Spacer(minLength: 0)
            Button(action: add) {
                Image(systemName: "plus").font(.title3.bold()).foregroundStyle(.white)
                    .frame(width: 42, height: 42).background(Color.accentColor, in: Circle())
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Add a task").keyboardShortcut("n")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .listPaging(page)
    }
}
