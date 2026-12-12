import SwiftUI

struct IdeaInputView: View {
    @Bindable var viewModel: IdeaListViewModel
    let promptViewModel: PromptViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var isInputFocused: Bool
    @State private var currentInput = ""
    @State private var showingExportSheet = false
    @State private var inlineEdit: (index: Int, original: String, text: String)?
    @State private var interruptedEdit: String?
    @State private var draftUnavailable = false
    @State private var showingSkipAlert = false
    @State private var currentHelpTip = "Enter an idea..."
    @State private var helpTimerActive = false
    @State private var showDuplicateHint = false
    @State private var duplicateHintGeneration = 0
    @State private var duplicateShakeOffset: CGFloat = 0
    
    private let helpTips = [
        "Get silly with it!",
        "Think outside the box",
        "Just say whatever pops into your head!",
        "No idea is too wild",
        "What would a kid suggest?",
        "Combine two unrelated things",
        "What's the opposite approach?",
        "Make it ridiculous!",
        "What if money was no object?",
        "Channel your inner genius",
        "Start with 'What if...'",
        "Be bold and brave",
        "Imagine the impossible",
        "Mix and match ideas",
        "Think big, then bigger!"
    ]
    
    var body: some View {
        let progress = viewModel.getProgress()
        let compact = verticalSizeClass == .compact
        NavigationStack {
            VStack(spacing: 0) {
                if !compact { progressHeader(progress) }
                VStack(spacing: compact ? 4 : 16) {
                    if !compact { promptCard.padding(.horizontal) }

                    // Single input field at the top
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 12) {
                            TextField(currentHelpTip, text: $currentInput)
                                .accessibilityIdentifier("editor.input")
                                .font(.body)
                                .focused($isInputFocused)
                                .onSubmit {
                                    addIdea()
                                }
                                .onChange(of: currentInput) { _, _ in
                                    showDuplicateHint = false
                                    duplicateHintGeneration = 0
                                    duplicateShakeOffset = 0
                                    resetHelpTimer()
                                }
                                .onChange(of: isInputFocused) { _, focused in
                                    if focused {
                                        helpTimerActive = true
                                    } else {
                                        helpTimerActive = false
                                    }
                                }
                                .submitLabel(.done)
                                .textFieldStyle(PlainTextFieldStyle())
                                .padding(12)
                                .background(Color(UIColor.systemBackground))
                                .cornerRadius(Theme.Radius.inset)
                                .overlay(
                                    RoundedRectangle(cornerRadius: Theme.Radius.inset)
                                        .stroke(
                                            isInputFocused ? Color.blue : Color(UIColor.separator),
                                            lineWidth: isInputFocused ? 2 : 1
                                        )
                                )

                            Button(action: addIdea) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title2)
                                    .foregroundColor(.blue)
                            }
                            .accessibilityLabel("Add idea")
                            .accessibilityIdentifier("editor.add")
                            .disabled(currentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if showDuplicateHint {
                            Text("Already on your list")
                                .font(.caption)
                                .foregroundColor(.orange)
                                .padding(.leading, 12)
                        }
                    }
                    .padding(.horizontal)
                    .offset(x: duplicateShakeOffset)
                    
                    // List of added ideas below
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(viewModel.ideas.enumerated().reversed()), id: \.offset) { index, idea in
                                if !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    ideaRow(at: index, text: idea)
                                        .transition(.asymmetric(
                                            insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)
                                        ))
                                }
                            }
                            
                            if compact { promptCard }
                            if progress == 0 && !compact {
                                Text("Your ideas will appear here...")
                                    .font(.body)
                                    .foregroundColor(.secondary)
                                    .padding()
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.top, compact ? 4 : 16)
            }
            .navigationTitle(compact ? "\(Int(progress * 100))% · " + (viewModel.currentIdeaList?.prompt.text ?? "Ideas") : "Add Your Ideas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button {
                            guard finishInlineEdit() else { return }
                            guard viewModel.saveDraft() else { return }
                            dismiss()
                        } label: {
                            Label("Save Draft", systemImage: "doc.badge.plus")
                        }
                        .accessibilityIdentifier("editor.saveDraft")
                        
                        #if DEBUG && targetEnvironment(simulator)
                        if AppEnvironment.uiTestID != nil, let url = URL(string: "idealoom://start") {
                            Button("Open Widget") {
                                NotificationCenter.default.post(name: .testWidgetURL, object: url)
                            }
                            .accessibilityIdentifier("editor.testWidget")
                        }
                        #endif

                        Button(role: .destructive) {
                            showingSkipAlert = true
                        } label: {
                            Label("Skip Prompt", systemImage: "forward.fill")
                        }
                    } label: {
                        Text("Options")
                    }
                    .accessibilityIdentifier("editor.options")
                }
                
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        completeList()
                    }
                    .fontWeight(.bold)
                    .accessibilityIdentifier("editor.complete")
                    .disabled(progress < 1.0)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !compact && isInputFocused && !currentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Add", action: addIdea)
                        .fontWeight(.bold)
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal)
                        .padding(.bottom, 4)
                }
            }
        }
        .sheet(isPresented: $showingExportSheet) {
            if let ideaList = viewModel.currentIdeaList {
                ExportView(
                    ideaList: ideaList,
                    promptViewModel: promptViewModel,
                    onComplete: { dismiss() },
                    onRemix: { remixPrompt in
                        showingExportSheet = false
                        viewModel.startNewList(with: remixPrompt)
                    }
                )
                .interactiveDismissDisabled()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .externalIdeasImported)) { event in
            if let affected = event.object as? Set<UUID>, let list = viewModel.currentIdeaList,
               affected.contains(list.id), !viewModel.isComplete,
               PersistenceManager.shared.loadList(id: list.id)?.isComplete != false {
                // Detach from the old identifier before the next autosave.
                viewModel.resumeDraft(IdeaList(prompt: list.prompt, ideas: viewModel.ideas))
                draftUnavailable = true
                return
            }
            viewModel.refreshAfterImport()
            // An imported deletion or reorder can replace the row under the text field.
            if let edit = inlineEdit,
               !viewModel.ideas.indices.contains(edit.index) || viewModel.ideas[edit.index] != edit.original {
                inlineEdit = nil
                let text = edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, text != edit.original, !viewModel.isDuplicate(text) {
                    interruptedEdit = text
                }
            }
        }
        .alert("Draft closed on another device", isPresented: $draftUnavailable) {
            Button("Continue as New Draft") {}
            Button("Close", role: .destructive) { dismiss() }
        } message: {
            Text("The original was completed or deleted. You can keep editing a separate copy here.")
        }
        .alert("This idea changed during sync", isPresented: Binding(
            get: { interruptedEdit != nil },
            set: { if !$0 { interruptedEdit = nil } }
        ), presenting: interruptedEdit) { text in
            Button("Add My Edit as a New Idea") { viewModel.addIdea(text) }
            Button("Discard My Edit", role: .destructive) {}
        } message: { text in
            Text("Your list has been refreshed. Do you want to keep your edit too?\n\n\(text)")
        }
        .onAppear {
            isInputFocused = true
            helpTimerActive = true
            showDuplicateHint = false
            duplicateHintGeneration = 0
            duplicateShakeOffset = 0
        }
        .onDisappear {
            helpTimerActive = false
        }
        .task(id: helpTimerActive) {
            guard helpTimerActive else { return }
            currentHelpTip = "Enter an idea..."
            do {
                try await Task.sleep(for: .seconds(3))
                withAnimation {
                    currentHelpTip = helpTips.randomElement() ?? "Enter an idea..."
                }
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(5))
                    withAnimation {
                        let newTip = helpTips.filter { $0 != currentHelpTip }.randomElement() ?? helpTips.randomElement() ?? "Enter an idea..."
                        currentHelpTip = newTip
                    }
                }
            } catch {
                // Task cancelled — expected on disappear or timer reset
            }
        }
        .task(id: duplicateHintGeneration) {
            guard duplicateHintGeneration > 0 else { return }

            do {
                if reduceMotion {
                    duplicateShakeOffset = 0
                } else {
                    withAnimation(.easeInOut(duration: 0.08)) {
                        duplicateShakeOffset = -4
                    }
                    try await Task.sleep(for: .milliseconds(80))
                    withAnimation(.easeInOut(duration: 0.16).repeatCount(3, autoreverses: true)) {
                        duplicateShakeOffset = 4
                    }
                    try await Task.sleep(for: .milliseconds(480))
                    withAnimation(.easeOut(duration: 0.1)) {
                        duplicateShakeOffset = 0
                    }
                }

                try await Task.sleep(for: .seconds(reduceMotion ? 2.0 : 1.5))
                showDuplicateHint = false
            } catch {
                // Task cancelled by a new duplicate attempt or view disappearance.
            }
        }
        .alert("Skip This Prompt?", isPresented: $showingSkipAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Skip", role: .destructive) {
                skipPrompt()
            }
        } message: {
            Text("This prompt will be marked as used and won't appear again unless you reset your prompts.")
        }
    }
    
    private func ideaRow(at index: Int, text: String) -> some View {
        IdeaRow(
            index: index,
            text: text,
            onDelete: {
                guard viewModel.ideas.indices.contains(index), viewModel.ideas[index] == text else { return }
                viewModel.removeIdea(at: index)
            },
            onUpdate: { newText in
                guard viewModel.ideas.indices.contains(index), viewModel.ideas[index] == text else { return true }
                return viewModel.updateIdea(at: index, with: newText)
            },
            onEditChange: { edit in
                if let edit {
                    inlineEdit = (index, text, edit)
                } else if inlineEdit?.index == index {
                    inlineEdit = nil
                }
            }
        )
        .id(text)
    }

    // The toolbar action can run before the text field loses focus.
    private func finishInlineEdit() -> Bool {
        guard let edit = inlineEdit,
              viewModel.ideas.indices.contains(edit.index), viewModel.ideas[edit.index] == edit.original else { return true }
        let trimmed = edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != edit.original else { return true }
        guard viewModel.updateIdea(at: edit.index, with: trimmed) else {
            triggerDuplicateHint()
            return false
        }
        inlineEdit = nil
        return true
    }

    private func addIdea() {
        let trimmedInput = currentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return }

        let didAdd = withAnimation(reduceMotion ? .none : .spring(response: 0.3, dampingFraction: 0.8)) {
            viewModel.addIdea(trimmedInput)
        }
        guard didAdd else {
            triggerDuplicateHint()
            return
        }
        
        currentInput = ""
        isInputFocused = true
    }

    private func triggerDuplicateHint() {
        showDuplicateHint = true
        duplicateHintGeneration += 1
        AccessibilityNotification.Announcement("Already on your list").post()
    }
    
    private func progressHeader(_ progress: Double) -> some View {
        VStack(spacing: 8) {
            ProgressView(value: progress)
                .progressViewStyle(LinearProgressViewStyle())
                .tint(progress >= 1.0 ? .green : .blue)
            
            Text("\(Int(progress * 100))% Complete")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .background(Theme.Surface.grouped)
    }
    
    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let prompt = viewModel.currentIdeaList?.prompt {
                // Category on top with icon
                HStack(spacing: 6) {
                    Image(systemName: prompt.flexibleCategory.icon)
                        .foregroundColor(prompt.flexibleCategory.colorValue)
                        .font(.caption)
                    
                    Text(prompt.flexibleCategory.name)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                }
                
                // Prompt text below
                Text(prompt.formattedTitle)
                    .font(.headline)
                    .fontWeight(.bold)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                // Optional help/exemplar guidance
                if let help = prompt.help, !help.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(help)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.Surface.card)
        .cornerRadius(Theme.Radius.card)
    }
    
    
    private func completeList() {
        guard finishInlineEdit() else { return }
        viewModel.markAsComplete()
        showingExportSheet = viewModel.isComplete
    }
    
    private func skipPrompt() {
        if let prompt = viewModel.currentIdeaList?.prompt {
            promptViewModel.markPromptAsUsed(prompt)
        }
        dismiss()
    }
    
    private func resetHelpTimer() {
        helpTimerActive = false
        currentHelpTip = "Enter an idea..."

        // Only restart if input is still empty and focused
        if currentInput.isEmpty && isInputFocused {
            helpTimerActive = true
        }
    }
}

struct IdeaRow: View {
    let index: Int
    let text: String
    let onDelete: () -> Void
    let onUpdate: (String) -> Bool
    let onEditChange: (String?) -> Void

    @State private var isEditing = false
    @State private var editText = ""
    @State private var showDuplicateHint = false
    @State private var duplicateHintGeneration = 0
    @FocusState private var isEditFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index + 1).")
                .font(.headline)
                .foregroundColor(.secondary)
                .frame(width: 30, alignment: .trailing)
                .padding(.top, 8)

            if isEditing {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: $editText)
                        .font(.body)
                        .focused($isEditFocused)
                        .onSubmit { commitEdit() }
                        .submitLabel(.done)
                        .textFieldStyle(PlainTextFieldStyle())
                        .padding(12)
                        .background(Color(UIColor.systemBackground))
                        .cornerRadius(Theme.Radius.inset)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.inset)
                                .stroke(Color.blue, lineWidth: 2)
                        )
                        .onChange(of: editText) { _, text in
                            onEditChange(text)
                            showDuplicateHint = false
                        }
                        .onChange(of: isEditFocused) { _, focused in
                            if !focused { commitEdit() }
                        }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(text)
                        .accessibilityIdentifier("editor.idea.\(index)")
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.Surface.card)
                        .cornerRadius(Theme.Radius.inset)
                        .onTapGesture {
                            editText = text
                            showDuplicateHint = false
                            isEditing = true
                            isEditFocused = true
                        }

                    if showDuplicateHint {
                        duplicateHint
                    }
                }
            }

            Button(action: onDelete) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundColor(.gray)
            }
            .padding(.top, 8)
        }
        .contextMenu {
            ShareLink(item: text) {
                Label("Share Idea", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .task(id: duplicateHintGeneration) {
            guard duplicateHintGeneration > 0 else { return }

            do {
                try await Task.sleep(for: .seconds(2))
                showDuplicateHint = false
            } catch {
                // Task cancelled by a new edit or row disappearance.
            }
        }
    }

    private func commitEdit() {
        guard isEditing else { return }
        onEditChange(nil)
        let trimmed = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != text {
            guard onUpdate(trimmed) else {
                editText = text
                showDuplicateHint = true
                duplicateHintGeneration += 1
                isEditing = false
                AccessibilityNotification.Announcement("Already on your list").post()
                return
            }
        }
        isEditing = false
    }

    private var duplicateHint: some View {
        Text("Already on your list")
            .font(.caption)
            .foregroundColor(.orange)
            .padding(.leading, 12)
    }
}

struct ExportView: View {
    let ideaList: IdeaList
    let promptViewModel: PromptViewModel
    let onComplete: () -> Void
    var onRemix: ((Prompt) -> Void)? = nil
    @State private var exportFormat = "text"
    @State private var showingShareSheet = false
    @State private var markPromptAsUsed = true
    @State private var remixPair: (String, String)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filledIdeas: [String] {
        ideaList.ideas.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 80))
                        .foregroundColor(.green)
                        .symbolEffect(.bounce)

                    Text("List Complete!")
                        .font(.largeTitle)
                        .fontWeight(.bold)

                    Text("Great job! You've completed your idea list.")
                        .font(.body)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)

                    Text("Your list has been saved to History.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    // Remix Challenge
                    if let pair = remixPair, onRemix != nil {
                        remixCard(idea1: pair.0, idea2: pair.1)
                    }

                    Picker("Export Format", selection: $exportFormat) {
                        Text("Plain Text").tag("text")
                        Text("Markdown").tag("markdown")
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .padding(.horizontal)

                    // Prompt usage toggle
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $markPromptAsUsed) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Mark prompt as used")
                                    .font(.subheadline)
                                    .fontWeight(.medium)

                                Text(markPromptAsUsed ?
                                    "We won't use this prompt again" :
                                    "Keep this prompt active for future use")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .toggleStyle(SwitchToggleStyle(tint: .blue))
                    }
                    .padding()
                    .background(Theme.Surface.card)
                    .cornerRadius(Theme.Radius.card)
                    .padding(.horizontal)

                    Button(action: {
                        showingShareSheet = true
                    }) {
                        Label("Export", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(Theme.Radius.card)
                    }
                    .padding(.horizontal)

                    Button("Done") {
                        handlePromptUsage()
                        onComplete()
                    }
                    .accessibilityIdentifier("export.done")
                    .font(.headline)
                }
                .padding()
            }
            .navigationTitle("Success!")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: ideaList.ideas, initial: true) { _, _ in
            shuffleRemixPair()
        }
        .sheet(isPresented: $showingShareSheet) {
            ShareSheet(activityItems: [
                exportFormat == "markdown"
                    ? ExportManager.shared.exportAsMarkdown(ideaList)
                    : ideaList.formattedForExport
            ])
        }
    }

    private func remixCard(idea1: String, idea2: String) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "shuffle")
                    .font(.headline)
                    .foregroundColor(.purple)
                Text("Remix Challenge")
                    .font(.headline)
                    .foregroundColor(.purple)
            }

            Text("What if you combined...")
                .font(.subheadline)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Text("'\(idea1)'")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                Image(systemName: "plus")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("'\(idea2)'")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 12) {
                Button {
                    withAnimation(reduceMotion ? .none : .spring(response: 0.3)) {
                        shuffleRemixPair()
                    }
                } label: {
                    Label("Shuffle", systemImage: "dice.fill")
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Theme.Surface.tertiary)
                        .cornerRadius(Theme.Radius.inset)
                }

                Button {
                    handlePromptUsage()
                    let remixText = "What if you combined '\(idea1)' with '\(idea2)'?"
                    let defaultListSize = UserDefaults.app.integer(forKey: "defaultListSize")
                    let suggestedCount = defaultListSize > 0 ? defaultListSize : 10
                    let remixPrompt = Prompt(
                        text: remixText,
                        flexibleCategory: FlexibleCategory.from(category: .creative),
                        suggestedCount: suggestedCount,
                        help: "Mash up these two ideas into something new"
                    )
                    onRemix?(remixPrompt)
                } label: {
                    Label("Try This Remix", systemImage: "arrow.right.circle.fill")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.purple)
                        .foregroundColor(.white)
                        .cornerRadius(Theme.Radius.inset)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .fill(Color.purple.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.card)
                        .stroke(Color.purple.opacity(0.2), lineWidth: 1)
                )
        )
        .padding(.horizontal)
    }

    private func shuffleRemixPair() {
        let ideas = filledIdeas
        guard ideas.count >= 2 else {
            remixPair = nil
            return
        }
        var shuffled = ideas.shuffled()
        // Imported or older lists can contain identical entries. Never retry indefinitely.
        if let current = remixPair, shuffled[0] == current.0, shuffled[1] == current.1,
           let alternative = shuffled.indices.dropFirst(2).first(where: { shuffled[$0] != current.0 }) {
            shuffled.swapAt(0, alternative)
        }
        remixPair = (shuffled[0], shuffled[1])
    }

    private func handlePromptUsage() {
        if markPromptAsUsed {
            promptViewModel.markPromptAsUsed(ideaList.prompt)
        } else {
            promptViewModel.unmarkPromptAsUsed(ideaList.prompt)
        }
    }
}
