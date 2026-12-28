import SwiftUI
import LocalAuthentication
import UIKit
import Network
import WidgetKit

@MainActor
final class NativeStore: ObservableObject {
    @Published var user: NativeIdentity?
    @Published var snapshot = NativeSnapshot()
    @Published var valuesHidden = UserDefaults.standard.bool(forKey: "nativeValuesHidden") {
        didSet { UserDefaults.standard.set(valuesHidden, forKey: "nativeValuesHidden"); NativeDate.valuesHidden = valuesHidden }
    }
    private var confirmedSnapshot = NativeSnapshot()
    private var unlockedTasks: [String: String] = [:]
    private var taskAccessGeneration = UUID()
    private var protectionUpdate = UUID()
    @Published private(set) var taskIndex = NativeTaskIndex()
    @Published private(set) var networkAvailable = true
    private let pathMonitor = NWPathMonitor()
    // "loading" covers the screen only when there is no saved copy to show;
    // "starting" stays true until the first answer of the server.
    @Published var loading = true
    @Published private(set) var starting = true
    @Published var refreshing = false
    @Published var working = false
    @Published var offline = false
    @Published var needsSync = true
    @Published private(set) var connectionProblem = false
    @Published private(set) var offlineAccepted = false
    private var sessionRestored = false
    private var restoringSession = false
    private var organizerConfirmed = false
    enum SyncDomain { case finance, platform }
    private var failedDomains: Set<SyncDomain> = []
    @Published var requiresPasswordChange = false
    @Published var message: String?
    @Published var syncedAt: Date?
    @Published var openedTask: NativeTask?
    var paymentTaskID: String?
    @Published var locked = false
    let api: NativeAPI
    let reminders = NativeReminders()
    lazy var finance = NativeFinanceStore(parent: self)
    lazy var platform = NativePlatformStore(parent: self)
    @Published var section = NativeAppSection.tasks
    @Published var openedFinance: NativeFinanceRoute?
    @Published var expenseReminderIssue: String?
    @Published var layout = NativeLayoutPreferences.read() { didSet { layout.save() } }
    @Published var menuOpen = false
    @Published var taskDrawerRequested = false
    @Published var taskCategoryRequest: String?
    @Published var taskScopeRequest: String?
    @Published var highlightedCheckID: String?
    @Published var undoNotice: NativeUndoNotice?
    private var undoDismiss: Task<Void, Never>?
    private var previousUserID: String?
    var isPreview: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--ui-preview")
        #else
        return false
        #endif
    }
    #if DEBUG
    private var syncFixture: NativeTask?
    private var syncFixtureRejected = false
    @Published var syncFixtureWrites = 0
    #endif
    #if DEBUG
    func simulateServerUpdate() async {
        guard var remote = syncFixture else { return }
        remote.fields["title"] = .string("Atualização do computador")
        remote.fields["revision"] = .number(Double(remote.revision + 1))
        syncFixture = remote; await refresh()
    }
    #endif
    var editorSyncEnabled: Bool {
        #if DEBUG
        return !isPreview || syncFixture != nil
        #else
        return true
        #endif
    }
    func taskDetails(_ id: String) async throws -> JSONObject {
        #if DEBUG
        if let syncFixture { return ["item": .object(syncFixture.fields)] }
        if isPreview, let task = snapshot.items.first(where: { $0.id == id }) { return ["item": .object(task.fields)] }
        #endif
        let details = try await api.get(JSONObject.self, action: "org_item", query: ["id": id])
        guard !taskLocked(id) else { throw NativeFailure("Desbloqueie esta tarefa para ver o conteúdo.") }
        return details
    }

    func taskProtections(_ source: NativeSnapshot) -> JSONObject {
        var protections = source.preferences.record("taskProtection")
        // Keep an older confirmed cache private before the first server migration.
        let legacy = source.preferences.record("categoryProtection")
        guard !legacy.isEmpty else { return protections }
        for task in source.items where protections[task.id] == nil {
            if let inherited = legacy[task.categoryID] { protections[task.id] = inherited }
        }
        return protections
    }
    func taskProtection(_ id: String) -> JSONObject {
        let preferences = confirmedSnapshot.preferences
        if let entry = preferences.record("taskProtection")[id] { return entry.object }
        let legacy = preferences.record("categoryProtection")
        guard !legacy.isEmpty, let task = taskByID(id) else { return [:] }
        return legacy.record(task.categoryID)
    }
    var reminderSnapshot: NativeSnapshot {
        var source = confirmedSnapshot
        let protected = taskProtections(source)
        guard !protected.isEmpty else { return snapshot }
        source.items = source.items.map { task in
            guard protected[task.id] != nil else { return task }
            var generic = task
            generic.fields["title"] = .string("Tarefa protegida")
            generic.fields["checklist"] = .array(task.checks.map { check in
                var fields = check.fields
                fields["text"] = .string("Subtarefa protegida")
                return .object(fields)
            })
            return generic
        }
        return source
    }
    func taskLocked(_ id: String) -> Bool {
        let revision = taskProtection(id).text("revision")
        return !revision.isEmpty && unlockedTasks[id] != revision
    }
    func taskByID(_ id: String) -> NativeTask? { confirmedSnapshot.items.first { $0.id == id } ?? snapshot.items.first { $0.id == id } }
    func subtaskNote(_ taskID: String,_ checkID: String) -> JSONObject {
        let check = taskByID(taskID)?.checks.first { $0.id == checkID }
        return ["text":.string(check?.fields.text("note") ?? ""),"revision":.string(check?.fields.text("noteRevision") ?? "")]
    }
    func saveSubtaskNote(_ taskID: String,checkID: String,text: String,revision: String) async throws {
        guard canWrite, let userID = user?.id, !taskLocked(taskID) else { throw NativeFailure("Conecte-se e desbloqueie a tarefa antes de salvar.") }
        working = true; defer { working = false }
        let result = try await api.post(action:"org_subtask_note",body:["itemId":.string(taskID),"checkId":.string(checkID),"text":.string(text),"revision":.string(revision)])
        guard user?.id == userID else { throw NativeFailure("A conta mudou durante o salvamento.") }
        protectionUpdate = UUID()
        var source = confirmedSnapshot
        let canonical = NativeTask(result.record("item"))
        source.items = source.items.map { $0.id == taskID && $0.revision <= canonical.revision ? canonical : $0 }
        publishTasks(source); persist(); syncedAt = Date()
    }
    func publishTasks(_ source: NativeSnapshot) {
        confirmedSnapshot = source
        let visible = projectTasks(source)
        taskIndex = NativeTaskIndex(visible, userID: user?.id ?? "")
        snapshot = visible
    }
    private func projectTasks(_ source: NativeSnapshot) -> NativeSnapshot {
        let protections = taskProtections(source)
        unlockedTasks = unlockedTasks.filter { protections.record($0.key).text("revision") == $0.value }
        let hidden = Set(protections.keys.filter { unlockedTasks[$0] != protections.record($0).text("revision") })
        var visible = source
        if !hidden.isEmpty {
            visible.items = visible.items.map { hidden.contains($0.id) ? $0.protectedPreview : $0 }
            visible.activity.removeAll { hidden.contains($0.text("itemId")) }
        }
        return visible
    }
    func unlockTask(_ id: String, password: String? = nil) async throws {
        guard let userID = user?.id else { return }
        let protection = taskProtection(id)
        let revision = protection.text("revision")
        guard !revision.isEmpty else { return }
        let generation = taskAccessGeneration
        if let password {
            guard networkAvailable else { throw NativeFailure("Conecte-se para conferir a senha.") }
            _ = try await api.post(action: "org_task_protection", body: [
                "operation": .string("unlock"), "itemId": .string(id), "revision": .string(revision), "currentPassword": .string(password)
            ])
        } else {
            guard ["face", "face_password"].contains(protection.text("mode")) else { throw NativeFailure("Digite a senha para desbloquear.") }
            try await Self.authenticateTaskWithFaceID()
        }
        guard !Task.isCancelled, generation == taskAccessGeneration, user?.id == userID,
              taskProtection(id).text("revision") == revision, UIApplication.shared.applicationState != .background else { return }
        unlockedTasks[id] = revision
        publishTasks(confirmedSnapshot)
    }
    static func authenticateTaskWithFaceID() async throws {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil), context.biometryType == .faceID else {
            throw NativeFailure("Ative o Face ID nos Ajustes do iPhone para usar esta opção.")
        }
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Acessar a tarefa protegida") else {
            throw NativeFailure("Não foi possível confirmar o Face ID.")
        }
    }
    func saveTaskProtection(_ id: String, mode: String, revision: String, password: String, currentPassword: String) async throws {
        guard canWrite, let userID = user?.id else { throw NativeFailure("Atualize a conexão antes de alterar a proteção.") }
        working = true
        defer { working = false }
        let result = try await api.post(action: "org_task_protection", body: [
            "operation": .string("save"), "itemId": .string(id), "mode": .string(mode), "revision": .string(revision),
            "password": .string(password), "currentPassword": .string(currentPassword)
        ])
        guard userID == user?.id else { throw NativeFailure("A conta mudou durante o salvamento.") }
        protectionUpdate = UUID()
        taskAccessGeneration = UUID()
        var source = confirmedSnapshot
        var protections = source.preferences.record("taskProtection")
        protections[id] = mode == "none" ? nil : .object(result)
        source.preferences["taskProtection"] = .object(protections)
        unlockedTasks.removeValue(forKey: id)
        publishTasks(source)
        persist()
        WidgetCenter.shared.reloadAllTimelines()
        await refreshExpenseReminders()
    }
    func relockTasks(_ id: String? = nil) {
        taskAccessGeneration = UUID()
        if let id {
            guard unlockedTasks.removeValue(forKey: id) != nil else { return }
        } else {
            guard !unlockedTasks.isEmpty else { return }
            unlockedTasks.removeAll()
        }
        publishTasks(confirmedSnapshot)
    }
    func recoverTaskProtection(_ id: String, password: String, newPassword: String) async throws {
        guard canWrite, let userID = user?.id else { throw NativeFailure("Conecte-se para redefinir a proteção.") }
        working = true
        defer { working = false }
        let result = try await api.post(action: "org_task_protection", body: [
            "operation": .string("recover"), "itemId": .string(id), "revision": .string(taskProtection(id).text("revision")),
            "accountPassword": .string(password), "mode": .string("password"), "password": .string(newPassword)
        ])
        guard userID == user?.id else { throw NativeFailure("A conta mudou durante a recuperação.") }
        protectionUpdate = UUID()
        var source = confirmedSnapshot
        var protections = source.preferences.record("taskProtection")
        protections[id] = .object(result)
        unlockedTasks.removeValue(forKey: id)
        taskAccessGeneration = UUID()
        source.preferences["taskProtection"] = .object(protections)
        publishTasks(source); persist()
        WidgetCenter.shared.reloadAllTimelines()
    }

    init() {
        let configURL = Bundle.main.url(forResource: "config", withExtension: "json")!
        let config = (try? Data(contentsOf: configURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        let address = SiteAddress(config?["serverURL"] ?? "") ?? SiteAddress("https://tools.ilucas.com.br/SaldoLeveApp/sistema.php")!
        api = NativeAPI(address: address)
        previousUserID = UserDefaults.standard.string(forKey: "nativeUser-" + api.storageID)
        api.reviewWarnings = { warnings in await NativeWarningPresenter.confirm(warnings) }
        api.canSubmitChanges = { [weak self] in self?.serverReady == true }
        api.onWriteFailure = { [weak self] error in self?.noteConnectionFailure(error) }
        api.reviewDuplicate = { names in
            await NativeWarningPresenter.decide(title: "Possível cobrança duplicada",
                message: "Já existe algo parecido em nome, valor e vencimento:\n\n" + names + "\n\nConfira antes de continuar.", accept: "Salvar mesmo assim")
        }
        section = NativeAppSection(key: layout.startPage)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status != .unsatisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let reconnecting = !self.networkAvailable && available
                self.networkAvailable = available
                if !available && (self.user != nil || self.connectionProblem) { self.markOffline() }
                if reconnecting && !self.starting && !self.isPreview { await self.recheckConnection() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "SaldoLeve.connection"))
        reminders.onOpen = { [weak self] id, checkID in
            guard let self, user != nil else { return }
            if id.hasPrefix("birthday:") { openedFinance = .init(kind: "birthdays", fields: ["id": .string(String(id.dropFirst(9)))]); return }
            if id.hasPrefix("reminder:") { openedFinance = .init(kind: "generalReminders"); return }
            if id.hasPrefix("expense:") {
                section = .dashboard
                Task { await self.finance.refresh(); self.openedFinance = .init(kind: "detail", fields: ["id": .string(String(id.dropFirst(8)))]) }
                return
            }
            if let task = taskByID(id) { highlightedCheckID = checkID; openedTask = task }
        }
        NativeDate.valuesHidden = valuesHidden
    }
    // One store for the app and for Siri, so both share the session and the
    // data confirmed by the server.
    static let shared = NativeStore()
    private var startTask: Task<Void, Never>?
    private var notificationWriteGeneration = 0
    func ensureStarted() async {
        if startTask == nil { startTask = Task { await start() } }
        await startTask?.value
    }
    var serverReady: Bool { user != nil && networkAvailable && !offline && !needsSync }
    var canWrite: Bool { serverReady && !working }
    var canViewOffline: Bool { user != nil && (syncedAt != nil || confirmedSnapshot.configured) }
    func acceptOffline() { offlineAccepted = true }

    private func markOffline() {
        organizerConfirmed = false
        if !offline { offline = true }
        if !needsSync { needsSync = true }
        if !finance.needsSync { finance.needsSync = true }
        if !connectionProblem { message = nil; offlineAccepted = false; connectionProblem = true }
        if openedTask != nil { offlineAccepted = true }
    }

    private func clearConnectionProblem() {
        if connectionProblem { connectionProblem = false }
        if offlineAccepted { offlineAccepted = false }
    }

    func domainFailed(_ domain: SyncDomain) {
        markOffline()
        failedDomains.insert(domain)
    }

    func domainConfirmed(_ domain: SyncDomain) {
        guard failedDomains.remove(domain) != nil else { return }
        finishConnectionCheck()
    }

    private func finishConnectionCheck() {
        guard organizerConfirmed, failedDomains.isEmpty, networkAvailable else { return }
        offline = false; needsSync = false; clearConnectionProblem(); syncedAt = Date()
    }
    var editableCategories: [NativeCategory] { snapshot.lists.filter { $0.canEdit } }
    var defaultCategory: NativeCategory? { NativeCategory.preferred(editableCategories, userID: user?.id ?? "") }
    func canEdit(_ task: NativeTask) -> Bool { canWrite && !taskLocked(task.id) && taskIndex.categories[task.categoryID]?.canEdit == true }
    func category(_ task: NativeTask) -> String { taskIndex.categories[task.categoryID]?.name ?? "Categoria" }
    func start() async {
        let id = api.storageID
        if let saved = await Task.detached(priority: .userInitiated, operation: { NativeCache.read(id) }).value {
            user = saved.user; previousUserID = saved.user.id; publishTasks(saved.snapshot)
            syncedAt = saved.syncedAt; offline = true
            // Rewrite the legacy cache immediately, without local drafts.
            persist()
            locked = UserDefaults.standard.bool(forKey: "nativeBiometrics")
            // The last confirmed data appears at once (read-only) while the
            // server answers, instead of the "Preparando" screen.
            loading = false
        }
        defer { loading = false; starting = false }
        await restoreSession()
    }

    func recheckConnection() async {
        guard !starting, !working, !locked else { return }
        if sessionRestored && user != nil { await refresh() }
        else if connectionProblem { await restoreSession() }
        if organizerConfirmed && (failedDomains.contains(.finance) || section != .tasks) { await finance.refresh() }
    }

    private func restoreSession() async {
        guard !restoringSession else { return }
        guard networkAvailable else { markOffline(); return }
        restoringSession = true; defer { restoringSession = false }
        do {
            let session = try await retryRead { try await self.api.restore() }
            sessionRestored = true
            apply(session)
            if session.authenticated { await refresh() }
            else { offline = false; clearConnectionProblem() }
        } catch {
            guard !NativeRequestError.isCancellation(error) else { return }
            if let e = error as? NativeFailure, [401, 403, 428].contains(e.status) {
                user = nil; api.clearSession(); reminders.clear(disable: false)
                if let session = try? await api.restore() { sessionRestored = true; apply(session) }
                offline = false; clearConnectionProblem()
            } else {
                markOffline()
            }
        }
    }
    private func apply(_ session: NativeSession) {
        requiresPasswordChange = session.requiresPasswordChange
        if let next = session.user, next.id != previousUserID {
            failedDomains.removeAll(); organizerConfirmed = false
            taskAccessGeneration = UUID()
            unlockedTasks.removeAll(); publishTasks(NativeSnapshot()); syncedAt = nil
            finance.reset(); platform.reset()
            NativeCache.remove(api.storageID); reminders.clear()
        }
        user = session.authenticated ? session.user : nil
        if !session.authenticated { reminders.clear(disable: false) }
        if let user { previousUserID = user.id; UserDefaults.standard.set(user.id, forKey: "nativeUser-" + api.storageID) }
    }
    func login(name: String, password: String) async {
        guard !working else { return }
        working = true; defer { working = false }
        do {
            let session = try await api.login(user: name, password: password, changingPassword: requiresPasswordChange)
            sessionRestored = true
            apply(session)
            if session.authenticated { await refresh() }
            else { offline = false; clearConnectionProblem() }
        } catch {
            if let failure = error as? NativeFailure, failure.status == 419 { _ = try? await api.restore() }
            report(error)
        }
    }
    func changePassword(current: String, new: String, confirm: String) async throws {
        guard canWrite, let identity = user else { throw NativeFailure("Conecte-se ao servidor antes de trocar a senha.") }
        working = true; defer { working = false }
        _ = try await api.post(action: "change_password", body: ["current": .string(current), "new": .string(new), "confirm": .string(confirm)])
        do { let session = try await api.login(user: identity.login, password: new, changingPassword: false); apply(session); await refresh() }
        catch { api.clearSession(forgetDevice: true); user = nil; message = "Senha alterada. Entre novamente com a nova senha." }
    }
    func toggleValuesHidden() { valuesHidden.toggle() }
    func respondInvite(_ listId: String, accept: Bool) async {
        do {
            _ = try await mutate(accept ? "org_accept_invite" : "org_decline_invite", ["listId": .string(listId)])
            await refresh()
        } catch { report(error) }
    }
    func duplicate(_ source: NativeTask, withChecks: Bool = true) async {
        guard canEdit(source) else { return }
        do { openedTask = try await save(NativeTaskCopy.make(source, withChecks: withChecks)) }
        catch { if (error as? NativeFailure)?.status != 499 { report(error) } }
    }
    func refresh() async {
        #if DEBUG
        if let syncFixture {
            snapshot.items = snapshot.items.map { $0.id == syncFixture.id ? syncFixture : $0 }
            taskIndex = NativeTaskIndex(snapshot, userID: user?.id ?? "")
            offline = false; needsSync = false; clearConnectionProblem(); syncedAt = Date(); return
        }
        #endif
        guard let id = user?.id, !refreshing else { return }
        guard networkAvailable else { markOffline(); return }
        refreshing = true; defer { refreshing = false }
        let protectionAtStart = protectionUpdate
        let notificationAtStart = notificationWriteGeneration
        do {
            if !confirmedSnapshot.revisionToken.isEmpty && !offline && !needsSync && !working {
                let change = try await retryRead { try await self.api.get(JSONObject.self, action: "sync_status", query: ["domain": "organizer"]) }
                if change.text("revisionToken") == confirmedSnapshot.revisionToken && !offline && !needsSync {
                    await platform.refresh(); await refreshExpenseReminders(); await refreshGeneralReminders()
                    return
                }
            }
            let next = try await retryRead { try await self.api.get(NativeSnapshot.self, action: "org_bootstrap") }
            guard next.configured else { throw NativeFailure(next.message ?? "Atualize as tabelas de Tarefas na hospedagem.") }
            guard user?.id == id, protectionAtStart == protectionUpdate, notificationAtStart == notificationWriteGeneration else { return }
            UserDefaults.standard.set(next.preferences.text("theme"), forKey: "nativeTheme")
            if next != confirmedSnapshot {
                let visible = projectTasks(next)
                let accessAtStart = taskAccessGeneration
                let index = await Task.detached(priority: .userInitiated) { NativeTaskIndex(visible, userID: id) }.value
                guard user?.id == id, protectionAtStart == protectionUpdate, notificationAtStart == notificationWriteGeneration else { return }
                confirmedSnapshot = next
                taskIndex = accessAtStart == taskAccessGeneration ? index : NativeTaskIndex(projectTasks(next), userID: id)
                snapshot = projectTasks(next)
            }
            guard networkAvailable else { markOffline(); return }
            organizerConfirmed = true; finishConnectionCheck()
            persist()
            await refreshExpenseReminders(); await refreshGeneralReminders(); await platform.refresh()
        } catch {
            if NativeRequestError.isCancellation(error) { return }
            guard user?.id == id, notificationAtStart == notificationWriteGeneration else { return }
            if let e = error as? NativeFailure, [401, 428].contains(e.status) {
                user = nil; api.clearSession(); reminders.clear(disable: false)
                offline = false; needsSync = true; clearConnectionProblem()
            } else {
                markOffline()
            }
        }
    }
    // Right after the app returns from the background the first request often
    // fails with "connection lost"; one quick retry avoids a false offline state.
    func retryRead<T>(_ read: () async throws -> T) async throws -> T {
        do { return try await read() }
        catch {
            guard Self.isConnectionError(error), !NativeRequestError.isCancellation(error), networkAvailable else { throw error }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            return try await read()
        }
    }
    static func isConnectionError(_ error: Error) -> Bool {
        !NativeRequestError.isCancellation(error) && (error is URLError || (error as? NativeFailure).map { $0.status >= 500 } == true)
    }
    func refreshExpenseReminders() async {
        guard user != nil, !isPreview else { return }
        let userID = user?.id
        let generation = notificationWriteGeneration
        do {
            let response = try await api.get(JSONObject.self, action: "native_expense_reminders")
            guard user?.id == userID, generation == notificationWriteGeneration else { return }
            reminders.update(reminderSnapshot, expenseRecords: response.objects("items")); expenseReminderIssue = nil
        } catch {
            guard user?.id == userID, generation == notificationWriteGeneration else { return }
            // Missing push tables or an older backend must not take Tarefas
            // offline. Explicitly clear stale expense alarms after this failure.
            reminders.update(reminderSnapshot, expenseRecords: [])
            expenseReminderIssue = "Lembretes de despesas indisponíveis: " + error.localizedDescription
        }
    }
    func refreshGeneralReminders() async {
        guard user != nil, !isPreview else { return }
        let userID = user?.id
        do {
            let response = try await api.get(JSONObject.self, action: "native_general_reminders")
            guard userID == user?.id else { return }
            reminders.update(reminderSnapshot, generalRecords: response.objects("items"))
        } catch { if userID == user?.id { reminders.update(reminderSnapshot, generalRecords: []) } }
    }
    @discardableResult
    func mutate(_ action: String, _ body: JSONObject) async throws -> JSONObject {
        guard canWrite else { throw NativeFailure("Sem conexão com o servidor. Conecte-se e atualize antes de salvar.") }
        working = true; defer { working = false }
        do {
            let response = try await api.post(action: action, body: body)
            needsSync = true
            await refresh()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return response
        } catch {
            if NativeRequestError.isCancellation(error) { needsSync = true }
            if let e = error as? NativeFailure, [401, 419, 428].contains(e.status) {
                user = nil; api.clearSession(); reminders.clear(disable: false)
            }
            noteConnectionFailure(error)
            throw error
        }
    }
    @discardableResult
    func noteConnectionFailure(_ error: Error) -> Bool {
        guard !NativeRequestError.isCancellation(error) else { return false }
        if !networkAvailable || Self.isConnectionError(error) {
            markOffline()
            return true
        }
        return false
    }
    @discardableResult
    func save(_ task: NativeTask, quiet: Bool = false) async throws -> NativeTask {
        #if DEBUG
        if var latest = syncFixture {
            syncFixtureWrites += 1
            try await Task.sleep(nanoseconds: 150_000_000)
            if !syncFixtureRejected {
                syncFixtureRejected = true; latest.fields["revision"] = .number(Double(latest.revision + 1))
                latest.fields["body"] = .string("Atualização durante o salvamento")
                syncFixture = latest; throw NativeFailure("Conflict fixture", status: 409)
            }
            guard task.revision == latest.revision else { throw NativeFailure("Conflict fixture", status: 409) }
            var canonical = task; canonical.fields["revision"] = .number(Double(latest.revision + 1))
            syncFixture = canonical
            snapshot.items = snapshot.items.map { $0.id == task.id ? canonical : $0 }
            return canonical
        }
        #endif
        guard canWrite, let account = user?.id else { throw NativeFailure("Conecte-se antes de salvar.") }
        working = true; defer { working = false }
        do {
            let result = try await api.post(action: "org_save_item", body: task.fields, interactive: !quiet)
            protectionUpdate = UUID()
            let id = result.text("id").isEmpty ? task.id : result.text("id")
            let details = try await api.get(JSONObject.self, action: "org_item", query: ["id": id])
            guard user?.id == account, let fields = details["item"]?.object, fields.text("id") == id else { throw NativeFailure("Resposta de tarefa incompleta.") }
            var canonical = NativeTask(fields)
            var source = confirmedSnapshot
            if let index = source.items.firstIndex(where: { $0.id == id }) {
                if source.items[index].revision > canonical.revision { canonical = source.items[index] }
                else { source.items[index] = canonical }
            } else { source.items.append(canonical) }
            protectionUpdate = UUID()
            publishTasks(source); persist()
            reminders.update(reminderSnapshot)
            return canonical
        } catch {
            if let error = error as? NativeFailure, [401,419,428].contains(error.status) { user = nil; api.clearSession(); reminders.clear(disable: false) }
            noteConnectionFailure(error)
            throw error
        }
    }
    func complete(_ task: NativeTask) async {
        guard !task.isNote else { return }
        guard canEdit(task) else { openedTask = task; return }
        if !task.isDone, let next = task.nextPendingCheck, task.usesManualPayment(next) {
            paymentTaskID = task.id; openedTask = task; return
        }
        if task.isMoney && !task.isDone && task.checks.isEmpty && task.fields["amountCents"]?.number == nil {
            message = "Informe o valor da pendência antes de registrar o pagamento."; return
        }
        do { _ = try await mutate("org_complete_item", ["id": .string(task.id), "revision": .number(Double(task.revision))]) }
        catch { report(error) }
    }
    func toggle(_ check: NativeCheck, task: NativeTask) async {
        guard canEdit(task) else { openedTask = task; return }
        var fields = task.fields
        fields["checklist"] = .array(task.checks.map { value in
            var copy = value.fields
            if value.id == check.id { copy["done"] = .bool(!value.done) }
            return .object(copy)
        })
        do { _ = try await mutate("org_save_item", fields) }
        catch { report(error) }
    }
    func changeStatus(_ task: NativeTask, to status: String) async {
        do {
            if status == "restore" {
                _ = try await mutate("org_restore_item", ["id": .string(task.id), "revision": .number(Double(task.revision))])
            } else {
                var fields = task.fields; fields["status"] = .string(status)
                _ = try await mutate("org_save_item", fields)
            }
        } catch { report(error) }
    }
    // A exclusão (tarefa ou subtarefa) é imediata, sem confirmação; este aviso
    // dá uma janela para desfazer, com duração ajustável nas preferências.
    func offerUndo(_ message: String, seconds fixed: Int? = nil, undo: @escaping () async -> Void) {
        undoDismiss?.cancel()
        let configured = snapshot.preferences.integer("undoSeconds")
        let seconds = fixed ?? (configured > 0 ? max(3, min(30, configured)) : 10)
        undoNotice = NativeUndoNotice(message: message, seconds: seconds, undo: undo)
        undoDismiss = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.undoNotice = nil
        }
    }
    func dismissUndo() { undoDismiss?.cancel(); undoDismiss = nil; undoNotice = nil }
    func confirmUndo() {
        guard let notice = undoNotice else { return }
        undoDismiss?.cancel(); undoDismiss = nil; undoNotice = nil
        Task { await notice.undo() }
    }
    func restoreTask(_ id: String) async {
        guard let task = snapshot.items.first(where: { $0.id == id }) else { return }
        await changeStatus(task, to: "restore")
    }
    func restoreTasks(_ ids: [String]) async {
        for id in ids { await restoreTask(id) }
    }
    // A subtarefa pode já ter sido salva na lixeira do servidor (autossalvamento
    // enquanto a janela de desfazer estava aberta); procura lá primeiro. Se não
    // achar, o chamador reinsere a subtarefa só localmente.
    @discardableResult
    func restoreCheck(itemID: String, checkID: String) async -> Bool {
        guard !itemID.isEmpty else { return false }
        do {
            let data = try await api.get(JSONObject.self, action: "org_trash", query: ["offset": "0"])
            guard let entry = data.objects("entries").first(where: { $0.text("type") == "check" && $0.text("itemId") == itemID && $0.text("checkId") == checkID }) else { return false }
            _ = try await mutate("org_restore_check", ["id": .string(entry.text("id")), "itemId": .string(entry.text("itemId")), "revision": entry["revision"] ?? .number(0)])
            return true
        } catch { report(error); return false }
    }
    func postpone(_ task: NativeTask) async {
        var fields = task.fields
        if let pending = task.checks.filter({ !$0.done && !$0.paused }).min(by: { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }) {
            fields["checklist"] = .array(task.checks.map { check in
                var value = check.fields
                if check.id == pending.id {
                    value["remindAt"] = .string(NativeDate.iso(NativeDate.quarter(Calendar.current.date(byAdding: .day, value: 1, to: max(check.date ?? Date(), Date()))!)))
                }
                return .object(value)
            })
        } else {
            let date = NativeDate.parse(fields.text("dueAt")) ?? Date()
            fields["dueAt"] = .string(NativeDate.iso(NativeDate.quarter(Calendar.current.date(byAdding: .day, value: 1, to: max(date, Date()))!)))
        }
        do { _ = try await mutate("org_save_item", fields) }
        catch { report(error) }
    }
    func postponeNotification(_ target: NativeDatedNotification, to date: Date, source: String?) async throws {
        await ensureStarted()
        guard let userID = user?.id else { throw NativeFailure("Entre no SaldoLeve para adiar a cobrança.") }
        if !serverReady { await refresh() }
        guard serverReady else { throw NativeFailure("Sem conexão com o servidor. A cobrança mantém a data anterior.") }
        guard !working else { throw NativeFailure("O SaldoLeve está salvando outra alteração. Abra o app para conferir a cobrança.") }
        working = true
        defer { working = false }
        var body: JSONObject = ["scheduledAt": .string(NativeDate.iso(date))]
        if let source { body["sourceAt"] = .string(source) }
        let action: String
        switch target {
        case .task(let id, let checkID):
            action = "org_postpone_notification"
            body["id"] = .string(id)
            if let checkID { body["checkId"] = .string(checkID) }
        case .expense(let id, let reminderID):
            action = "push_postpone_expense_notification"
            body["id"] = .string(reminderID)
            body["expenseId"] = .string(id)
        }
        let saved = try await api.post(action: action, body: body)
        guard user?.id == userID else { return }
        notificationWriteGeneration += 1
        if case .task(let id, _) = target {
            let item = NativeTask(saved.record("item"))
            guard item.id == id else { throw NativeFailure("Confira a data da tarefa no SaldoLeve.") }
            var source = confirmedSnapshot
            if let index = source.items.firstIndex(where: { $0.id == id }) {
                if source.items[index].revision <= item.revision { source.items[index] = item }
            } else {
                source.items.append(item)
            }
            publishTasks(source)
            persist()
            await reminders.replacePostponed(target, snapshot: reminderSnapshot, expense: nil)
        } else {
            let reminder = saved.record("reminder")
            guard !reminder.isEmpty else { throw NativeFailure("Confira a data do lembrete no SaldoLeve.") }
            await reminders.replacePostponed(target, snapshot: reminderSnapshot, expense: reminder)
        }
    }
    func logout() async {
        guard !working else { return }
        working = true; defer { working = false }
        do { try await api.logout() }
        catch { report(error); return }
        NativeCache.remove(api.storageID)
        taskAccessGeneration = UUID()
        reminders.clear(); user = nil; previousUserID = nil; UserDefaults.standard.removeObject(forKey: "nativeUser-" + api.storageID); unlockedTasks.removeAll(); publishTasks(NativeSnapshot())
        finance.reset(); platform.reset(); openedFinance = nil; expenseReminderIssue = nil
        failedDomains.removeAll(); organizerConfirmed = false
        syncedAt = nil; offline = false; needsSync = true; clearConnectionProblem(); locked = false
    }
    func persist() {
        guard let user else { return }
        NativeCache.enqueue(NativeLocalData(user: user, snapshot: confirmedSnapshot, syncedAt: syncedAt), id: api.storageID)
    }
    func unlock() async {
        let context = LAContext()
        do {
            if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Acessar suas tarefas e comprovantes") {
                locked = false
                await recheckConnection()
            }
        } catch { message = "Não foi possível desbloquear o aplicativo." }
    }
    func report(_ error: Error) {
        if !NativeRequestError.isCancellation(error), !noteConnectionFailure(error) { message = error.localizedDescription }
    }
    func reorder(_ ordered: [NativeTask]) async throws {
        // Revision checks still run for every item. Stop on a conflict so later
        // tasks are never silently reordered against stale data.
        for (index, task) in ordered.enumerated() {
            guard canEdit(task) else { throw NativeFailure("Sem permissão para reordenar esta tarefa.") }
            var copy = snapshot.items.first(where: { $0.id == task.id }) ?? task
            copy.fields["sortOrder"] = .number(Double(index * 10))
            _ = try await save(copy)
        }
    }
}

extension NativeStore {
    func loadPreview() {
        #if DEBUG
        layout = NativeLayoutPreferences(); section = .tasks
        let first = NativeCategory(["id": .string("1"), "name": .string("Pessoal"), "color": .string("#1f6feb"), "folder": .string(""), "ownerId": .string("preview"), "archived": .bool(false), "canEdit": .bool(true), "members": .array([])])
        let second = NativeCategory(["id": .string("2"), "name": .string("Trabalho"), "color": .string("#159a68"), "folder": .string("Projetos"), "ownerId": .string("preview"), "archived": .bool(false), "canEdit": .bool(true), "members": .array([])])
        var data = NativeSnapshot(); data.configured = true; data.lists = [first, second]
        let today = Calendar.current.startOfDay(for: Date())
        func date(_ days: Int, hour: Int = 0) -> String { NativeDate.iso(Calendar.current.date(byAdding: .hour, value: hour, to: Calendar.current.date(byAdding: .day, value: days, to: today)!)!) }
        func task(_ id: String, _ title: String, _ days: Int?, category: String = "1", body: String = "", pinned: Bool = false) -> NativeTask {
            var task = NativeTask.draft(categoryID: category)
            task.fields.merge(["id": .string(id), "title": .string(title), "body": .string(body), "revision": .number(1), "sortOrder": .number(Double(Int(id) ?? 0)), "pinned": .bool(pinned), "tags": .array([]), "createdAt": .string(date(0))]) { _, new in new }
            if let days { task.fields["dueAt"] = .string(date(days)) }; return task
        }
        var project = task("1", "Organizar a semana", 0, body: "Separar o que importa e deixar espaço para os imprevistos.", pinned: true)
        project.fields["tags"] = .array([.string("planejamento")])
        project.fields["checklist"] = .array([
            .object(["id": .string("c1"), "text": .string("Revisar os compromissos"), "done": .bool(true), "repeatMonthly": .bool(true)]),
            .object(["id": .string("c2"), "text": .string("Confirmar a consulta e separar os documentos"), "done": .bool(false), "remindAt": .string(date(0, hour: 14)), "repeatMonthly": .bool(true)]),
            .object(["id": .string("c3"), "text": .string("Planejar as próximas entregas"), "done": .bool(false), "remindAt": .string(date(1, hour: 9)), "repeatMonthly": .bool(true)])
        ])
        var bill = task("3", "Mensalidades da casa", 0)
        bill.fields["moneyMode"] = .string("pay"); bill.fields["amountCents"] = .number(34990); bill.fields["repeat"] = .object(["frequency": .string("monthly"), "interval": .number(1)])
        var done = task("9", "Enviar os documentos", 0, category: "2"); done.fields["status"] = .string("done")
        data.items = [project, task("2", "Renovar o seguro", -1), bill, task("4", "Revisar proposta do projeto", 0, category: "2", body: "Conferir os últimos ajustes antes da reunião."), task("5", "Buscar encomenda", 1), task("6", "Preparar apresentação", 3, category: "2"), task("7", "Ideias para a próxima viagem", nil), done]
        if ProcessInfo.processInfo.arguments.contains("--preview-payments") {
            var loan = task("8", "Financiamento do carro", nil)
            loan.fields["moneyMode"] = .string("pay")
            loan.fields["checklist"] = .array([1, 59, 60].map { number in .object(["id": .string("parcela" + String(number)), "text": .string("Parcela \(number)/60"), "done": .bool(false), "amountCents": .number(100000), "repeatMonthly": .bool(false), "remindAt": .string(date(number))]) })
            data.items.append(loan)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.openedTask = loan }
        }
        data.preferences = ["theme": .string("blue"), "filters": .array([])]
        if ProcessInfo.processInfo.arguments.contains("--preview-sync") || ProcessInfo.processInfo.arguments.contains("--preview-sync-overlap") || ProcessInfo.processInfo.arguments.contains("--preview-server-save") || ProcessInfo.processInfo.arguments.contains("--preview-sync-live") {
            // Old local content is intentionally ignored; the server is authoritative.
            var latest = project; latest.fields["revision"] = .number(2); latest.fields["body"] = .string("Nota editada na web")
            if ProcessInfo.processInfo.arguments.contains("--preview-sync-overlap") { latest.fields["title"] = .string("Título editado na web") }
            syncFixtureRejected = ProcessInfo.processInfo.arguments.contains("--preview-server-save") || ProcessInfo.processInfo.arguments.contains("--preview-sync-live")
            syncFixture = latest; data.items = data.items.map { $0.id == project.id ? latest : $0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.openedTask = latest }
        }
        data.activity = [["id": .string("1"), "action": .string("completed"), "at": .string(date(0))]]
        data.users = [["id": .string("preview"), "name": .string("Lucas")]]
        if ProcessInfo.processInfo.arguments.contains("--ui-stress") {
            for number in 10...5000 {
                let category = number % 2 == 0 ? "1" : "2"
                let extra = task(String(number), "Tarefa de teste \(number)", number % 42, category: category)
                data.items.append(extra)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-columns4") { layout.cardColumns = 4 }
        user = NativeIdentity(id: "preview", name: "Lucas", login: "preview")
        taskIndex = NativeTaskIndex(data, userID: "preview"); snapshot = data; loading = false; starting = false; offline = false; needsSync = false; locked = false; syncedAt = Date()
        if ProcessInfo.processInfo.arguments.contains("--preview-current-offline") {
            var current = project; current.fields["title"] = .string("Versão atual no iPhone"); current.fields["revision"] = .number(2)
            markOffline()
            snapshot.items = snapshot.items.map { $0.id == project.id ? current : $0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.openedTask = project }
        }
        UserDefaults.standard.set("light", forKey: "nativeAppearance")
        if ProcessInfo.processInfo.arguments.contains("--preview-editor") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.openedTask = project } }
        #endif
    }
}
