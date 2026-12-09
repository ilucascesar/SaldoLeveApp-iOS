import SwiftUI

@MainActor
struct NativeTaskGate: View {
    @ObservedObject var store: NativeStore
    let taskID: String
    @State private var password = ""
    @State private var busy = false
    @State private var issue: String?
    @State private var recovery = false
    @State private var showPassword = false
    private var protection: JSONObject { store.taskProtection(taskID) }
    private var isNote: Bool { store.taskByID(taskID)?.isNote == true }
    private var usesFaceID: Bool { ["face", "face_password"].contains(protection.text("mode")) }
    private var needsPassword: Bool { isNote && protection.text("mode") == "face" }
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: usesFaceID ? "faceid" : "lock.shield").font(.largeTitle).foregroundStyle(nativeBlue).accessibilityHidden(true)
                Text(store.taskByID(taskID)?.title ?? (isNote ? "Nota protegida" : "Tarefa protegida")).font(.title3.bold())
                Text(needsPassword && store.canWrite ? "Crie uma senha para abrir esta nota no computador e continuar usando o Face ID no iPhone." : "Desbloqueie para ver o conteúdo.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if needsPassword && store.canWrite {
                    Button("Criar senha da nota") { recovery = true }.buttonStyle(.borderedProminent).disabled(busy)
                } else if usesFaceID {
                    Button("Desbloquear com Face ID") { Task { await unlock(withPassword: false) } }
                        .buttonStyle(.borderedProminent).disabled(busy)
                    if protection.text("mode") == "face_password" && !showPassword {
                        Button("Usar senha da nota") { showPassword = true }.disabled(busy)
                    }
                }
                if !usesFaceID || showPassword {
                    SecureField(isNote ? "Senha desta nota" : "Senha desta tarefa", text: $password)
                        .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder).submitLabel(.go).onSubmit { Task { await unlock(withPassword: true) } }
                    Button("Desbloquear") { Task { await unlock(withPassword: true) } }
                        .buttonStyle(.borderedProminent).disabled(busy || password.isEmpty)
                }
                if busy { ProgressView() }
                if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                if !needsPassword {
                    Button("Esqueci a senha / redefinir proteção") { recovery = true }.font(.footnote).disabled(busy || !store.canWrite)
                }
            }.frame(maxWidth: 340).padding(24).frame(maxWidth: .infinity)
        }
        .task(id: protection.text("revision")) { if usesFaceID && !needsPassword { await unlock(withPassword: false) } }
        .sheet(isPresented: $recovery) { NavigationStack { NativeTaskPasswordRecovery(store: store, taskID: taskID) } }
    }
    private func unlock(withPassword: Bool) async {
        guard !busy, !withPassword || !password.isEmpty else { return }
        busy = true; issue = nil
        defer { busy = false; password = "" }
        do { try await store.unlockTask(taskID, password: withPassword ? password : nil) }
        catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}

@MainActor
struct NativeTaskPasswordRecovery: View {
    @ObservedObject var store: NativeStore
    let taskID: String
    @Environment(\.dismiss) private var dismiss
    @State private var accountPassword = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var issue: String?
    private var isNote: Bool { store.taskByID(taskID)?.isNote == true }
    private var creatingPassword: Bool { isNote && store.taskProtection(taskID).text("mode") == "face" }
    private var actionTitle: String { creatingPassword ? "Criar senha da nota" : "Redefinir senha" }
    var body: some View {
        Form {
            Section {
                SecureField("Senha da conta SaldoLeve", text: $accountPassword).textContentType(.password)
            } footer: { Text("Confirme a senha usada para entrar no SaldoLeve. O conteúdo será preservado.") }
            Section(isNote ? "Nova senha desta nota" : "Nova senha desta tarefa") {
                SecureField("Nova senha escrita", text: $password).textContentType(.newPassword)
                SecureField("Repita a nova senha", text: $confirmation).textContentType(.newPassword)
            }
            Text("Use pelo menos 6 caracteres, incluindo uma letra ou um símbolo.").font(.footnote).foregroundStyle(.secondary)
            if let issue { Text(issue).foregroundStyle(.red) }
            Button(busy ? "Salvando…" : actionTitle) { Task { await recover() } }
                .disabled(!store.canWrite || busy || accountPassword.isEmpty || password.isEmpty || password != confirmation)
        }.textInputAutocapitalization(.never).autocorrectionDisabled()
        .navigationTitle(actionTitle).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
    }
    private func recover() async {
        busy = true; issue = nil
        defer { busy = false; accountPassword = "" }
        do {
            try await store.recoverTaskProtection(taskID, password: accountPassword, newPassword: password)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

@MainActor
struct NativeTaskPrivacyEditor: View {
    @ObservedObject var store: NativeStore
    let task: NativeTask
    @Environment(\.dismiss) private var dismiss
    @State private var original: JSONObject = [:]
    @State private var mode = "password"
    @State private var password = ""
    @State private var confirmation = ""
    @State private var currentPassword = ""
    @State private var busy = false
    @State private var issue: String?
    @State private var recovery = false
    private var previousMode: String { original["mode"]?.string ?? "none" }
    private var needsPassword: Bool { ["password", "face_password"].contains(mode) }
    private var hasPassword: Bool { ["password", "face_password"].contains(previousMode) }
    private var legacyNote: Bool { task.isNote && previousMode == "face" }
    private var canSave: Bool {
        store.canWrite && !busy && !legacyNote && (mode != previousMode || needsPassword && !password.isEmpty)
            && (!hasPassword || !currentPassword.isEmpty)
            && (!needsPassword || !password.isEmpty && password == confirmation)
    }
    var body: some View {
        Form {
            Section { Text(task.title).font(.headline) } footer: { Text("O título continua visível na lista. Desbloqueie para ver o conteúdo.") }
            if legacyNote {
                Button("Criar senha da nota") { recovery = true }.disabled(!store.canWrite || busy)
            } else {
                Picker("Desbloquear com", selection: $mode) {
                    Text("Sem proteção").tag("none")
                    Text("Senha escrita").tag("password")
                    if task.isNote { Text("Face ID e senha escrita").tag("face_password") }
                    else { Text("Face ID").tag("face") }
                }
                if hasPassword {
                    SecureField(task.isNote ? "Senha atual desta nota" : "Senha atual desta tarefa", text: $currentPassword).textContentType(.password)
                }
                if needsPassword {
                    Section {
                        SecureField("Nova senha escrita", text: $password).textContentType(.newPassword)
                        SecureField("Repita a nova senha", text: $confirmation).textContentType(.newPassword)
                    } footer: { Text(mode == "face_password" ? "Use o Face ID no iPhone e esta senha no computador. A senha deve ter pelo menos 6 caracteres, incluindo uma letra ou símbolo." : "Use pelo menos 6 caracteres, incluindo uma letra ou símbolo.") }
                }
                if mode == "face" { Text("Usa somente o Face ID deste iPhone.").font(.footnote).foregroundStyle(.secondary) }
                if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
                Button(busy ? "Salvando…" : "Salvar proteção") { Task { await save() } }.disabled(!canSave)
                if !original.isEmpty { Button("Esqueci a senha / redefinir proteção") { recovery = true }.disabled(busy) }
            }
        }.textInputAutocapitalization(.never).autocorrectionDisabled()
        .navigationTitle(task.isNote ? "Proteção da nota" : "Proteção da tarefa").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
        .onAppear { reloadProtection() }
        .sheet(isPresented: $recovery, onDismiss: { reloadProtection() }) { NavigationStack { NativeTaskPasswordRecovery(store: store, taskID: task.id) } }
    }
    private func reloadProtection() {
        original = store.taskProtection(task.id)
        mode = original.isEmpty ? "password" : previousMode
        password = ""; confirmation = ""; currentPassword = ""
    }
    private func save() async {
        guard canSave else { return }
        busy = true; issue = nil
        defer { busy = false }
        do {
            if mode == "face" || previousMode == "face" || mode == "face_password" && previousMode != "face_password" {
                try await NativeStore.authenticateTaskWithFaceID()
            }
            try await store.saveTaskProtection(task.id, mode: mode, revision: original.text("revision"), password: needsPassword ? password : "", currentPassword: currentPassword)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
