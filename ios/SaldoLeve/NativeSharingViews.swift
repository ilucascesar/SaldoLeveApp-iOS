import SwiftUI

struct NativeSharingLoginField: View {
    let api: NativeAPI
    let add: (JSONObject) -> Void
    @State private var login = ""
    @State private var working = false
    @State private var issue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Digite o usuário completo", text: $login).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { lookup() }
                Button(working ? "Buscando…" : "Adicionar") { lookup() }.disabled(working || login.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.red) }
        }
    }
    private func lookup() {
        guard !working else { return }; working = true; issue = nil
        Task {
            defer { working = false }
            do {
                let user = try await api.post(action: "sharing_lookup", body: ["login": .string(login.trimmingCharacters(in: .whitespacesAndNewlines))])
                add(user); login = ""
            } catch { issue = error.localizedDescription }
        }
    }
}

struct NativeExpenseInvitations: View {
    @ObservedObject var finance: NativeFinanceStore
    @State private var issue: String?
    var body: some View {
        ForEach(finance.snapshot.fields.objects("expenseInvites").map(NativeRecord.init)) { invite in
            VStack(alignment: .leading, spacing: 10) {
                Text(invite.fields.text("name")).font(.headline)
                Text(invite.fields.text("from") + " convidou você · sua parte: " + invite.fields.decimal("percent").formatted() + "%").font(.subheadline)
                Text("Os valores só entram na sua conta depois de aceitar.").font(.caption).foregroundStyle(.secondary)
                HStack { Button("Recusar") { respond(invite, accept: false) }; Spacer(); Button("Aceitar") { respond(invite, accept: true) }.buttonStyle(.borderedProminent) }.disabled(!finance.canWrite)
            }.padding(16).background(nativePaper, in: RoundedRectangle(cornerRadius: 16))
        }
        if let issue { Text(issue).font(.caption).foregroundStyle(.red) }
    }
    private func respond(_ invite: NativeRecord, accept: Bool) {
        issue = nil
        Task { do { _ = try await finance.save("respond_expense_invite", ["id": .string(invite.id), "version": invite.fields["version"] ?? .string(""), "accept": .bool(accept)]) } catch { issue = error.localizedDescription } }
    }
}
