import SwiftUI
import AppKit

/// Edits a terminal chat's name through its own CLI and its local AgentDeck icon.
struct EditAgentSheet: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: SessionStore.EditRequest
    @State private var name: String
    @State private var icon: String
    @FocusState private var nameFocused: Bool
    @FocusState private var iconFocused: Bool

    init(request: SessionStore.EditRequest) {
        self.request = request
        _name = State(initialValue: request.name)
        _icon = State(initialValue: request.icon)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.provider.canRename ? "Rename and Icon" : "Icon").font(.headline)

            if request.provider.canRename {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Name").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("Chat name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onSubmit(save)
                    Text(renameNote)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("opencode chats cannot be renamed from AgentDeck; it names them itself. The icon is saved in AgentDeck.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    // Shows the chosen emoji and is where the system picker types into.
                    TextField("", text: $icon)
                        .textFieldStyle(.plain)
                        .font(.title)
                        .multilineTextAlignment(.center)
                        .focused($iconFocused)
                        .frame(width: 44, height: 44)
                        .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor.opacity(iconFocused ? 0.8 : 0), lineWidth: 2))
                        .onChange(of: icon) {
                            // One emoji only; picking another replaces it.
                            if icon.count > 1 { icon = String(icon.suffix(1)) }
                        }
                        .help("The icon for this chat")
                        .padding(.trailing, 6)
                    ForEach(store.quickIcons, id: \.self) { emoji in
                        Button {
                            icon = icon == emoji ? "" : emoji
                        } label: {
                            Text(emoji).font(.title3)
                                .frame(width: 30, height: 30)
                                .background(icon == emoji ? Color.accentColor.opacity(0.3) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 8) {
                    Button(action: showEmojiPicker) {
                        Label("All Emoji…", systemImage: "face.smiling")
                    }
                    .help("Open the macOS emoji picker")
                    Button("None") { icon = "" }
                        .disabled(icon.isEmpty)
                    Text("Your recent picks appear above. Shown only in AgentDeck.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            if request.provider.canRename { nameFocused = true } else { iconFocused = true }
        }
    }

    private var renameNote: String {
        switch request.provider {
        case .claude: "Sends /rename to the session, so its iTerm tab and the /resume list get the new name too."
        case .codex: "Renames the chat in Codex with /rename. The icon is saved in AgentDeck."
        case .lmStudio: ""
        }
    }

    /// The system picker inserts into whichever text field has focus, so focus the icon box first.
    private func showEmojiPicker() {
        iconFocused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.orderFrontCharacterPalette(nil)
        }
    }

    private func save() {
        store.setIcon(icon, for: request.id)
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if request.provider.canRename, !wanted.isEmpty, wanted != request.name, let session = store.sessions.first(where: { $0.id == request.id }) {
            store.rename(session, to: wanted)
        }
        dismiss()
    }
}
