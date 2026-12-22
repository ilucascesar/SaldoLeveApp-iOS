import SwiftUI
import WebKit
import UniformTypeIdentifiers

@MainActor
struct NativeTaskFinancing: View {
    @ObservedObject var store: NativeStore
    @Binding var task: NativeTask
    let editable: Bool
    @State private var rate = ""
    @State private var amount = ""
    @State private var firstDue = NativeFinancingModel.today()
    @State private var count = ""
    @State private var paid = ""
    @State private var paymentDate = NativeFinancingModel.today()
    @State private var selected = Set<Int>()
    @State private var showPaid = false
    @State private var expanded = false
    @State private var importing = false
    @State private var picking = false
    @State private var issue: String?
    @State private var reader: NativeFinancingReader?
    private enum Field: Hashable { case rate, amount, count, paid }
    @FocusState private var focusedField: Field?
    @State private var appliedForm: [String] = []
    @State private var displayedModel: JSONObject = [:]
    private var formSnapshot: [String] { [rate, amount, NativeFinancingModel.day(firstDue), count, paid] }
    private var model: JSONObject { task.fields.record("financing") }
    private var rows: [JSONObject] { model.objects("installments") }
    private var payment: String { NativeFinancingModel.day(paymentDate) }
    private var totals: (original: Int, discount: Int, payable: Int) {
        var original = 0, discount = 0, payable = 0
        for row in rows where selected.contains(row.integer("number")) {
            if let quote = NativeFinancingModel.quote(row, on: payment, rate: model.decimal("annualRatePercent")) { original += row.integer("amountCents"); discount += quote.discount; payable += quote.payable }
        }
        return (original, discount, payable)
    }
    var body: some View {
        Section("Financiamento") {
            DisclosureGroup("Dados do financiamento", isExpanded: $expanded) {
                Button(importing ? "Lendo o PDF…" : "Importar descritivo (PDF)") { picking = true }.disabled(!editable || importing)
                TextField("Juros ao ano (%)", text: $rate).keyboardType(.decimalPad).focused($focusedField, equals: .rate).disabled(!editable || importing)
                TextField("Valor original da parcela", text: $amount).keyboardType(.decimalPad).focused($focusedField, equals: .amount).disabled(!editable || importing)
                DatePicker("Primeiro vencimento", selection: $firstDue, displayedComponents: .date).disabled(!editable || importing)
                TextField("Total de parcelas", text: $count).keyboardType(.numberPad).focused($focusedField, equals: .count).disabled(!editable || importing)
                TextField("Já pagas (ex.: 1-6, 55-60)", text: $paid).focused($focusedField, equals: .paid).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!editable || importing)
                Text("Juros anuais prefixados, em dias corridos e base de 360 dias. O PDF é lido neste iPhone.").font(.caption).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
            if !rows.isEmpty {
                DatePicker("Dia do pagamento", selection: $paymentDate, displayedComponents: .date)
                quoteSummary
                Toggle("Mostrar pagas", isOn: $showPaid)
                ForEach(rows.filter { showPaid || !$0.flag("paid") }.map { NativeRecord(fields: $0.merging(["id": .string(String($0.integer("number")))]) { _, new in new }) }) { entry in
                    let row = entry.fields, number = row.integer("number")
                    let quote = NativeFinancingModel.quote(row, on: payment, rate: model.decimal("annualRatePercent"))
                    VStack(alignment: .trailing, spacing: 2) {
                    Button { if selected.contains(number) { selected.remove(number) } else { selected.insert(number) } } label: {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: selected.contains(number) && quote != nil ? "checkmark.square.fill" : "square").foregroundStyle(quote == nil ? Color.secondary : nativeBlue)
                            VStack(alignment: .leading, spacing: 4) { Text("Parcela \(number)").foregroundStyle(.primary); Text(row.text("dueDate").split(separator: "-").reversed().joined(separator: "/") + (row.flag("paid") ? " · paga" : quote == nil ? " · vencida" : "")).font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) { Text(quote.map { NativeDate.money(Double($0.payable)) } ?? "—").foregroundStyle(.primary).fontWeight(.semibold); Text(quote.map { "Desconto " + NativeDate.money(Double($0.discount)) } ?? "").font(.caption2).foregroundStyle(.secondary) }
                        }.font(.subheadline).monospacedDigit().frame(minHeight: 46)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(quote == nil)
                    Button(row.flag("paid") ? "Marcar pendente" : "Marcar paga") { changePaid(number, to: !row.flag("paid")) }
                        .font(.caption.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .tint(row.flag("paid") ? Color.secondary : nativeBlue).frame(minHeight: 40)
                        .accessibilityLabel((row.flag("paid") ? "Marcar pendente: parcela " : "Marcar paga: parcela ") + String(number))
                        .disabled(!editable || importing || task.fields.flag("_nativeFinancingInvalid"))
                    }.listRowBackground(selected.contains(number) && quote != nil ? nativeBlue.opacity(0.07) : nativePaper)
                }
                Text("Selecionar parcelas só simula. Use Marcar paga quando realmente pagar; Mostrar pagas permite desfazer. As alterações são salvas automaticamente; o ícone verde confirma a sincronização. Vencidas podem ser marcadas como pagas, mas não entram na antecipação.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .environment(\.calendar, NativeFinancingModel.calendar).environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        .onAppear { fill(); expanded = rows.isEmpty }
        .onChange(of: task.fields["financing"]) { _ in
            if model != displayedModel && focusedField == nil && !task.fields.flag("_nativeFinancingInvalid") { fill() }
        }
        .onChange(of: focusedField) { field in
            if field == nil && model != displayedModel && !task.fields.flag("_nativeFinancingInvalid") { fill() }
        }
        .onChange(of: rate) { _ in rebuild() }.onChange(of: amount) { _ in rebuild() }
        .onChange(of: firstDue) { _ in rebuild() }.onChange(of: count) { _ in rebuild() }.onChange(of: paid) { _ in rebuild() }
        .onChange(of: paymentDate) { _ in selected = Set(rows.filter { NativeFinancingModel.quote($0, on: payment, rate: model.decimal("annualRatePercent")) != nil }.map { $0.integer("number") }).intersection(selected) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { result in importFile(result) }
    }
    private var quoteSummary: some View {
        let values = totals
        return VStack(spacing: 7) {
            LabeledContent("Valor original", value: NativeDate.money(Double(values.original)))
            LabeledContent("Desconto") {
                Text(NativeDate.money(Double(values.discount))).foregroundStyle(.green)
            }
            Divider()
            LabeledContent("Total para pagar") {
                Text(NativeDate.money(Double(values.payable))).foregroundStyle(nativeBlue)
            }.font(.body.weight(.semibold))
        }.font(.subheadline).monospacedDigit().padding(13)
            .background(nativeBlue.opacity(0.06), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .listRowSeparator(.hidden)
    }
    private func changePaid(_ number: Int, to paid: Bool) {
        guard editable, !store.taskLocked(task.id), !importing, !task.fields.flag("_nativeFinancingInvalid") else { return }
        do {
            let next = try NativeFinancingModel.settingPaid(model, number: number, paid: paid)
            selected.remove(number)
            task.fields["financing"] = .object(next)
            fill(); issue = nil
        } catch { issue = error.localizedDescription }
    }
    private func fill() {
        guard let first = rows.first else { return }
        rate = String(model.decimal("annualRatePercent")).replacingOccurrences(of: ".", with: ",")
        amount = NativeFinanceFormat.input(Double(first.integer("amountCents")) / 100)
        firstDue = NativeFinancingModel.date(first.text("dueDate")) ?? firstDue
        count = String(rows.count); paid = rows.filter { $0.flag("paid") }.map { String($0.integer("number")) }.joined(separator: ", ")
        appliedForm = formSnapshot; displayedModel = model
    }
    private func rebuild() {
        guard editable, !importing else { return }
        if rate.isEmpty && amount.isEmpty && count.isEmpty && model.isEmpty { return }
        if formSnapshot == appliedForm {
            issue = nil; task.fields.removeValue(forKey: "_nativeFinancingInvalid")
            return
        }
        do {
            let next = try NativeFinancingModel.make(rate: rate, amount: amount, firstDue: firstDue, count: count, paid: paid)
            issue = nil; task.fields.removeValue(forKey: "_nativeFinancingInvalid")
            appliedForm = formSnapshot; displayedModel = next
            if task.fields["financing"] != .object(next) { task.fields["financing"] = .object(next) }
        } catch { issue = error.localizedDescription; task.fields["_nativeFinancingInvalid"] = .bool(true) }
    }
    private func importFile(_ result: Result<URL, Error>) {
        guard editable else { return }
        do {
            let url = try result.get(), access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= NativeInvoiceLimits.maxBytes else { throw NativeFailure("Use um PDF de até 15 MB.") }
            let data = try Data(contentsOf: url); guard data.count <= NativeInvoiceLimits.maxBytes else { throw NativeFailure("Use um PDF de até 15 MB.") }
            importing = true; issue = nil
            Task { defer { importing = false }; do {
                let active = reader ?? NativeFinancingReader(address: store.api.address); reader = active
                let next = try await active.read(data)
                guard editable, store.networkAvailable, !store.offline, !store.taskLocked(task.id) else { throw NativeFailure("Sincronize a tarefa antes de importar os dados do financiamento.") }
                task.fields.removeValue(forKey: "_nativeFinancingInvalid"); task.fields["financing"] = .object(next); selected.removeAll(); fill(); expanded = false
            } catch { issue = error.localizedDescription } }
        } catch { issue = error.localizedDescription }
    }
}

@MainActor
final class NativeFinancingReader: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private let address: SiteAddress
    private var continuation: CheckedContinuation<Void, Error>?
    private var loaded = false
    init(address: SiteAddress) {
        self.address = address; let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: config)
        super.init(); view.navigationDelegate = self
    }
    func read(_ data: Data) async throws -> JSONObject {
        if !loaded {
            try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
                continuation = next; view.load(URLRequest(url: address.home.deletingLastPathComponent().appendingPathComponent("financing-reader.html"), cachePolicy: .reloadIgnoringLocalCacheData))
            }; loaded = true
        }
        let value: Any? = try await withCheckedThrowingContinuation { next in
            view.callAsyncJavaScript("return await window.slReadFinancing(base64);", arguments: ["base64": data.base64EncodedString()], in: nil, in: .page) { result in switch result { case .success(let value): next.resume(returning: value); case .failure(let error): next.resume(throwing: error) } }
        }
        guard let raw = value as? String, let result = try? JSONDecoder().decode(JSONObject.self, from: Data(raw.utf8)) else { throw NativeFailure("Não foi possível ler o descritivo. Confira o envio do site.") }
        if result.text("status") != "ok" { throw NativeFailure(result.text("message")) }
        return result.record("model")
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { continuation?.resume(throwing: error); continuation = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { continuation?.resume(throwing: error); continuation = nil }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) { decisionHandler(action.request.url.map { address.contains($0) || $0.absoluteString == "about:blank" } == true ? .allow : .cancel) }
}
