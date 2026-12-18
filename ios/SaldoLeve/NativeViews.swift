import SwiftUI
import UIKit

var nativeBlue: Color {
    let colors = ["blue": "#1f6feb", "green": "#138568", "purple": "#7650c4", "rose": "#c03b6a", "amber": "#b4640b", "dark": "#3b7ef0"]
    return Color(nativeHex: colors[UserDefaults.standard.string(forKey: "nativeTheme") ?? "blue"] ?? "#1f6feb")
}

struct NativeRootView: View {
    @StateObject private var store = NativeStore.shared
    @ObservedObject private var quickActions = NativeQuickActions.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingURL: URL?
    @State private var wasInBackground = false
    @State private var whatsNew = false
    @State private var checkedRelease = ""
    @State private var visitedAccount: String?
    @State private var connectionAlert: UIAlertController?
    @State private var retryingConnection = false
    @State private var dismissedWithoutCache = false
    @AppStorage("nativeAppearance") private var appearance = "system"
    private var active: Bool { scenePhase == .active }
    private var visitAccount: String? {
        active && !store.locked && !store.starting && !store.isPreview && store.serverReady ? store.user?.id : nil
    }
    private var showConnectionAlert: Bool {
        active && store.openedTask == nil && !store.starting && !store.locked && store.connectionProblem && !store.offlineAccepted
            && !retryingConnection && !dismissedWithoutCache
    }
    var body: some View {
        Group {
            if store.locked {
                VStack(spacing: 22) {
                    Image(systemName: "lock.shield.fill").font(.system(size: 56)).foregroundStyle(nativeBlue)
                    Text("Suas tarefas, protegidas").font(.title2.bold())
                    Button("Desbloquear") { Task { await store.unlock() } }.buttonStyle(.borderedProminent)
                }
            } else if store.loading { ProgressView("Preparando suas tarefas…") }
            else if store.user == nil { NativeLoginView(store: store) }
            else {
                NativeAppShell(store: store)
                    .sheet(item: $store.openedTask) { task in NativeTaskEditor(store: store, original: task).presentationDetents(task.id.isEmpty ? [.medium, .large] : [.large]).presentationDragIndicator(.visible) }
            }
        }
        .tint(nativeBlue).preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil).environment(\.locale, Locale(identifier: "pt_BR")).privacySensitive()
        .animation(.easeInOut(duration: 0.2), value: store.undoNotice?.id)
        .sheet(isPresented: $whatsNew) { NavigationStack { NativeWhatsNewView(store: store) } }
        .task(id: releaseCheckKey) { await checkRelease() }
        .task(id: visitAccount) {
            guard let account = visitAccount, visitedAccount != account else { return }
            if await store.api.recordAccountVisit(), !Task.isCancelled { visitedAccount = account }
        }
        .task(id: showConnectionAlert) { await presentConnectionAlert() }
        .onChange(of: store.connectionProblem) { if !$0 { dismissedWithoutCache = false } }
        .overlay {
            // Hides the data in the app switcher. Brief inactive moments (Face ID,
            // Central de Controle, a banner) no longer cover the screen and blink.
            if scenePhase == .background || (scenePhase == .inactive && wasInBackground) {
                Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                    .overlay { Label("SaldoLeve", systemImage: "checkmark.circle.fill").font(.title.bold()).foregroundStyle(nativeBlue) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let notice = store.undoNotice { NativeUndoBanner(store: store, notice: notice) }
        }
        .task { if store.isPreview { store.loadPreview() } else { await store.ensureStarted() }; NativeQuickActions.refresh(); runQuickAction(); await NativeRemindersImport.shared.run(store) }
        .task(id: active) {
            guard active, !store.isPreview else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled else { return }
                if store.networkAvailable && !store.working && !store.locked && (store.user != nil || store.connectionProblem) {
                    await store.recheckConnection()
                    await NativeRemindersImport.shared.run(store)
                }
            }
        }
        .onOpenURL { url in
            guard url.scheme == "saldoleve", ["focus", "tasks"].contains(url.host ?? "") else { return }
            pendingURL = url; openWidgetDestination()
        }
        .onChange(of: store.starting) { _ in openWidgetDestination(); runQuickAction() }
        .onChange(of: store.refreshing) { _ in openWidgetDestination() }
        .onChange(of: store.locked) { _ in openWidgetDestination(); runQuickAction() }
        .onChange(of: store.user?.id) { id in
            if id == nil { visitedAccount = nil }
            openWidgetDestination()
        }
        .onChange(of: store.section) { section in if section != .tasks { store.relockTasks() } }
        .onChange(of: quickActions.pending) { _ in runQuickAction() }
        .onChange(of: scenePhase) { phase in
            if phase == .background { wasInBackground = true; visitedAccount = nil; store.relockTasks(); NativeBackgroundRefresh.schedule() }
            if phase != .active { store.persist() }
            if phase == .background && UserDefaults.standard.bool(forKey: "nativeBiometrics") { store.locked = store.user != nil }
            if phase == .active {
                let returning = wasInBackground
                wasInBackground = false
                openWidgetDestination()
                if returning && !store.isPreview {
                    Task {
                        await store.recheckConnection()
                        // "E aí Siri, me lembra…" lands in Lembretes; bring it in on return.
                        await NativeRemindersImport.shared.run(store)
                    }
                }
            }
        }
        .alert("SaldoLeve", isPresented: Binding(get: { store.message != nil && !store.connectionProblem }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }
    @MainActor private func presentConnectionAlert() async {
        guard showConnectionAlert else {
            connectionAlert?.dismiss(animated: true)
            connectionAlert = nil
            return
        }
        // A sheet or a keyboard may still be completing its transition.
        while !Task.isCancelled && showConnectionAlert {
            if let presenter = NativeWarningPresenter.activeController(), !(presenter is UIAlertController),
               !presenter.isBeingPresented, presenter.viewIfLoaded?.window != nil {
                let title = store.networkAvailable ? "Sem conexão" : "Sem internet"
                let message = store.canViewOffline
                    ? "Quer continuar offline, apenas para consultar os dados salvos?"
                    : "Conecte-se para carregar seus dados."
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                if store.canViewOffline {
                    alert.addAction(UIAlertAction(title: "Continuar offline", style: .default) { _ in
                        connectionAlert = nil
                        store.acceptOffline()
                    })
                } else {
                    alert.addAction(UIAlertAction(title: "Agora não", style: .cancel) { _ in
                        connectionAlert = nil
                        dismissedWithoutCache = true
                    })
                }
                alert.addAction(UIAlertAction(title: "Tentar novamente", style: .default) { _ in
                    connectionAlert = nil
                    retryingConnection = true
                    Task {
                        await store.recheckConnection()
                        retryingConnection = false
                    }
                })
                connectionAlert = alert
                presenter.present(alert, animated: true)
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
    private var releaseCheckKey: String {
        guard active, !store.starting, !store.needsSync, !store.locked, !store.isPreview,
              store.openedTask == nil, store.openedFinance == nil, !store.menuOpen, let user = store.user else { return "" }
        return user.id + ":" + NativeRelease.version
    }
    private func checkRelease() async {
        guard NativeRelease.announcementsEnabled else { return }
        let key = releaseCheckKey
        guard !key.isEmpty, key != checkedRelease else { return }
        do {
            let notes = try await store.api.get(JSONObject.self, action: "release_notes", query: ["platform":"ios", "version":NativeRelease.version])
            guard !Task.isCancelled, key == releaseCheckKey else { return }
            checkedRelease = key
            whatsNew = notes.flag("available") && !notes.flag("dismissed")
        } catch { /* Try again after a later confirmed connection; do not interrupt startup. */ }
    }
    private func runQuickAction() {
        guard let action = quickActions.pending, !store.starting, !store.locked else { return }
        quickActions.pending = nil
        let time: (Date) -> String = { $0.formatted(.dateTime.weekday(.wide).hour().minute().locale(Locale(identifier: "pt_BR"))) }
        switch action {
        case NativeQuickActions.pauseTwoHours, NativeQuickActions.pauseTomorrow:
            let until = action == NativeQuickActions.pauseTwoHours ? NativeAlertPause.forHours(2) : NativeAlertPause.untilTomorrow(NativeNotificationPreferences.read())
            store.reminders.pause(until: until)
            store.message = "Avisos suspensos até " + time(until) + ". Lembretes por local continuam ativos. Para retomar antes, segure o ícone do SaldoLeve ou use Configurações → Notificações."
        case NativeQuickActions.resume:
            store.reminders.pause(until: nil)
            store.message = "Avisos retomados."
        case NativeQuickActions.newTask:
            pendingURL = URL(string: "saldoleve://tasks?new=1"); openWidgetDestination()
        case NativeQuickActions.newExpense:
            guard !store.refreshing else { return }
            if store.finance.canWrite { store.section = .dashboard; store.menuOpen = false; store.openedFinance = .init(kind: "transaction") }
        default: break
        }
    }
    private func openWidgetDestination() {
        guard let url = pendingURL, active, !store.starting, !store.locked, store.user != nil else { return }
        store.section = .tasks
        store.openedFinance = nil; store.menuOpen = false
        // Legacy widgets also enter the task list, never the old focus modal.
        store.taskScopeRequest = "all"
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if items.contains(where: { $0.name == "new" }) {
            // Quick action "Nova tarefa": waits for the server before opening.
            guard !store.refreshing else { return }
            pendingURL = nil
            if store.canWrite, let category = store.editableCategories.first?.id { store.openedTask = NativeTask.draft(categoryID: category) }
            return
        }
        let id = items.first { $0.name == "id" }?.value
        guard let id else { pendingURL = nil; return }
        if let task = store.taskByID(id) {
            pendingURL = nil; store.openedTask = task
        } else if !store.needsSync && !store.refreshing {
            pendingURL = nil; store.message = "Esta tarefa não está disponível na sua conta."
        }
    }
}

struct NativeUndoBanner: View {
    @ObservedObject var store: NativeStore
    let notice: NativeUndoNotice
    var body: some View {
        TimelineView(.periodic(from: notice.startedAt, by: 1)) { context in
            let remaining = max(0, notice.seconds - Int(context.date.timeIntervalSince(notice.startedAt)))
            HStack(spacing: 10) {
                Text(notice.message).font(.system(size: 13)).lineLimit(2)
                Spacer(minLength: 8)
                Button { store.confirmUndo() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward"); Text("Desfazer")
                        Text("\(remaining)").font(.system(size: 11, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1).background(Color.white.opacity(0.22), in: Capsule())
                    }.font(.system(size: 13, weight: .bold))
                }.buttonStyle(.plain)
                Button { store.dismissUndo() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.65)).accessibilityLabel("Ignorar")
            }.foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color(red: 0.063, green: 0.125, blue: 0.231), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 14).padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct NativeLoginView: View {
    @ObservedObject var store: NativeStore
    @State private var login = ""
    @State private var password = ""
    @State private var confirmation = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 58)).foregroundStyle(nativeBlue)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(store.requiresPasswordChange ? "Crie sua senha" : "Seu dia,\nmais leve.").font(.system(size: 40, weight: .bold, design: .rounded))
                        Text(store.requiresPasswordChange ? "Sua conta exige uma nova senha antes de continuar." : "Tarefas, cobranças e comprovantes, sempre à mão.").foregroundStyle(.secondary)
                    }
                    VStack(spacing: 16) {
                        if !store.requiresPasswordChange {
                            TextField("Usuário do SaldoLeve", text: $login).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        SecureField(store.requiresPasswordChange ? "Nova senha" : "Senha", text: $password).textContentType(store.requiresPasswordChange ? .newPassword : .password)
                        if store.requiresPasswordChange { SecureField("Confirmar nova senha", text: $confirmation).textContentType(.newPassword) }
                    }.padding(20).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                    Button {
                        guard !store.requiresPasswordChange || confirmation == password else { store.message = "As senhas precisam ser iguais."; return }
                        Task {
                            let wasChanging = store.requiresPasswordChange
                            await store.login(name: login, password: password)
                            if store.user != nil || (!wasChanging && store.requiresPasswordChange) { password = ""; confirmation = "" }
                        }
                    } label: {
                        HStack { Spacer(); if store.working { ProgressView().tint(.white) } else { Text(store.requiresPasswordChange ? "Salvar senha" : "Entrar").bold() }; Spacer() }.padding(.vertical, 10)
                    }.buttonStyle(.borderedProminent).disabled(store.working || password.isEmpty || (!store.requiresPasswordChange && login.isEmpty))
                    Text("Use sua conta do sistema SaldoLeve hospedado na HostGator.").font(.footnote).foregroundStyle(.secondary)
                }.padding(28).padding(.top, 44)
            }.background(Color(uiColor: .systemGroupedBackground)).scrollDismissesKeyboard(.interactively)
        }
    }
}
