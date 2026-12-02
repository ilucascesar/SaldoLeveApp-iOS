import SwiftUI

struct NativeTaskRepetition: View {
    @Binding var fields: JSONObject
    @Environment(\.dismiss) private var dismiss
    @State private var choice = "none"
    @State private var frequency = "monthly"
    @State private var interval = 1
    @State private var basis = "day"
    @State private var weekday = 1
    @State private var ordinal = 1
    @State private var initialized = false
    @State private var wasRepeating = false
    private var checks: [JSONValue] { fields["checklist"]?.array ?? [] }
    private var canApplyPending: Bool {
        wasRepeating && checks.contains { $0.object.flag("done") } && checks.contains { !$0.object.flag("done") }
    }
    /// Concluídas viram histórico (não voltam); as pendentes continuam repetindo.
    private func applyPending(force: Bool) {
        fields["checklist"] = .array(checks.map { (item: JSONValue) -> JSONValue in
            guard case .object(var check) = item else { return item }
            if check.flag("done") { check["repeatMonthly"] = .bool(false) }
            else if force { check["repeatMonthly"] = .bool(true) }
            return .object(check)
        })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach([("none","Não repetir"),("1","A cada mês"),("6","A cada 6 meses"),("12","A cada 12 meses"),("custom","Outro")],id:\.0) { value, title in
                        Button { choice = value } label: {
                            HStack { Label(title,systemImage:value == "none" ? "repeat.circle" : "repeat"); Spacer(); if choice == value { Image(systemName:"checkmark").foregroundStyle(nativeBlue) } }.foregroundStyle(.primary)
                        }
                    }
                } footer: { Text("Ao concluir a tarefa e suas subtarefas pendentes, o histórico é mantido e as datas avançam pelo intervalo escolhido. Você pode desmarcar subtarefas que não devem voltar no próximo ciclo.") }
                if canApplyPending {
                    Section {
                        Button { applyPending(force: true); dismiss() } label: { Label("Repetir só as pendentes", systemImage: "repeat") }
                    } footer: { Text("As subtarefas já concluídas ficam no histórico e não voltam no próximo ciclo. Só as pendentes continuam repetindo.") }
                }
                if choice == "custom" {
                    Section("Personalizar") {
                        Stepper("A cada \(interval)",value:$interval,in:1...365)
                        Picker("Período",selection:$frequency) {
                            Text("Dia(s)").tag("daily");Text("Semana(s)").tag("weekly");Text("Mês(es)").tag("monthly");Text("Ano(s)").tag("yearly")
                        }
                        if frequency == "monthly" {
                            Picker("Baseado em",selection:$basis) { Text("Dia do mês").tag("day"); Text("Dia da semana").tag("weekday") }
                            if basis == "weekday" {
                                Picker("Qual",selection:$ordinal) { Text("1ª").tag(1); Text("2ª").tag(2); Text("3ª").tag(3); Text("4ª").tag(4); Text("Última").tag(-1) }
                                Picker("Dia da semana",selection:$weekday) {
                                    ForEach(Array(NativeWeekdayNames.full.enumerated()), id: \.offset) { index, name in Text(name).tag(index) }
                                }
                            }
                        }
                    }
                }
            }.navigationTitle("Repetir tarefa").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("Aplicar") {
                    let finalFrequency = choice == "none" ? "none" : choice == "custom" ? frequency : "monthly"
                    var repeatFields: JSONObject = ["frequency":.string(finalFrequency),"interval":.number(Double(Int(choice) ?? (choice == "custom" ? interval : 1)))]
                    if choice == "custom" && frequency == "monthly" && basis == "weekday" {
                        repeatFields["weekday"] = .number(Double(weekday)); repeatFields["ordinal"] = .number(Double(ordinal))
                    }
                    fields["repeat"] = .object(repeatFields)
                    if choice != "none" && !wasRepeating { applyPending(force: false) }
                    dismiss()
                }.bold() }
            }
            .onAppear {
                guard !initialized else { return }; initialized = true
                let value = fields.record("repeat"); frequency = value.text("frequency").isEmpty ? "none" : value.text("frequency"); interval = max(1,value.integer("interval"))
                wasRepeating = frequency != "none"
                if let weekdayValue = value["weekday"]?.number { basis = "weekday"; weekday = Int(weekdayValue); ordinal = value.integer("ordinal") == 0 ? 1 : value.integer("ordinal") }
                choice = frequency == "none" ? "none" : frequency == "monthly" && basis == "day" && [1,6,12].contains(interval) ? String(interval) : "custom"
                if frequency == "none" { frequency = "monthly" }
            }
        }.presentationDetents([.medium,.large])
    }
}
