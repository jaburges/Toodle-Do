import SwiftUI

struct TaskLinks: View {
    @Binding var links: [ExternalReference]
    @State private var editing: LinkDraft?

    var body: some View {
        Section {
            ForEach(Array(links.enumerated()), id: \.offset) { index, link in
                HStack {
                    Button {
                        editing = LinkDraft(index: index, link: link)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(link.provider) · \(link.objectType)")
                                .font(.headline)
                            Text("\(link.account) / \(link.containerId) / \(link.objectId)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit link")
                    if let value = link.url, EditorInput.validURL(value), let url = URL(string: value) {
                        Link(destination: url) {
                            Label("Open \(link.provider)", systemImage: "arrow.up.right.square")
                                .labelStyle(.iconOnly)
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                    }
                    RemoveValueButton(label: "Remove link to \(link.objectId)") { links.remove(at: index) }
                }
            }
            Menu {
                Button("Outlook Calendar Event") { add("Outlook", "event") }
                Button("Google Calendar Event") { add("Google", "event") }
                Button("GitHub Issue") { add("GitHub", "issue") }
                Button("monday.com Item") { add("monday.com", "item") }
                Button("Custom Record") { add("", "") }
            } label: {
                Label("Add Link", systemImage: "plus")
            }
        } header: {
            Label("External links", systemImage: "link")
        } footer: {
            Text("Link by ID, with an optional web address. No sign-in or credentials needed.")
        }
        .sheet(item: $editing) { draft in
            LinkForm(draft: draft, links: $links)
        }
    }

    private func add(_ provider: String, _ type: String) {
        editing = LinkDraft(link: ExternalReference(
            provider: provider, account: "", containerId: "", objectType: type, objectId: ""
        ))
    }
}

private struct LinkDraft: Identifiable {
    let id = UUID()
    var index: Int?
    let link: ExternalReference
}

private struct LinkForm: View {
    @Environment(\.dismiss) private var dismiss
    let draft: LinkDraft
    @Binding var links: [ExternalReference]
    @State private var link: ExternalReference
    @State private var error: String?

    init(draft: LinkDraft, links: Binding<[ExternalReference]>) {
        self.draft = draft
        _links = links
        _link = State(initialValue: draft.link)
    }

    private var containerLabel: String {
        switch link.provider {
        case "Outlook", "Google": return "Calendar ID"
        case "GitHub": return "Repository"
        case "monday.com": return "Board ID"
        default: return "Container ID"
        }
    }

    var body: some View {
        EditorForm(title: draft.index == nil ? "Add Link" : "Edit Link",
                   changed: link != draft.link, saveLabel: "Done", save: apply) {
            Section("Source") {
                input("Provider", $link.provider)
                input("Account", $link.account)
                input(containerLabel, $link.containerId)
            }
            Section {
                input("Object type", $link.objectType)
                input("Object ID", $link.objectId)
                input("Web address", Binding(
                    get: { link.url ?? "" },
                    set: { link.url = $0.isEmpty ? nil : $0 }
                ), isURL: true)
            } header: {
                Text("Record")
            } footer: {
                Text("Keep the original capitalization of IDs. Changes take effect when you save the task.")
            }
        }
        .alert("Check Link", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private func input(_ title: String, _ value: Binding<String>, isURL: Bool = false) -> some View {
        LabeledContent(title) {
            TextField(isURL ? "Optional" : "Required", text: value)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
                .editorIdentifier(isURL: isURL)
        }
    }

    private func apply() {
        var updated = links
        if let index = draft.index {
            updated[index] = link
        } else {
            updated.append(link)
        }
        if let problem = EditorInput.linkError(updated) {
            error = problem
            return
        }
        links = updated
        dismiss()
    }
}
