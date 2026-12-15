import SwiftUI

extension View {
    func editorSheetStyle() -> some View {
        self
            .tint(Color(red: 0.02, green: 0.52, blue: 0.51))
            #if os(macOS)
            .frame(minWidth: 500, idealWidth: 560, minHeight: 440, idealHeight: 640)
            #endif
    }

    func editorIdentifier(isURL: Bool = false) -> some View {
        self
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(isURL ? .URL : .default)
            #endif
    }
}

struct EditorForm<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDiscard = false
    let title: String
    let changed: Bool
    var saving = false
    var saveLabel = "Save"
    let save: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            Form(content: content)
                .formStyle(.grouped)
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) {
                            if changed { confirmingDiscard = true } else { dismiss() }
                        }
                        .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard) {
                            Button("Discard Changes", role: .destructive) { dismiss() }
                            Button("Keep Editing", role: .cancel) {}
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if saving {
                            ProgressView().controlSize(.small).accessibilityLabel("Saving")
                        } else {
                            Button(saveLabel, action: save)
                        }
                    }
                }
        }
        .editorSheetStyle()
        .disabled(saving)
        .interactiveDismissDisabled(changed || saving)
    }
}

struct CalendarDayPicker: View {
    let label: String
    @Binding var key: String

    var body: some View {
        DatePicker(label, selection: Binding(
            get: { EditorInput.date(key) ?? .now },
            set: { key = Toodle.dateKey($0, zone: .gmt) }
        ), displayedComponents: .date)
        .environment(\.timeZone, .gmt)
    }
}

struct RemoveValueButton: View {
    let label: String
    let remove: () -> Void

    var body: some View {
        Button(role: .destructive, action: remove) {
            Label(label, systemImage: "minus.circle")
                .labelStyle(.iconOnly)
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
    }
}
