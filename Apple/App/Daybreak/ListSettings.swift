import SwiftUI

struct ListPickerView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String
    @State private var edit: ToodleList?

    var body: some View {
        List {
            ForEach(prefs.all(store.lists)) { list in
                HStack {
                    Button {
                        selection = list.id
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: list.symbol)
                                .foregroundStyle(list.tint)
                                .frame(width: 34, height: 34)
                                .background(list.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            Text(list.name)
                            Spacer()
                            if selection == list.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }
                    Button { edit = list } label: {
                        Image(systemName: "gearshape").frame(width: 40, height: 40)
                    }.accessibilityLabel("Settings for \(list.name)")
                }
                .buttonStyle(.plain)
            }
            Button { edit = ToodleList(name: "") } label: {
                Label("New list", systemImage: "plus")
            }
        }
        .navigationTitle("All lists")
        .sheet(item: $edit) { ListSettings(list: $0) }
    }
}

struct ListSettings: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.dismiss) private var dismiss
    @State private var list: ToodleList
    @State private var confirmDelete = false
    @State private var problem: String?

    init(list: ToodleList) {
        _list = State(initialValue: list)
    }

    private var cleaned: String { list.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        prefs.all(store.lists).contains { $0.id != list.id && $0.name.caseInsensitiveCompare(cleaned) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !list.isSmart { TextField("List name", text: $list.name) }
                    if duplicate { Text("Choose a unique name.").foregroundStyle(.red) }
                    if !cleaned.isEmpty { LabeledContent("Preview") { ListBadge(list: list) } }
                }
                Section("Icon") {
                    Toggle("Automatic icon", isOn: Binding(get: { list.icon == nil }, set: { auto in
                        list.icon = auto ? nil : list.symbol
                    }))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 42))]) {
                        ForEach(ToodleList.symbols, id: \.self) { symbol in
                            Button { list.icon = symbol } label: {
                                Image(systemName: symbol).frame(width: 40, height: 42)
                                    .background(list.symbol == symbol ? list.tint.opacity(0.2) : .clear,
                                                in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(list.tint)
                            .accessibilityLabel(symbol)
                            .accessibilityAddTraits(list.symbol == symbol ? .isSelected : [])
                        }
                    }
                }
                Section("Color") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40))]) {
                        ForEach(ToodleList.colors, id: \.self) { color in
                            let tint = ToodleList(name: "", color: color).tint
                            Button { list.color = color } label: {
                                Circle().fill(tint).frame(width: 30, height: 30)
                                    .overlay { if list.color == color { Image(systemName: "checkmark").foregroundStyle(.white) } }
                                    .frame(width: 40, height: 44)
                            }.buttonStyle(.plain)
                                .accessibilityLabel(color)
                                .accessibilityAddTraits(list.color == color ? .isSelected : [])
                        }
                    }
                }
                if !list.isSmart && list.version > 0 {
                    Section {
                        Button("Delete list", role: .destructive) { confirmDelete = true }
                            .disabled(store.tasks.contains { $0.listId == list.id })
                    } footer: { Text("Move or delete all tasks, including completed ones, before deleting a list.") }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle(list.isSmart || list.version > 0 ? "List settings" : "New list")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        list.name = cleaned
                        if let i = prefs.smart.firstIndex(where: { $0.id == list.id }) {
                            prefs.smart[i] = list
                        } else if !store.save(list) {
                            problem = store.error
                            return
                        }
                        dismiss()
                    }.disabled(cleaned.isEmpty || duplicate)
                }
            }
            .confirmationDialog("Delete \(list.name)?", isPresented: $confirmDelete) {
                Button("Delete list", role: .destructive) {
                    if store.delete(list) { dismiss() } else { problem = store.error }
                }
            }
        }
        .daybreakSheet()
    }
}

struct SlotSettings: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NavigationSlots
    let focus: Int?

    init(slots: NavigationSlots, focus: Int? = nil) {
        _draft = State(initialValue: slots)
        self.focus = focus
    }

    var body: some View {
        Form {
            Section {
                ForEach(draft.ids.indices, id: \.self) { index in
                    Picker("Navbar slot \(index + 1)", selection: Binding(
                        get: { draft.ids[index] }, set: { draft.assign($0, at: index) }
                    )) {
                        Text("Empty").tag("")
                        ForEach(prefs.all(store.lists)) { list in
                            Label(list.name, systemImage: list.symbol).tag(list.id)
                        }
                    }
                    .listRowBackground(index == focus ? Color.accentColor.opacity(0.14) : nil)
                }
            } footer: {
                Text("Choosing a pinned list swaps its position. Unpinned lists are still available by swiping the landscape.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Navigation bar")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    draft.reconcile(Set(prefs.all(store.lists).map(\.id)))
                    prefs.slots = draft
                    dismiss()
                }
            }
        }
    }
}
