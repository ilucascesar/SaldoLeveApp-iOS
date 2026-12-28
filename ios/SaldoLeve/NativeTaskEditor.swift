import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import QuickLook
import UIKit

struct NativeRecord: Identifiable {
    let fields: JSONObject
    var id: String { fields.text("id") }
}

@MainActor
struct NativeTaskEditor: View {
    @ObservedObject var store: NativeStore
    let original: NativeTask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var task: NativeTask
    @State private var baseline: NativeTask
    @State private var acknowledged: NativeTask
    @State private var autosave: Task<Void, Never>?
    @State private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    @State private var syncFailed = false
    @State private var loading = true
    @State private var saved = false
    @State private var saving = false
    @State private var attachments: [NativeRecord] = []
    @State private var noteCursor: NativeNoteCursor?
    @State private var noteFormatRequest: NativeNoteFormatRequest?
    @State private var noteFocus: NativeNoteFocus?
    @State private var noteFocusAfterSheet: NativeNoteCursor?
    @State private var noteRemoval: NativeRecord?
    @State private var comments: [NativeRecord] = []
    @State private var comment = ""
    @State private var receiptTarget: NativeReceiptTarget?
    @State private var receiptPreview: URL?
    @State private var receiptIssue: String?
    @State private var loadingReceipt = false
    @State private var privacy = false
    @State private var history = false
    @State private var suggestions = false
    @State private var valuesRecord: NativeRecord?
    @State private var shared: NativeSharedFile?
    @State private var checklistShare: String?
    @State private var checklistScroll = NativeChecklistScroll()
    @State private var failure: String?
    @State private var pauseMenu = false
    @State private var remindersOptions = false
    @State private var repetitionOptions = false
    @State private var noteCheck: NativeRecord?
    @State private var noteViewCheck: NativeRecord?
    @State private var appearanceOptions = false
    @State private var appearanceCheck: NativeRecord?
    @State private var locationOptions = false
    @State private var publicLinkSheet = false
    @State private var publicLinkActive = false
    @State private var publicLinkCreatedAt: String?
    @State private var publicLinkToken: String?
    private var locationLabel: String {
        guard let reminder = NativeLocationReminder(task.fields) else { return "Local" }
        let name = NativePlace.list(store.platform.snapshot.config).first { $0.id == reminder.placeID }?.name ?? "Local"
        return (reminder.trigger == "leave" ? "Ao sair de " : "Ao chegar em ") + name
    }
    @State private var showComments = false
    @State private var duplicatePrompt = false
    @State private var reordering = false
    @State private var detailsSheet = false
    @State private var newCheck = ""
    @FocusState private var newCheckFocused: Bool
    @State private var newCheckID = UUID().uuidString
    @State private var closing = false
    @State private var saveStatus = ""
    @State private var transitionSave: Task<Void, Never>?
    @State private var syncNotice: String?
    @State private var reloading = false
    @State private var serverReady = false
    @State private var discardConfirm = false
    @State private var movingCheck: String?
    @State private var transferTarget: NativeTask?
    @State private var installmentGenerator = false
    @State private var installmentSelection: NativeInstallmentSelection?
    @State private var collapsedGroups: Set<String>
    @State private var checkSearch = ""
    init(store: NativeStore, original: NativeTask) {
        self.store = store; self.original = original
        let current = store.snapshot.items.first(where: { $0.id == original.id }) ?? original
        _task = State(initialValue: current)
        _baseline = State(initialValue: current)
        _acknowledged = State(initialValue: current)
        _serverReady = State(initialValue: !store.editorSyncEnabled)
        _collapsedGroups = State(initialValue: store.layout.forTask(current).taskDetailExpandDone ? [] : ["done"])
    }
    private var hasPendingChanges: Bool {
        task != acknowledged || task.id.isEmpty && (task.isNote ? noteHasText : !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !task.checks.isEmpty)
    }
    private var syncState: NativeEditorSyncState { NativeEditorSyncState.resolve(online: store.networkAvailable && !store.offline, ready: serverReady && !store.needsSync && !loading && !reloading, pending: hasPendingChanges || !newCheck.isEmpty, writing: saving, failed: syncFailed) }
    private var detailLayout: NativeLayoutPreferences { store.layout.forTask(task) }
    private var taskLocked: Bool { store.taskLocked(task.id) }
    private var editable: Bool { !taskLocked && serverReady && store.networkAvailable && !store.offline && store.snapshot.lists.first(where: { $0.id == task.categoryID })?.canEdit == true && task.status != "trashed" }
    // Categoria "Vaquinha" (nome exato): libera o total recebido e a busca nas subtarefas.
    private var isFinancing: Bool { ["financiamento", "financiamentos"].contains(store.category(task).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    private var isVaquinha: Bool { !task.id.isEmpty && store.category(task).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "vaquinha" }
    private var repeating: Binding<Bool> {
        Binding(get: { task.fields["repeat"]?.object.text("frequency") == "monthly" }, set: { value in
            task.fields["repeat"] = .object(["frequency": .string(value ? "monthly" : "none"), "interval": .number(1)])
        })
    }
    var body: some View {
        Group {
        if taskLocked {
            NavigationStack {
                NativeTaskGate(store: store, taskID: task.id)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            }
        } else {
            editor
        }
        }
        .sheet(isPresented: $privacy) { NavigationStack { NativeTaskPrivacyEditor(store: store, task: task) } }
        .sheet(isPresented: $publicLinkSheet) { NavigationStack { NativePublicLinkSheet(store: store, taskID: task.id, active: publicLinkActive, createdAt: publicLinkCreatedAt, token: publicLinkToken, onChange: { active, createdAt, token in publicLinkActive = active; publicLinkCreatedAt = createdAt; publicLinkToken = token }) } }
        .onDisappear { store.relockTasks(task.id) }
    }
    private var editor: some View {
        NavigationStack {
            synchronizedList
            .navigationTitle(editorTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { close() }.disabled(closing || loading) }
                ToolbarItem(placement: .principal) { editorTitleMenu }
                ToolbarItem(placement: .confirmationAction) { if editable { Button(task.id.isEmpty && !task.isNote ? "Adicionar" : "Salvar") { save() }.bold().disabled(closing || loading || (task.isNote ? !noteHasText && task.id.isEmpty : task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)) } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button { openReceipts() } label: { Image(systemName: "paperclip").frame(width: 38, height: 40) }.disabled((task.isNote ? !editable : task.id.isEmpty) || saving || loading).accessibilityLabel(task.isNote ? "Inserir arquivo na nota" : "Anexos e comprovantes")
                    Button { history = true } label: { Image(systemName: "clock.arrow.circlepath").frame(width: 38, height: 40) }.disabled(task.id.isEmpty || saving || loading).accessibilityLabel("Histórico")
                    Spacer()
                }
            }
            .sheet(isPresented: $installmentGenerator) { NativeInstallmentGenerator(task: $task) }
            .sheet(item: $installmentSelection) { selection in NativeInstallmentPayment(task: Binding(get: { task }, set: replaceTask), initialCheckID: selection.checkID, commit: { return await commit(closing: false) }) }
            .sheet(item: $receiptTarget, onDismiss: {
                if let cursor = noteFocusAfterSheet {
                    noteFocus = NativeNoteFocus(cursor: cursor)
                    noteFocusAfterSheet = nil
                }
            }) { target in
                NativeTaskReceipts(store: store, target: target, onFilesChanged: { attachments = $0 },
                    onAttached: { flash(task.isNote ? "Arquivo inserido" : "Comprovante anexado") },
                    onNoteChanged: { details, cursor in
                        let current = NativeTask(details.record("item"))
                        guard current.id == task.id, current.revision >= task.revision else { return }
                        adoptServer(current)
                        noteCursor = cursor
                        noteFocusAfterSheet = cursor
                    })
            }
            .confirmationDialog("Remover arquivo da nota?", isPresented: Binding(get: { noteRemoval != nil }, set: { if !$0 { noteRemoval = nil } }), titleVisibility: .visible) {
                Button("Remover", role: .destructive) {
                    if let file = noteRemoval { removeNoteFile(file) }
                }
            }
            .quickLookPreview($receiptPreview)
            .onChange(of: receiptPreview) { [receiptPreview] next in
                if let receiptPreview, receiptPreview != next { try? FileManager.default.removeItem(at: receiptPreview.deletingLastPathComponent()) }
            }
            .alert("Comprovante", isPresented: Binding(get: { receiptIssue != nil }, set: { if !$0 { receiptIssue = nil } })) {
                Button("OK") { receiptIssue = nil }
            } message: { Text(receiptIssue ?? "") }
            .sheet(isPresented: $remindersOptions) { NativeReminderOptions(fields: $task.fields) }
            .sheet(isPresented: $repetitionOptions) { NativeTaskRepetition(fields: $task.fields) }
            .sheet(item:$noteViewCheck) { check in NativeSubtaskNoteViewer(title:check.fields.text("text"),text:store.subtaskNote(task.id,check.id).text("text"),onEdit: editable ? { editNote(check) } : nil) }
            .sheet(item:$noteCheck) { check in NativeSubtaskNoteEditor(store:store,taskID:task.id,checkID:check.id,title:check.fields.text("text")) }
            .sheet(isPresented:$appearanceOptions) { NativeTaskAppearance(store:store,taskID:task.id) }
            .sheet(item:$appearanceCheck) { check in NativeTaskAppearance(store:store,taskID:task.id,checkID:check.id) }
            .sheet(isPresented: $locationOptions) { NativeTaskLocationSheet(fields: $task.fields, store: store) }
            .sheet(isPresented: $reordering) { reorderSheet }
            .sheet(isPresented: $detailsSheet) { detailsSheetView }
            .sheet(isPresented: Binding(get: { movingCheck != nil }, set: { if !$0 { movingCheck = nil } })) { transferSheet }
            .sheet(isPresented: $suggestions) { NativeSmartSuggestions(store: store, context: "task", text: task.title, excludeID: task.id) { values in
                Task { await applySuggestions(values) }
            } }
            .sheet(item: $valuesRecord) { record in NativeCheckValues(store: store, taskID: task.id, checkID: record.id) { Task { await reload() } } }
            .sheet(isPresented: $history) { NativeHistoryView(store: store, taskID: task.id) }
            .sheet(item: $shared) { NativeShareSheet(items: [$0.url]) }
            .sheet(isPresented: Binding(get: { checklistShare != nil }, set: { if !$0 { checklistShare = nil } })) {
                if let checklistShare { NativeShareSheet(items: [checklistShare]) }
            }
            .alert("Não foi possível concluir", isPresented: Binding(get: { failure != nil && !store.connectionProblem }, set: { if !$0 { failure = nil } })) {
                Button("Continuar editando") { failure = nil }
                Button("Fechar sem salvar", role: .destructive) { saved = true; dismiss() }
            } message: { Text(failure ?? "") }
            .confirmationDialog("Há alterações não confirmadas no servidor. Descartar e fechar?", isPresented: $discardConfirm, titleVisibility: .visible) { Button("Descartar e fechar", role: .destructive) { saved = true; dismiss() } }
            .confirmationDialog(task.paused ? "Retomar a cobrança?" : "Por quantos meses deseja pausar?", isPresented: $pauseMenu, titleVisibility: .visible) { if task.paused { Button("Retomar agora") { pause(months: 0, resume: true) } } else { ForEach([1, 2, 3, 6, 12], id: \.self) { months in Button("Pausar \(months) mês(es)") { pause(months: months, resume: false) } } } }
            .confirmationDialog("Incluir as subtarefas na cópia?", isPresented: $duplicatePrompt, titleVisibility: .visible) {
                Button("Com subtarefas") { Task { if await commit(closing: false) { await store.duplicate(task, withChecks: true) } } }
                Button("Sem subtarefas") { Task { if await commit(closing: false) { await store.duplicate(task, withChecks: false) } } }
            }
        }
    }
    private func editNote(_ check: NativeRecord) {
        noteViewCheck = nil
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !editable { noteCheck = check; return }
            addCheck();
            guard newCheck.isEmpty, await commit(closing: false) else { return }
            noteCheck = check
        }
    }
    private var detailsSheetView: some View {
        NavigationStack {
            Form {
                NativeDateField(fields: $task.fields, key: "startAt", title: "Início")
                Toggle("Fixar no início", isOn: flag("pinned"))
                TextField("Etiquetas, separadas por vírgula", text: Binding(get: { task.tags.joined(separator: ", ") }, set: { task.fields["tags"] = .array($0.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")) }) }))
                Picker("Atribuir a", selection: text("assignedTo")) {
                    Text("Ninguém").tag("")
                    ForEach(store.snapshot.users.map(NativeRecord.init)) { Text($0.fields.text("name")).tag($0.id) }
                }
            }
            .disabled(!editable || loading || closing)
            .navigationTitle("Mais opções").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Pronto") { detailsSheet = false } } }
        }.presentationDetents([.medium, .large])
    }
    private var editorList: some View {
        ScrollViewReader { proxy in
        List {
            Section {
                if loading { ProgressView("Carregando detalhes…") }
                #if DEBUG
                if store.isPreview && store.editorSyncEnabled {
                    Text("Envios ao servidor: \(store.syncFixtureWrites)").accessibilityIdentifier("sync-write-count")
                    if ProcessInfo.processInfo.arguments.contains("--preview-sync-live") {
                        Button("Simular alteração no computador") { Task { await store.simulateServerUpdate() } }.accessibilityIdentifier("test-server-change")
                    }
                }
                #endif
                if task.isNote { noteSheetContent }
                else {
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        guard !task.id.isEmpty else { return }
                        if !task.isDone, let next = task.nextPendingCheck, task.usesManualPayment(next) { openPayment(next.id); return }
                        Task { if await commit(closing: false) { await store.complete(task); await reload() } }
                    } label: { Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle").font(.system(size: 22, weight: .light)).frame(width: 32, height: 44).contentShape(Rectangle()) }.disabled(task.id.isEmpty || !editable || closing).accessibilityLabel(task.isDone ? "Reabrir tarefa" : task.completionLabel)
                    TextField("O que precisa ser feito?", text: text("title"), axis: .vertical).font(.system(size: 20, weight: .semibold)).lineLimit(1...6).frame(minHeight: 44).disabled(!editable || loading || closing).accessibilityIdentifier("task-title")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        if !task.checks.contains(where: { $0.date != nil }) { NativeDateChip(fields: $task.fields, enabled: editable && !closing) }
                        Menu {
                            if task.id.isEmpty { ForEach(store.editableCategories) { category in Button(category.name) {
                                task.fields["listId"] = .string(category.id)
                                if category.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "notas" { convertToNote() }
                            } } }
                            else {
                                ForEach(store.editableCategories.filter { entry in entry.fields.text("ownerId") == store.user?.id && store.snapshot.lists.first(where: { $0.id == task.categoryID })?.fields.text("ownerId") == store.user?.id }) { entry in Button(entry.name) { move(to: entry.id) } }
                            }
                        } label: { NativeChip(title: store.category(task), icon: "circle.fill", color: Color(nativeHex: store.snapshot.lists.first(where: { $0.id == task.categoryID })?.fields.text("color") ?? "#1f6feb")) }.disabled(!editable || saving)
                        Button { remindersOptions = true } label: { NativeChip(title: reminderLabel, icon: "alarm") }.disabled(!editable || saving)
                        Button { repetitionOptions = true } label: { NativeChip(title:NativeRepeatLabel.title(task.fields.record("repeat")),icon:task.fields.record("repeat").text("frequency") == "none" ? "repeat" : "repeat.circle.fill",active:task.fields.record("repeat").text("frequency") != "none") }.disabled(!editable || saving).accessibilityIdentifier("task-repeat")
                        if !task.id.isEmpty {
                            Button { Task { if editable { addCheck();guard newCheck.isEmpty,await commit(closing:false) else { return } };privacy = true } } label: { NativeChip(title:"Proteção",icon:"lock.shield",active:!store.taskProtection(task.id).isEmpty) }.disabled(saving || loading || !store.canWrite).accessibilityLabel("Proteção da tarefa")
                        }
                        Button { locationOptions = true } label: { NativeChip(title: locationLabel, icon: "location", active: NativeLocationReminder(task.fields) != nil) }.disabled(!editable || saving).accessibilityIdentifier("task-location")
                        if !task.id.isEmpty && store.category(task).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "vaquinha" {
                            Button { publicLinkSheet = true } label: { NativeChip(title: publicLinkActive ? "Link ativo" : "Link público", icon: "link", active: publicLinkActive) }.disabled(saving || loading || !store.canWrite)
                        }
                    }.padding(.vertical, 1)
                }
                TextField("Descrição ou anotações…", text: text("body"), axis: .vertical).font(.system(size: 15)).foregroundStyle(.secondary).lineLimit(2...14).disabled(!editable || loading || closing)
                if let pending = task.pendingAmount { NativeTaskPendingAmount(amount: pending) }
                if isVaquinha, let received = task.receivedAmount { NativeTaskReceivedAmount(amount: received) }
                }
            }.listRowSeparator(.hidden).listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
            if !task.isNote {
                if isFinancing { NativeTaskFinancing(store: store, task: $task, editable: editable) } else { checklistSection }
                if showComments || !comments.isEmpty { commentsSection }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(nativePaper).scrollDismissesKeyboard(.interactively)
        .task(id: loading) {
            guard !loading, let id = store.highlightedCheckID, task.checks.contains(where: { $0.id == id }) else { return }
            collapsedGroups = []
            try? await Task.sleep(nanoseconds: 150_000_000)
            withAnimation { proxy.scrollTo(id, anchor: .center) }
        }
        }
    }
    private var noteHasText: Bool {
        ![task.title, task.fields.text("body")].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private func convertToNote() {
        task = task.noteDraft(pendingLine: newCheck)
        newCheck = ""
        newCheckFocused = false
    }
    private var noteSheetContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Título", text: text("title"), axis: .vertical)
                .font(.title2.weight(.semibold)).lineLimit(1...4).disabled(!editable || loading || closing)
                .accessibilityIdentifier("note-title")
            HStack(spacing: 8) {
                Menu {
                    ForEach(store.editableCategories.filter { task.id.isEmpty || $0.fields.text("ownerId") == store.user?.id }) { category in
                        Button(category.name) {
                            if task.id.isEmpty { task.fields["listId"] = .string(category.id) }
                            else { move(to: category.id) }
                        }
                    }
                } label: { NativeChip(title: store.category(task), icon: "folder") }
                .disabled(!editable || saving || (!task.id.isEmpty && store.snapshot.lists.first(where: { $0.id == task.categoryID })?.fields.text("ownerId") != store.user?.id))
                if !task.id.isEmpty {
                    Button { Task { if editable {  guard await commit(closing: false) else { return } }; privacy = true } } label: {
                        NativeChip(title: "Proteção", icon: "lock.shield", active: !store.taskProtection(task.id).isEmpty)
                    }.disabled(saving || loading || !store.canWrite)
                }
            }
            if editable {
                NativeNoteToolbar { action in
                    if action == .separator { insertNoteSeparator() }
                    else { noteFormatRequest = NativeNoteFormatRequest(action: action, index: noteCursor?.index ?? 0) }
                }.disabled(loading || closing)
            }
            noteDocumentView
        }.padding(.vertical, 6)
    }
    private var noteDocument: [JSONValue] { NativeNoteDocument.blocks(task.fields, fileIDs: attachments.map(\.id)) }
    private var noteDocumentView: some View {
        let blocks = noteDocument
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                if case .string(let value) = blocks[index] {
                    if editable || !value.isEmpty {
                        ZStack(alignment: .topLeading) {
                            if editable && blocks.count == 1 && value.isEmpty {
                                Text("Comece a escrever…").foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                            NativeNoteText(runs: noteRuns(at: index), editable: editable && !loading && !closing,
                                           focus: noteFocus?.cursor.index == index ? noteFocus : nil,
                                           format: noteFormatRequest?.index == index ? noteFormatRequest : nil,
                                           formatUsed: { id in if noteFormatRequest?.id == id { noteFormatRequest = nil } }) { offset in
                                noteCursor = NativeNoteCursor(index: index, offset: offset)
                            }
                        }.frame(minHeight: 26)
                    }
                } else if blocks[index].object["separator"]?.bool == true {
                    NativeNoteSeparatorRow(editable: editable) { removeNoteSeparator(at: index) }
                } else if let file = attachments.first(where: { $0.id == blocks[index].object.text("fileId") }) {
                    NativeNoteMedia(api: store.api, file: file) { previewReceipt(file) }
                        .contextMenu {
                            if editable && !saving { Button("Remover arquivo", role: .destructive) { noteRemoval = file } }
                        }
                }
            }
            if editable { Spacer(minLength: 180).allowsHitTesting(false) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func noteRuns(at index: Int) -> Binding<[NativeNoteRun]> {
        Binding(get: {
            let blocks = noteDocument
            return NativeNoteDocument.runs(task.fields, index: index, text: blocks.indices.contains(index) ? blocks[index].string : "")
        }, set: { runs in
            var blocks = noteDocument
            guard blocks.indices.contains(index), case .string = blocks[index] else { return }
            blocks[index] = .string(runs.map(\.text).joined())
            var formatting = task.fields.objects("noteFormatting").filter { $0.integer("index") != index }
            if runs.contains(where: \.styled) {
                formatting.append(["index": .number(Double(index)), "runs": .array(runs.map { .object($0.fields) })])
            }
            task.fields["noteBlocks"] = .array(blocks)
            task.fields["noteFormatting"] = .array(formatting.sorted { $0.integer("index") < $1.integer("index") }.map(JSONValue.object))
            task.fields["body"] = .string(NativeNoteDocument.text(blocks))
        })
    }
    // Separador: quebra o bloco de texto do cursor em dois, com uma linha entre eles, só pra organização visual.
    private func insertNoteSeparator() {
        guard let cursor = noteCursor else { return }
        var blocks = noteDocument
        guard blocks.indices.contains(cursor.index), case .string(let text) = blocks[cursor.index] else { return }
        let runs = NativeNoteDocument.runs(task.fields, index: cursor.index, text: text)
        let offset = min(cursor.offset, text.unicodeScalars.count)
        var before: [NativeNoteRun] = [], after: [NativeNoteRun] = []
        var consumed = 0
        for run in runs {
            let scalars = Array(run.text.unicodeScalars)
            if consumed >= offset { after.append(run) }
            else if consumed + scalars.count <= offset { before.append(run) }
            else {
                let cut = offset - consumed
                var head = run; head.text = String(String.UnicodeScalarView(scalars[0..<cut]))
                var tail = run; tail.text = String(String.UnicodeScalarView(scalars[cut...]))
                if !head.text.isEmpty { before.append(head) }
                if !tail.text.isEmpty { after.append(tail) }
            }
            consumed += scalars.count
        }
        blocks[cursor.index] = .string(before.map(\.text).joined())
        blocks.insert(contentsOf: [.object(["separator": .bool(true)]), .string(after.map(\.text).joined())], at: cursor.index + 1)
        var formatting = task.fields.objects("noteFormatting").filter { $0.integer("index") != cursor.index }
            .map { entry -> JSONObject in
                var updated = entry
                let idx = entry.integer("index")
                if idx > cursor.index { updated["index"] = .number(Double(idx + 2)) }
                return updated
            }
        if before.contains(where: \.styled) { formatting.append(["index": .number(Double(cursor.index)), "runs": .array(before.map { .object($0.fields) })]) }
        if after.contains(where: \.styled) { formatting.append(["index": .number(Double(cursor.index + 2)), "runs": .array(after.map { .object($0.fields) })]) }
        task.fields["noteBlocks"] = .array(blocks)
        task.fields["noteFormatting"] = .array(formatting.sorted { $0.integer("index") < $1.integer("index") }.map(JSONValue.object))
        task.fields["body"] = .string(NativeNoteDocument.text(blocks))
        let next = NativeNoteCursor(index: cursor.index + 2, offset: 0)
        noteCursor = next
        noteFocus = NativeNoteFocus(cursor: next)
    }
    private func removeNoteSeparator(at index: Int) {
        var blocks = noteDocument
        guard index > 0, index + 1 < blocks.count, case .string(let beforeText) = blocks[index - 1], case .string(let afterText) = blocks[index + 1] else { return }
        let beforeRuns = NativeNoteDocument.runs(task.fields, index: index - 1, text: beforeText)
        let afterRuns = NativeNoteDocument.runs(task.fields, index: index + 1, text: afterText)
        blocks[index - 1] = .string(beforeText + afterText)
        blocks.removeSubrange(index...(index + 1))
        var formatting = task.fields.objects("noteFormatting").filter { $0.integer("index") != index - 1 && $0.integer("index") != index + 1 }
            .map { entry -> JSONObject in
                var updated = entry
                let idx = entry.integer("index")
                if idx > index + 1 { updated["index"] = .number(Double(idx - 2)) }
                return updated
            }
        let merged = beforeRuns + afterRuns
        if merged.contains(where: \.styled) { formatting.append(["index": .number(Double(index - 1)), "runs": .array(merged.map { .object($0.fields) })]) }
        task.fields["noteBlocks"] = .array(blocks)
        task.fields["noteFormatting"] = .array(formatting.sorted { $0.integer("index") < $1.integer("index") }.map(JSONValue.object))
        task.fields["body"] = .string(NativeNoteDocument.text(blocks))
        noteCursor = NativeNoteCursor(index: index - 1, offset: beforeText.unicodeScalars.count)
    }
    private func removeNoteFile(_ file: NativeRecord) {
        Task {

            guard await commit(closing: false) else { return }
            do {
                _ = try await store.mutate("org_delete_attachment", ["id": .string(file.id)])
                noteCursor = nil
                await reload()
            } catch { receiptIssue = error.localizedDescription }
        }
    }
    private var synchronizedList: some View {
        editorList
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: syncState == .synced ? "checkmark.icloud" : "arrow.triangle.2.circlepath")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(syncState == .synced ? Color.green.opacity(0.55) : syncState == .error ? Color.red.opacity(0.65) : Color.secondary.opacity(0.45))
                .frame(width: 20, height: 20).padding(.trailing, 12).padding(.bottom, 6)
                .accessibilityLabel(syncState == .synced ? "Sincronizado e online" : syncState == .error ? "Não sincronizado" : "Sincronização pendente")
                .accessibilityValue(syncState.rawValue).accessibilityIdentifier("task-sync-indicator").allowsHitTesting(false)
        }
        // A faixa da tela principal fica atrás desta folha; o Desfazer também precisa aparecer aqui.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let notice = store.undoNotice { NativeUndoBanner(store: store, notice: notice) }
        }
        .animation(.easeInOut(duration: 0.2), value: store.undoNotice?.id)
        .interactiveDismissDisabled(editable && (hasPendingChanges || task.id.isEmpty && !task.title.isEmpty) || saving || !newCheck.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .task {
            if task.id.isEmpty {
                if !store.isPreview { await store.refresh() }
                serverReady = store.canWrite
            } else if store.editorSyncEnabled { await reload() }
            loading = false
            if hasPendingChanges { scheduleAutosave() }
            if store.paymentTaskID == task.id {
                store.paymentTaskID = nil
                if editable, let next = task.nextPendingCheck, task.usesManualPayment(next) { openPayment(next.id) }
            }
        }
        .onChange(of: task) { value in
            if !loading && !saved && editable && hasPendingChanges { scheduleAutosave() }
        }
        .onDisappear { autosave?.cancel() }
        .onChange(of: store.working) { busy in if !busy && hasPendingChanges { scheduleAutosave(after: 0.5) } }
        .onChange(of: store.needsSync) { needed in if !needed && hasPendingChanges { scheduleAutosave(after: 0.5) } }
        .onChange(of: reloading) { reading in if !reading && hasPendingChanges { scheduleAutosave(after: 0.5) } }
        .onChange(of: store.offline) { offline in if offline { connectionLost() } }
        .onChange(of: store.networkAvailable) { available in if !available { connectionLost() } }
        .onChange(of: store.syncedAt) { _ in
            guard !saving, !loading, !reloading else { return }
            guard !hasPendingChanges, newCheck.isEmpty else { return }
            if task.id.isEmpty { serverReady = store.serverReady; return }
            if let remote = store.snapshot.items.first(where: { $0.id == task.id }), !serverReady || remote != baseline {
                adoptServer(remote)
                syncFailed = false
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background { finishBeforeBackground() }
            else if phase == .active && !store.isPreview {
                Task { await transitionSave?.value; await retrySync() }
            }
        }
        .onChange(of: history) { open in if !open { Task { await reload() } } }
    }
    private func openPayment(_ id: String? = nil) {
        guard editable, !closing else { return }

        installmentSelection = NativeInstallmentSelection(checkID: id)
    }
    private func reopenCheck(_ id: String) {

        Task {
            guard await commit(closing: false) else { return }
            let itemID = task.id, revision = task.revision
            do {
                let details = try await store.api.get(JSONObject.self, action: "org_check_values", query: ["id": itemID, "checkId": id])
                guard details.record("item").integer("revision") == revision, task.revision == revision else {
                    throw NativeFailure("A tarefa mudou. Atualize antes de reabrir a subtarefa.")
                }
                let payment = details.record("payment")
                if !payment.text("id").isEmpty {
                    _ = try await store.mutate("org_history_undo", ["id": .string(payment.text("id")),
                        "revision": .number(Double(payment.integer("revision"))), "taskRevision": .number(Double(revision))])
                    await reload()
                } else {
                    let binding = checkBinding(id)
                    var fields = binding.wrappedValue
                    fields["done"] = .bool(false)
                    binding.wrappedValue = fields
                    await commit(closing: false)
                }
            } catch { store.report(error) }
        }
    }
    private func openReceipts(_ checkID: String = "") {
        guard !closing, !loading else { return }
        let point = noteCursor
        if !checkID.isEmpty {
            guard editable else { return }
            guard valid else { receiptIssue = "Preencha o título da tarefa e o nome da subtarefa antes de anexar."; return }
        }

        Task {
            if editable { guard await commit(closing: false) else { return } }
            guard !task.id.isEmpty else { return }
            if !checkID.isEmpty && !task.checks.contains(where: { $0.id == checkID }) {
                receiptIssue = "Esta subtarefa mudou. Atualize a tarefa e confira o destino."
                return
            }
            var target = NativeReceiptTarget(task: task, checkID: checkID)
            if task.isNote {
                let blocks = noteDocument
                let index = point.flatMap { blocks.indices.contains($0.index) && blocks[$0.index].object.isEmpty ? $0.index : nil } ?? blocks.count - 1
                let length = blocks[index].string.unicodeScalars.count
                target.noteCursor = NativeNoteCursor(index: index, offset: min(point?.index == index ? point?.offset ?? length : length, length))
            }
            receiptTarget = target
        }
    }
    private func previewReceipt(_ file: NativeRecord) {
        guard !loadingReceipt else { return }
        loadingReceipt = true
        Task {
            defer { loadingReceipt = false }
            do { receiptPreview = try await store.api.download(id: file.id, name: file.fields.text("name")) }
            catch { receiptIssue = error.localizedDescription }
        }
    }
    private var reminderLabel: String {
        task.fields["dateRemindersEnabled"] == .bool(false) ? "Avisos desativados" : "Avisos: \(max(60, task.fields.integer("overdueMinutes")) / 60) h"
    }
    // Style, grouping and details come from Configurações → Layout → Tarefa aberta.
    @ViewBuilder private var checklistSection: some View {
        let checks = task.checks
        let legacyValues = checks.contains(where: task.usesManualPayment)
        let receipts = Dictionary(grouping: attachments.filter { nativeCurrentReceipt($0, task: task) }) { $0.fields.text("checkId") }
        if isVaquinha && checks.count > 1 {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Buscar nas subtarefas", text: $checkSearch)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !checkSearch.isEmpty {
                        Button { checkSearch = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .accessibilityLabel("Limpar busca")
                    }
                }
            }.listRowSeparator(.hidden)
        }
        let needle = isVaquinha ? checkSearch.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let filtered = needle.isEmpty ? checks : checks.filter { "\($0.title) \($0.fields.text("note"))".localizedStandardContains(needle) }
        if !needle.isEmpty && filtered.isEmpty {
            Text("Nenhuma subtarefa encontrada.").foregroundStyle(.secondary).font(.footnote).listRowSeparator(.hidden)
        }
        NativeTaskChecklist(checks: filtered, money: legacyValues, receive: task.moneyMode == "receive", layout: detailLayout, taskID:task.id, frequency: task.fields.record("repeat").text("frequency"), collapsed: collapsedGroups, toggle: { id in
            withAnimation(.easeInOut(duration: 0.2)) { if collapsedGroups.contains(id) { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) } }
        }) { check, presentation in checkRow(check, presentation: presentation, receipts: receipts[check.id] ?? [], legacyValues: legacyValues) }
        if editable {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(nativeBlue).frame(width: 26)
                    TextField("Adicionar subtarefa", text: $newCheck).font(.body)
                        .focused($newCheckFocused).submitLabel(.next)
                        .onSubmit(registerCheck)
                    if !newCheck.isEmpty {
                        Button(action: registerCheck) { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                            .accessibilityLabel("Registrar subtarefa")
                    }
                }.padding(.horizontal, 10).frame(minHeight: 44)
                    .background(nativeBlue.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }.listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }
    private var editorTitle: String { task.isNote ? (task.id.isEmpty ? "Nova nota" : "Nota") : (task.id.isEmpty ? "Adicionar tarefa" : store.category(task)) }
    private var editorTitleMenu: some View {
        Menu { editorOptions } label: { NativeTitleMenuLabel(title: editorTitle, size: 17) }
            .accessibilityLabel(editorTitle).accessibilityHint(task.isNote ? "Abre as opções da nota." : "Abre as opções da tarefa.")
            .accessibilityIdentifier("task-options").disabled(loading || saving)
    }
    @ViewBuilder private var editorOptions: some View {
        if task.isNote {
            if !task.id.isEmpty {
                ShareLink(item: [task.title, task.fields.text("body")].joined(separator: "\n\n")) { Label("Compartilhar texto", systemImage: "square.and.arrow.up") }
                Button { task.fields["status"] = .string(task.status == "archived" ? "todo" : "archived"); save() } label: {
                    Label(task.status == "archived" ? "Desarquivar nota" : "Arquivar nota", systemImage: "archivebox")
                }.disabled(!editable)
                Button(role: .destructive) { trashTask() } label: { Label("Mover para a lixeira", systemImage: "trash") }.disabled(!editable)
            }
        } else {
        Button { Task { if editable { addCheck(); guard newCheck.isEmpty, await commit(closing:false) else { return } }; appearanceOptions = true } } label: { Label("Layout das subtarefas",systemImage:"slider.horizontal.3") }
        Button { exportChecklist(share: false) } label: { Label("Copiar lista de subtarefas", systemImage: "doc.on.doc") }
        Button { exportChecklist(share: true) } label: { Label("Compartilhar lista de subtarefas", systemImage: "square.and.arrow.up") }
        if editable, task.checks.count > 1 { Button { reordering = true } label: { Label("Reordenar subtarefas", systemImage: "arrow.up.arrow.down") } }
        Divider()
        Group {
            Button { detailsSheet = true } label: { Label("Mais opções da tarefa…", systemImage: "slider.horizontal.3") }.accessibilityIdentifier("task-more-options")
            Button { installmentGenerator = true } label: { Label("Gerar parcelas ou série", systemImage: "list.number") }.disabled(!editable || saving)
            if task.checks.contains(where: task.usesManualPayment) { Button { openPayment() } label: { Label("Pagar / antecipar parcelas", systemImage: "creditcard") }.disabled(saving || !store.canWrite) }
            if !task.id.isEmpty, task.fields["repeat"]?.object.text("frequency") == "monthly", task.isActive {
                Button { pauseMenu = true } label: { Label(task.paused ? "Retomar cobrança" : "Pausar cobrança", systemImage: "pause.circle") }.disabled(!store.canWrite || hasPendingChanges || saving)
            }
            if !task.id.isEmpty {
                Button { showComments.toggle() } label: { Label("Comentários", systemImage: "text.bubble") }
                Button { if task.checks.isEmpty { Task { if await commit(closing: false) { await store.duplicate(task, withChecks: true) } } } else { duplicatePrompt = true } } label: { Label("Duplicar tarefa", systemImage: "plus.square.on.square") }.disabled(saving || !store.canWrite)
                ShareLink(item: ([task.title, task.fields.text("body")] + task.checks.map { ($0.done ? "☑ " : "☐ ") + $0.title }).joined(separator: "\n")) { Label("Compartilhar tarefa", systemImage: "square.and.arrow.up") }
                Button { task.fields["status"] = .string(task.status == "archived" ? "todo" : "archived"); save() } label: { Label(task.status == "archived" ? "Desarquivar tarefa" : "Arquivar tarefa", systemImage: "archivebox") }.disabled(!editable || saving)
                Button(role: .destructive) { trashTask() } label: { Label("Mover para a lixeira", systemImage: "trash") }.disabled(saving)
            }
        }.disabled(!editable || loading || closing)
        }
    }
    private func checkRow(_ check: NativeCheck, presentation: NativeCheckPresentation, receipts: [NativeRecord], legacyValues: Bool) -> some View {
        let id = check.id
        let canAttach = editable && !loading && !closing
        let recorded = (check.amount != nil || task.usesManualPayment(check)) && baseline.checks.contains { $0.id == id && $0.done }
        return VStack(alignment: .leading, spacing: 3) {
            NativeInlineCheckRow(fields: checkBinding(id), money: legacyValues, editable: canAttach, saving: closing,
                monthly: task.fields["repeat"]?.object.text("frequency") == "monthly" && !task.id.isEmpty, recurring: !["", "none"].contains(task.fields.record("repeat").text("frequency")), everyMonth: task.fields.record("repeat").text("frequency") == "monthly" && task.fields.record("repeat").integer("interval") <= 1, canTransfer: !task.id.isEmpty,
                presentation: presentation, payment: { openPayment(id) },
                values: { Task { if await commit(closing: false) { valuesRecord = NativeRecord(fields: ["id": .string(id)]) } } },
                pause: { months, resume in pause(months: months, resume: resume, checkID: id) }, transfer: { movingCheck = id },
                submit: registerCheck, reopen: recorded ? { reopenCheck(id) } : nil, note: {
                    if !editable { noteCheck = NativeRecord(fields:check.fields); return }
                    Task { addCheck(); guard newCheck.isEmpty, await commit(closing:false) else { return }; noteCheck = NativeRecord(fields:check.fields) }
                }, viewNote: { noteViewCheck = NativeRecord(fields:check.fields) }, hasNote:!store.subtaskNote(task.id,id).text("text").isEmpty, appearance:{
                    Task { if editable { addCheck(); guard newCheck.isEmpty,await commit(closing:false) else { return } }; appearanceCheck = NativeRecord(fields:check.fields) }
                }, viewReceipts: receipts.isEmpty ? nil : {
                if receipts.count == 1, let file = receipts.first { previewReceipt(file) }
                else { receiptTarget = NativeReceiptTarget(task: task, checkID: id, viewOnly: true) }
            }, receiptShortcut: canAttach, attach: { openReceipts(id) }, remove: { removeCheck(id) })
            if presentation.style != "compact" && (!receipts.isEmpty || presentation.style == "ledger" && canAttach) {
                HStack(spacing: 12) {
                    if let file = receipts.last {
                        Button { previewReceipt(file) } label: {
                            HStack(spacing: 6) {
                                NativeReceiptThumbnail(api: store.api, file: file, size: presentation.style == "cards" ? CGSize(width: 150, height: 106) : CGSize(width: 46, height: 46))
                                if receipts.count > 1 { Text("+\(receipts.count - 1)").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }.accessibilityLabel("Visualizar comprovante " + file.fields.text("name"))
                    }
                    if presentation.style == "ledger" && canAttach {
                        Button { openReceipts(id) } label: {
                            Label("Anexar", systemImage: "paperclip").font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                        }.disabled(saving).accessibilityLabel("Anexar comprovante")
                    }
                }.buttonStyle(.borderless).padding(.leading, 34).padding(.bottom, 4)
            }
        }
        .id(id)
        .overlay {
            if store.highlightedCheckID == id {
                RoundedRectangle(cornerRadius: 8).stroke(nativeBlue, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .background(NativeChecklistMarker(id: id, scroll: checklistScroll))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canAttach && !saving { Button(role: .destructive) { removeCheck(id) } label: { Label("Excluir", systemImage: "trash") } }
        }
    }
    private var reorderSheet: some View {
        NavigationStack {
            List { ForEach(task.checks) { check in Label(check.title, systemImage: check.done ? "checkmark.circle" : "circle") }.onMove { offsets, destination in var checks = task.checks; checks.move(fromOffsets: offsets, toOffset: destination); task.fields["checklist"] = .array(checks.map { .object($0.fields) }) } }
                .environment(\.editMode, .constant(.active)).navigationTitle("Reordenar subtarefas").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarLeading) {
                        Button("A → Z") { sortChecks(numeric: false) }
                        Button("1 → 9") { sortChecks(numeric: true) }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { Button("Pronto") { reordering = false } }
                }
        }.presentationDetents([.medium, .large])
    }
    private func sortChecks(numeric: Bool) {
        var checks = task.checks
        checks.sort { a, b in
            numeric ? a.title.localizedStandardCompare(b.title) == .orderedAscending
                    : a.title.localizedCompare(b.title) == .orderedAscending
        }
        task.fields["checklist"] = .array(checks.map { .object($0.fields) })
    }
    private func addCheck() {
        let value = newCheck.trimmingCharacters(in: .whitespacesAndNewlines); guard !value.isEmpty else { return }
        guard task.checks.count < 100 else { failure = "Limite de 100 subtarefas por tarefa."; return }
        var checks = task.checks.map { JSONValue.object($0.fields) }; checks.append(.object(["id": .string(newCheckID), "text": .string(String(value.prefix(300))), "done": .bool(false), "repeatMonthly": .bool(true)])); task.fields["checklist"] = .array(checks); newCheck = ""; newCheckID = UUID().uuidString
    }
    // Exclusão sem confirmação (tarefa e subtarefa), com Desfazer por alguns segundos.
    private func trashTask() {
        let id = task.id
        task.fields["status"] = .string("trashed")
        Task {
            guard await commit(closing: false, background: true) else { return }
            store.offerUndo("Tarefa movida para a lixeira.") { await store.restoreTask(id) }
            dismiss()
        }
    }
    private func removeCheck(_ id: String) {
        guard let index = task.checks.firstIndex(where: { $0.id == id }) else { return }
        let removed = task.checks[index].fields
        let itemID = task.id
        task.fields["checklist"] = .array(task.checks.filter { $0.id != id }.map { .object($0.fields) })
        store.offerUndo("Subtarefa excluída.", seconds: 5) {
            while saving { try? await Task.sleep(nanoseconds: 100_000_000) }
            // Só procura na lixeira quando o servidor já confirmou a exclusão.
            if !baseline.checks.contains(where: { $0.id == id }), await store.restoreCheck(itemID: task.id, checkID: id) { await reload(); return }
            guard itemID.isEmpty || task.id == itemID, !task.checks.contains(where: { $0.id == id }) else { return }
            var checks = task.checks.map { $0.fields }
            checks.insert(removed, at: min(index, checks.count))
            task.fields["checklist"] = .array(checks.map { .object($0) })
        }
    }
    private func registerCheck() {
        guard editable else { return }
        addCheck()
        Task { @MainActor in
            await Task.yield()
            newCheckFocused = true
        }
    }
    private func text(_ key: String, fallback: String = "") -> Binding<String> {
        Binding(get: { task.fields[key]?.string ?? fallback }, set: { task.fields[key] = .string($0) })
    }
    private func flag(_ key: String, defaultValue: Bool = false) -> Binding<Bool> {
        Binding(get: { task.fields[key]?.bool ?? defaultValue }, set: { task.fields[key] = .bool($0) })
    }
    private func checkBinding(_ id: String) -> Binding<JSONObject> {
        Binding(get: { task.checks.first { $0.id == id }?.fields ?? [:] }, set: { next in
            var updated = task
            updated.fields["checklist"] = .array(task.checks.map { .object($0.id == id ? next : $0.fields) })
            replaceTask(updated)
        })
    }
    private func replaceTask(_ updated: NativeTask) {
        let old = task.checks
        let next = updated.checks
        let before = old.map { NativeChecklistPosition($0) }
        let after = next.map { NativeChecklistPosition($0) }
        guard before != after else { task = updated; return }
        let matching = Set(before).intersection(after).map(\.id)
        let anchor = checklistScroll.capture(staying: Set(matching))
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { task = updated }
        checklistScroll.restore(anchor)
    }
    private func exportChecklist(share: Bool) {
        Task {
            guard !taskLocked else { return }
            if editable && (!newCheck.isEmpty || hasPendingChanges) {
                addCheck()

                guard newCheck.isEmpty, await commit(closing: false) else { return }
            }
            let report = (editable ? task : baseline).checklistReport
            if share { checklistShare = report }
            else { UIPasteboard.general.string = report; flash("Lista copiada") }
        }
    }
    private var valid: Bool {
        if task.isNote {
            return task.title.count <= 200 && task.fields.text("body").count <= 100_000
        }
        return !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !task.fields.flag("_nativeInvalidAmount") && !task.fields.flag("_nativeFinancingInvalid") &&
        !task.checks.contains { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.fields.flag("_nativeInvalidAmount") }
    }
    private func close() {
        guard !closing else { return }
        if !editable || !hasPendingChanges && newCheck.isEmpty { dismiss(); return }
        if task.isNote && task.id.isEmpty && !noteHasText { dismiss(); return }
        finishTextInput()
        addCheck()
        if task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            task.fields["title"] = .string(String((task.checks.first?.title ?? task.fields.text("body").components(separatedBy: .newlines).first ?? "").prefix(200)))
        }

        Task { if !(await commit(closing: true)) { discardConfirm = true } }
    }
    private func finishTextInput() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    private func save() { guard editable else { return }; finishTextInput(); addCheck(); Task { _ = await commit(closing: true) } }
    private func finishBeforeBackground() {
        autosave?.cancel(); autosave = nil
        guard !store.isPreview, transitionSave == nil else { return }

        guard editable else { serverReady = false; return }
        addCheck()
        if task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = task.checks.first {
            task.fields["title"] = .string(String(first.title.prefix(200)))
        }
        let background = UIApplication.shared.beginBackgroundTask(withName: "Salvar tarefa")
        transitionSave = Task {
            if hasPendingChanges {
                if saving {
                    while saving && !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
                }
                if hasPendingChanges { _ = await commit(closing: false, background: true) }
            }
           autosave?.cancel(); autosave = nil; syncFailed = true; serverReady = false
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            transitionSave = nil
        }
    }
    private func scheduleAutosave(after delay: Double = 2.0) {
        autosave?.cancel(); autosave = nil
        guard !saving, !loading, !saved, editable, hasPendingChanges, valid, store.editorSyncEnabled,
              !task.isNote || noteHasText else { return }
        autosave = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard !Task.isCancelled else { return }
            autosave = nil
            if store.working { scheduleAutosave(after: 0.5); return }
            // Do not attach an in-flight write to the cancellable debounce timer.
            Task { @MainActor in _ = await commit(closing: false, automatic: true) }
        }
    }
    @discardableResult private func commit(closing shouldClose: Bool, background: Bool = false, automatic: Bool = false) async -> Bool {
        autosave?.cancel(); autosave = nil
        if saving {
            if automatic { return false }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in saveWaiters.append(continuation) }
            return await commit(closing: shouldClose, background: background, automatic: automatic)
        }
        guard !reloading, editable || background && serverReady, store.canWrite else { return false }
        guard valid else { syncFailed = true; return false }
        if !hasPendingChanges && !task.id.isEmpty { if shouldClose { saved = true; dismiss() }; return true }
        let submitted = task
        saving = true; closing = shouldClose; syncNotice = nil
        defer {
            saving = false; closing = false
            let waiters = saveWaiters; saveWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            if !syncFailed && hasPendingChanges { scheduleAutosave(after: 0.6) }
        }
        do {
            let receipt = try await NativeTaskSync.save(submitted, base: baseline, write: { try await store.save($0, quiet: automatic || background) }, read: { try await latestTask(background: background) })
            if store.offline { await store.refresh() }
            let merge = NativeTaskAcknowledgement(current: task, submitted: submitted, canonical: receipt.canonical)
            baseline = receipt.canonical
            if merge.conflicts.isEmpty {
                acknowledged = merge.confirmedPresentation; replaceTask(merge.task); syncFailed = false
            } else {
                acknowledged = receipt.canonical; replaceTask(receipt.canonical); syncFailed = true
            }
            serverReady = !store.offline && !store.needsSync
            if shouldClose && !hasPendingChanges { saved = true; dismiss() }
            return !hasPendingChanges && !syncFailed
        } catch {
            syncFailed = true
            if (error as? NativeFailure)?.status == 499 { return false }
            let issue = error as? NativeTaskSaveIssue
            let reason = issue?.underlying ?? error
            if let remote = issue?.remote {
                await store.refresh()
                let current = store.snapshot.items.first(where: { $0.id == remote.id && $0.revision >= remote.revision }) ?? remote
                adoptServer(current); syncFailed = true
            } else {
                _ = store.noteConnectionFailure(reason)
                acknowledged = baseline; replaceTask(baseline); newCheck = ""; serverReady = false
            }
            return false
        }
    }
    private func latestTask(background: Bool = false) async throws -> NativeTask {
        let details: JSONObject
        if background { details = try await store.api.get(JSONObject.self, action: "org_item", query: ["id": task.id]) }
        else { details = try await store.taskDetails(task.id) }
        guard let item = details["item"], case .object(let fields) = item else { throw NativeFailure("Resposta de tarefa incompleta.") }
        return NativeTask(fields)
    }
    // Loading from the server is the normal state and shows nothing; only
    // problems stay on screen. Confirmations disappear after a moment.
    private func adoptServer(_ remote: NativeTask, status: String = "") {
        if remote != baseline { dismissEditingSheets() }
        autosave?.cancel(); autosave = nil
        baseline = remote; acknowledged = remote; replaceTask(remote); newCheck = ""
        serverReady = !store.offline && !store.needsSync && store.networkAvailable
        syncNotice = nil
        if status.isEmpty { saveStatus = "" } else { flash(status) }
    }
    private func flash(_ status: String) {
        saveStatus = status
        Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if saveStatus == status && !saving { saveStatus = "" } }
    }
    private func dismissEditingSheets() {
        installmentSelection = nil; installmentGenerator = false; remindersOptions = false; reordering = false; movingCheck = nil
    }
    private func connectionLost() {
        dismissEditingSheets(); duplicatePrompt = false; pauseMenu = false; failure = nil
        autosave?.cancel(); autosave = nil; syncFailed = true; serverReady = false
        guard !saving else { return }
        replaceTask(store.snapshot.items.first(where: { $0.id == task.id }) ?? baseline)
        baseline = task; acknowledged = task; newCheck = ""
        saveStatus = ""; syncNotice = nil
    }
    private func retrySync() async {
        guard !saving, !reloading else { return }
        if !store.isPreview { await store.recheckConnection() }
        guard store.canWrite else { connectionLost(); return }
        // An unsuccessful background save must not leave an open editor permanently disabled.
        // Reopen only confirmed server content; never replay an unconfirmed draft.
        let unconfirmed = !serverReady && (hasPendingChanges || !newCheck.isEmpty)
        if unconfirmed { acknowledged = baseline; replaceTask(baseline); newCheck = "" }
        guard !hasPendingChanges, newCheck.isEmpty else { return }

        if task.id.isEmpty { task = baseline; acknowledged = baseline; newCheck = ""; serverReady = true; syncNotice = nil; syncFailed = false }
        else { await reload() }
        if unconfirmed && serverReady {
            syncFailed = true
        }
    }
    private func applySuggestions(_ values: JSONObject) async {

        for (key, value) in values where key != "listId" { task.fields[key] = value }
        guard let category = values["listId"]?.string, category != task.categoryID else { return }
        if task.id.isEmpty { task.fields["listId"] = .string(category); return }
        guard await commit(closing: false) else { return }
        do { _ = try await store.mutate("org_move_item", ["id": .string(task.id), "revision": .number(Double(task.revision)), "listId": .string(category)]); await reload() }
        catch { failure = error.localizedDescription }
    }
    private func move(to categoryID: String) {
        guard categoryID != task.categoryID else { return }
        Task {
            guard await commit(closing: false) else { return }
            do { _ = try await store.mutate("org_move_item", ["id": .string(task.id), "revision": .number(Double(task.revision)), "listId": .string(categoryID)]); await reload() } catch { failure = error.localizedDescription }
        }
    }
    private func reload() async {
        guard !task.id.isEmpty, store.networkAvailable, !store.offline, store.editorSyncEnabled, !reloading, !hasPendingChanges, newCheck.isEmpty else { return }
        reloading = true
        defer { reloading = false }
        do {
            let details = try await store.retryRead { try await store.taskDetails(task.id) }
            guard let item = details["item"], case .object(let fields) = item else { throw NativeFailure("Resposta de tarefa incompleta.") }
            guard !Task.isCancelled, !hasPendingChanges, newCheck.isEmpty else { return }
            let current = NativeTask(fields)
            if !serverReady || current != baseline { adoptServer(current) }
            attachments = details.objects("attachments").map(NativeRecord.init)
            comments = details.objects("comments").map(NativeRecord.init)
            if let link = details["publicLink"], case .object(let fields) = link { publicLinkActive = true; publicLinkCreatedAt = fields.text("createdAt"); publicLinkToken = fields.text("token").isEmpty ? nil : fields.text("token") }
            else { publicLinkActive = false; publicLinkCreatedAt = nil; publicLinkToken = nil }
        } catch {
            guard !NativeRequestError.isCancellation(error) else { return }
            if store.noteConnectionFailure(error) { connectionLost() }
        }
    }
    private func pause(months: Int, resume: Bool, checkID: String = "") {
        Task {
            guard await commit(closing: false) else { return }
            do {
                _ = try await store.mutate("org_pause", ["id": .string(task.id), "revision": .number(Double(task.revision)), "months": .number(Double(months)), "resume": .bool(resume), "checkId": .string(checkID)])
                await reload()
            } catch { failure = error.localizedDescription }
        }
    }

    private var transferSheet: some View {
        NavigationStack {
            List {
                Text("A subtarefa será transferida com datas, pagamentos e comprovantes. Quem tem acesso ao destino poderá ver esses registros.").font(.footnote).foregroundStyle(.secondary)
                ForEach(store.snapshot.items.filter { $0.id != task.id && $0.isActive && store.canEdit($0) }) { target in
                    Button { transferTarget = target } label: { VStack(alignment: .leading, spacing: 4) { Text(target.title); Text(store.category(target)).font(.caption).foregroundStyle(.secondary) } }
                }
            }.navigationTitle("Transferir subtarefa").navigationBarTitleDisplayMode(.inline).toolbar { Button("Cancelar") { movingCheck = nil } }
                .confirmationDialog("Transferir para \(transferTarget?.title ?? "a tarefa")?", isPresented: Binding(get: { transferTarget != nil }, set: { if !$0 { transferTarget = nil } }), titleVisibility: .visible) {
                    Button("Transferir com os registros") {
                        guard let target = transferTarget, let checkID = movingCheck else { return }
                        Task {
                            guard await commit(closing: false) else { return }
                            do {
                                let latest = store.snapshot.items.first { $0.id == target.id } ?? target
                                _ = try await store.mutate("org_move_check", ["id": .string(task.id), "revision": .number(Double(task.revision)), "checkId": .string(checkID), "targetId": .string(latest.id), "targetRevision": .number(Double(latest.revision))])
                                movingCheck = nil; transferTarget = nil; await reload()
                            } catch { failure = error.localizedDescription }
                        }
                    }
                }
        }
    }

    private var commentsSection: some View {
        Section("Comentários") {
            ForEach(comments) { value in
                VStack(alignment: .leading, spacing: 5) {
                    Text(value.fields.text("name")).font(.caption.bold()).foregroundStyle(.secondary)
                    Text(value.fields.text("body"))
                }
            }
            if editable {
                TextField("Escrever comentário", text: $comment, axis: .vertical)
                Button("Enviar comentário") { Task {
                    do {
                        _ = try await store.mutate("org_comment", ["itemId": .string(task.id), "body": .string(comment)])
                        comment = ""; await reload()
                    } catch { failure = error.localizedDescription }
                } }.disabled(!store.canWrite || comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            }
        }
    }
}

// Link público de uma tarefa Vaquinha: quem abre o link marca, edita, adiciona e exclui
// subtarefas e informa valores só nessa tarefa, sem conta. Um link por vez (gerar outro encerra o anterior).
@MainActor
private struct NativePublicLinkSheet: View {
    @ObservedObject var store: NativeStore
    let taskID: String
    @State var active: Bool
    @State var createdAt: String?
    @State var token: String?
    let onChange: (Bool, String?, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var issue: String?
    @State private var link: URL?

    var body: some View {
        Form {
            if let link {
                Section {
                    Text(link.absoluteString).font(.footnote).textSelection(.enabled)
                    ShareLink(item: link) { Label("Compartilhar link", systemImage: "square.and.arrow.up") }
                    Button { UIPasteboard.general.string = link.absoluteString } label: { Label("Copiar link", systemImage: "doc.on.doc") }
                } footer: { Text("Envie este link para quem vai participar. Pode voltar aqui e copiar de novo quando quiser.") }
                Section {
                    Button(role: .destructive) { revoke() } label: { Label("Encerrar link", systemImage: "link.badge.minus") }.disabled(busy)
                }
            } else if active {
                Section {
                    if let createdAt, let date = NativeDate.parse(createdAt) { Text("Link ativo desde " + date.formatted(.dateTime.locale(Locale(identifier: "pt_BR")).day().month().year().hour().minute()) + ". Para ver o link de novo, encerre e gere outro.").foregroundStyle(.secondary) }
                    Button(role: .destructive) { revoke() } label: { Label("Encerrar link", systemImage: "link.badge.minus") }.disabled(busy)
                } footer: { Text("Quem tiver este link pode marcar, editar, adicionar e excluir subtarefas e informar valores só nesta tarefa.") }
            } else {
                Section {
                    Button { create() } label: { Label("Gerar link", systemImage: "link") }.disabled(busy)
                } footer: { Text("Gere um link para que outra pessoa marque, edite, adicione e exclua subtarefas e informe valores só nesta tarefa, sem precisar de conta.") }
            }
            if let issue { Text(issue).foregroundStyle(.red).font(.footnote) }
        }
        .navigationTitle("Link público").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        .onAppear { if let token { link = Self.buildLink(store: store, token: token) } }
    }
    private static func buildLink(store: NativeStore, token: String) -> URL? {
        let base = store.api.address.home.deletingLastPathComponent().appendingPathComponent("vaquinha.php")
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.queryItems = [URLQueryItem(name: "t", value: token)]
        return parts?.url
    }
    private func create() {
        Task {
            busy = true; issue = nil
            defer { busy = false }
            do {
                let result = try await store.mutate("org_public_link_create", ["id": .string(taskID)])
                let newToken = result.text("token")
                link = Self.buildLink(store: store, token: newToken)
                active = true; createdAt = result.text("createdAt"); token = newToken
                onChange(true, createdAt, token)
            } catch { issue = error.localizedDescription }
        }
    }
    private func revoke() {
        Task {
            busy = true; issue = nil
            defer { busy = false }
            do {
                _ = try await store.mutate("org_public_link_revoke", ["id": .string(taskID)])
                active = false; createdAt = nil; token = nil; link = nil
                onChange(false, nil, nil)
            } catch { issue = error.localizedDescription }
        }
    }
}
