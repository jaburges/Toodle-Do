import SwiftUI

struct TaskFields: View {
    @EnvironmentObject private var store: Store
    @Binding var values: [String: String]
    @State private var managing = false

    private var missing: [String] {
        Set(values.keys).subtracting(store.fields.map(\.id)).sorted()
    }

    var body: some View {
        Section {
            ForEach(store.fields) { field in
                FieldValueRow(field: field, value: $values[field.id])
            }
            ForEach(missing, id: \.self) { id in
                HStack {
                    LabeledContent("Unavailable field: \(id)", value: values[id] ?? "")
                    RemoveValueButton(label: "Clear unavailable field") { values[id] = nil }
                }
            }
            Button {
                managing = true
            } label: {
                Label("Manage Fields", systemImage: "slider.horizontal.3")
            }
            .sheet(isPresented: $managing) { FieldsView() }
        } header: {
            Text("Custom fields")
        } footer: {
            Text("Use fields for extra details, never passwords or access tokens.")
        }
    }
}

private struct FieldValueRow: View {
    let field: FieldDefinition
    @Binding var value: String?

    private var text: Binding<String> {
        Binding(get: { value ?? "" }, set: { input in
            var updated = input
            if field.kind == "number", let separator = Locale.current.decimalSeparator, separator != "." {
                updated = updated.replacingOccurrences(of: separator, with: ".")
            }
            value = updated.isEmpty ? nil : updated
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                switch field.kind {
                case "checkbox":
                    Picker(field.name, selection: $value) {
                        Text("Not set").tag(String?.none)
                        Text("Yes").tag(Optional("true"))
                        Text("No").tag(Optional("false"))
                    }
                case "date":
                    if let key = Binding($value) {
                        CalendarDayPicker(label: field.name, key: key)
                    } else {
                        Button {
                            value = Toodle.dateKey()
                        } label: {
                            Label("Set \(field.name)", systemImage: "calendar.badge.plus")
                        }
                    }
                default:
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.name).font(.subheadline).foregroundStyle(.secondary)
                        if field.kind == "url" {
                            TextField("https://…", text: text).editorIdentifier(isURL: true)
                                .accessibilityLabel(field.name)
                        } else if field.kind == "number" {
                            TextField("Number", text: text).editorIdentifier()
                                .accessibilityLabel(field.name)
                                #if os(iOS)
                                .keyboardType(.numbersAndPunctuation)
                                #endif
                        } else {
                            TextField("Text", text: text, axis: .vertical)
                                .accessibilityLabel(field.name)
                        }
                    }
                }
                if value != nil && field.kind != "checkbox" {
                    RemoveValueButton(label: "Clear \(field.name)") { value = nil }
                }
            }
            if let value, let error = EditorInput.fieldError(value, kind: field.kind) {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }
}
