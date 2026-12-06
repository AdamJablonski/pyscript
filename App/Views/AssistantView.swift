import SwiftUI

struct AssistantView: View {
    @ObservedObject var assistant: AssistantViewModel
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var session: RunSession
    @ObservedObject private var models = ModelManager.shared
    @State private var input = ""
    @State private var showingSettings = false
    @AppStorage(AgentMode.defaultsKey) private var toolMode = AgentMode.auto.rawValue
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if assistant.messages.isEmpty && !assistant.isGenerating {
                            intro
                        }
                        ForEach(assistant.messages) { message in
                            MessageBubble(message: message).id(message.id)
                        }
                        if assistant.isGenerating {
                            MessageBubble(message: ChatMessage(role: .assistant,
                                                               content: assistant.streamingText.isEmpty ? "…" : assistant.streamingText))
                                .id("streaming")
                        }
                        if let error = assistant.errorMessage {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.red)
                        }
                    }
                    .padding()
                }
                .onChange(of: assistant.streamingText) { _, _ in proxy.scrollTo("streaming", anchor: .bottom) }
                .onChange(of: assistant.messages.count) { _, _ in
                    if let last = assistant.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }

            if let plan = assistant.pendingPlan {
                Button {
                    assistant.pendingPlan = plan // keeps sheet bound
                } label: {
                    Label(plan.changes.isEmpty ? "Edits could not be applied" : "Review \(plan.changes.count) change(s)",
                          systemImage: "doc.badge.gearshape")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal)
            }

            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask or describe a change…", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onSubmit(send)
                if assistant.isGenerating {
                    Button { assistant.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                        .accessibilityLabel("Stop")
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel("Send")
                }
            }
            .padding(10)
        }
        .navigationTitle("Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showingSettings = true } label: {
                    VStack(spacing: 0) {
                        Text("Assistant").font(.headline)
                        Text(models.currentName + (toolsOn ? " · tools" : ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Choose the model")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if assistant.canUndo {
                    Button { assistant.undoLastApply(in: workspace) } label: { Label("Undo AI edit", systemImage: "arrow.uturn.backward") }
                }
                Menu {
                    Button { showingSettings = true } label: { Label("Model…", systemImage: "cpu") }
                    Picker(selection: $toolMode) {
                        ForEach(AgentMode.allCases) { Text($0.title).tag($0.rawValue) }
                    } label: {
                        Label("Use tools", systemImage: "wrench.and.screwdriver")
                    }
                    .pickerStyle(.menu)
                    Button(role: .destructive) { assistant.clear() } label: { Label("Clear chat", systemImage: "trash") }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(item: Binding(get: { assistant.pendingPlan.map(IdentifiedPlan.init) },
                             set: { if $0 == nil { assistant.pendingPlan = nil } })) { item in
            EditReviewView(plan: item.plan) {
                assistant.apply(item.plan, to: workspace)
            } onDiscard: {
                assistant.pendingPlan = nil
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack { AISettingsView() }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(toolsOn
                 ? "Describe what to build or change. The assistant can read, search and run your project; you review its edits before they're applied."
                 : "Describe what to build or change. The assistant proposes edits, and you review them before they're applied.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(["Add a dark mode toggle", "Make a to-do list that saves to localStorage", "Explain app.js"], id: \.self) { s in
                Button(s) { input = s; send() }
                    .buttonStyle(.bordered)
                    .font(.callout)
            }
            if !session.errors.isEmpty {
                Button { fix() } label: { Label("Fix the last runtime error", systemImage: "wrench.and.screwdriver") }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var toolsOn: Bool {
        (AgentMode(rawValue: toolMode) ?? .auto).usesTools(for: models.choice)
    }

    private func send() {
        let text = input
        input = ""
        assistant.send(text, workspace: workspace, errors: session.errors)
    }

    func fix() {
        assistant.send(ContextBuilder.fixRequest(for: session.errors), workspace: workspace, errors: session.errors)
    }
}

private struct IdentifiedPlan: Identifiable {
    let plan: EditPlan
    var id: String { plan.changes.map(\.path).joined() + "\(plan.failures.count)" }
}

private struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        if case .activity(let isError) = message.kind {
            Label(message.content, systemImage: isError ? "exclamationmark.triangle" : "wrench.and.screwdriver")
                .font(.caption)
                .foregroundStyle(isError ? Color.orange : Color.secondary)
                .padding(.leading, 4)
                .accessibilityIdentifier("tool-activity")
        } else {
            bubble
        }
    }

    private var bubble: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            Text(message.role == .assistant ? EditBlockParser.summarizingEdits(message.content) : message.content)
                .font(.callout)
                .textSelection(.enabled)
                .padding(10)
                .background(message.role == .user ? Color.accentColor.opacity(0.15) : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 12))
            if message.role != .user { Spacer(minLength: 20) }
        }
    }
}

struct EditReviewView: View {
    let plan: EditPlan
    var onApply: () -> Void
    var onDiscard: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !plan.failures.isEmpty {
                    Section("Could not apply") {
                        ForEach(plan.failures, id: \.self) { Text($0).font(.footnote).foregroundStyle(.red) }
                    }
                }
                ForEach(plan.changes) { change in
                    Section {
                        DiffView(before: change.before ?? "", after: change.after)
                    } header: {
                        Label(change.path + (change.before == nil ? " (new)" : ""), systemImage: "doc.text")
                    }
                }
            }
            .navigationTitle("Review changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive) { onDiscard(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { onApply(); dismiss() }
                        .disabled(plan.changes.isEmpty)
                }
            }
        }
    }
}

struct DiffView: View {
    let before: String
    let after: String

    var body: some View {
        let lines = LineDiff.hunks(LineDiff.diff(before, after))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                row(line)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .listRowInsets(EdgeInsets())
    }

    @ViewBuilder
    private func row(_ line: LineDiff.Line?) -> some View {
        switch line {
        case .none:
            Text("⋯").foregroundStyle(.secondary).padding(.horizontal, 8)
        case .same(let s)?:
            Text("  " + s).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
        case .added(let s)?:
            Text("+ " + s).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.18))
        case .removed(let s)?:
            Text("- " + s).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.18))
        }
    }
}
