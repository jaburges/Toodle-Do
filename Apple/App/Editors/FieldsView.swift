import SwiftUI

struct FieldsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: FieldDefinition?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if store.fields.isEmpty {
                        ContentUnavailableView("No Custom Fields", systemImage: "rectangle.and.pencil.and.ellipsis",
                                               description: Text("Add a field for details like a project code or budget."))
                    }
                    ForEach(store.fields) { field in
                        Button {
                            editing = field
                        } label: {
                            HStack {
                                Image(systemName: symbol(field.kind))
                                    .foregroundStyle(.tint)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(field.name).font(.headline)
                                    Text(field.kind == "url" ? "URL" : field.kind.capitalized)
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Edit custom field")
                    }
                    Button {
                        editing = FieldDefinition(name: "")
                    } label: {
                        Label("Add Field", systemImage: "plus")
                    }
                } footer: {
                    Text("Fields are available across all lists. Changes to field definitions are saved separately from task edits.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Custom Fields")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .editorSheetStyle()
        .sheet(item: $editing) { field in
            DefinitionForm(field: field, existing: store.fields.contains(where: { $0.id == field.id }))
        }
    }

    private func symbol(_ kind: String) -> String {
        switch kind {
        case "checkbox": return "checkmark.square"
        case "number": return "number"
        case "date": return "calendar"
        case "url": return "link"
        default: return "textformat"
        }
    }
}

private struct DefinitionForm: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var field: FieldDefinition
    @State private var original: FieldDefinition?
    @State private var confirmingDelete = false
    @State private var error: String?

    init(field: FieldDefinition, existing: Bool) {
        _field = State(initialValue: field)
        _original = State(initialValue: existing ? field : nil)
    }

    private var inUse: Bool {
        store.tasks.contains { $0.fields[field.id] != nil }
    }

    var body: some View {
        EditorForm(title: original == nil ? "New Field" : "Edit Field",
                   changed: original.map { $0 != field } ?? (!field.name.isEmpty || field.kind != "text"),
                   save: { commit(delete: false) }) {
            Section {
                TextField("Field name", text: $field.name)
                Picker("Type", selection: $field.kind) {
                    ForEach(FieldDefinition.kinds, id: \.self) { kind in
                        Text(kind == "url" ? "URL" : kind.capitalized).tag(kind)
                    }
                }
                .disabled(inUse)
            } footer: {
                if inUse {
                    Text("Clear this field on all tasks before changing its type or deleting it.")
                }
            }
            if let original {
                Section {
                    LabeledContent("Field ID") {
                        Text(original.id).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Button("Delete Field", role: .destructive) { confirmingDelete = true }
                        .disabled(inUse)
                        .confirmationDialog("Delete “\(original.name)”?", isPresented: $confirmingDelete,
                                            titleVisibility: .visible) {
                            Button("Delete Field", role: .destructive) { commit(delete: true) }
                        }
                }
            }
        }
        .alert("Couldn’t Update Field", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private func commit(delete: Bool) {
        guard store.fields.first(where: { $0.id == field.id }) == original else {
            error = "This field changed elsewhere. Reopen the field to edit its latest version."
            return
        }
        guard !inUse || (!delete && original?.kind == field.kind) else {
            error = "This field is now in use. Clear its values first."
            return
        }
        if delete, let original {
            guard store.delete(original) else {
                error = store.error ?? "Couldn’t delete this field."
                return
            }
        } else {
            field.name = EditorInput.trimmed(field.name)
            guard EditorInput.validLabel(field.name) else {
                error = "Enter a name of up to 4,096 characters."
                return
            }
            if store.fields.contains(where: {
                $0.id != field.id && EditorInput.trimmed($0.name).caseInsensitiveCompare(field.name) == .orderedSame
            }) {
                error = "A field with this name already exists."
                return
            }
            guard field == original || store.save(field) else {
                error = store.error ?? "Couldn’t save this field."
                return
            }
        }
        dismiss()
    }
}
