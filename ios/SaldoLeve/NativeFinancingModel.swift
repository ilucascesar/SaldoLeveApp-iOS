import Foundation

enum NativeFinancingModel {
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    static func today() -> Date {
        var local = Calendar(identifier: .gregorian); local.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar.date(from: local.dateComponents([.year, .month, .day], from: Date()))!
    }
    static func date(_ raw: String) -> Date? {
        let values = raw.split(separator: "-").compactMap { Int($0) }
        guard values.count == 3, raw.count == 10, (2000...2099).contains(values[0]), let date = calendar.date(from: DateComponents(year: values[0], month: values[1], day: values[2])), day(date) == raw else { return nil }
        return date
    }
    static func day(_ date: Date) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }
    static func quote(_ row: JSONObject, on payment: String, rate: Double) -> (payable: Int, discount: Int)? {
        guard !row.flag("paid"), rate.isFinite, rate > 0, rate <= 200, let due = date(row.text("dueDate")), let paid = date(payment), due >= paid, row.integer("amountCents") > 0 else { return nil }
        let days = calendar.dateComponents([.day], from: paid, to: due).day ?? 0
        let original = row.integer("amountCents")
        let payable = min(original, Int((Double(original) / pow(1 + rate / 100, Double(days) / 360)).rounded()))
        return (payable, original - payable)
    }
    static func settingPaid(_ model: JSONObject, number: Int, paid: Bool) throws -> JSONObject {
        let rows = model.objects("installments")
        guard rows.contains(where: { $0.integer("number") == number }) else { throw NativeFailure("Parcela inválida.") }
        var next = model
        next["installments"] = .array(rows.map { row in
            var changed = row
            if row.integer("number") == number { changed["paid"] = .bool(paid) }
            return .object(changed)
        })
        return next
    }
    static func paid(_ raw: String, count: Int) throws -> Set<Int> {
        if raw.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        var result = Set<Int>()
        for token in raw.replacingOccurrences(of: ";", with: ",").components(separatedBy: ",") {
            let parts = token.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "–", with: "-").components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(parts.count), let first = Int(parts[0]), let last = Int(parts.last!), first >= 1, last >= first, last <= count else { throw NativeFailure("Parcelas pagas: use números ou intervalos, como 1-6, 55-60.") }
            for n in first...last { result.insert(n) }
        }
        return result
    }
    static func make(rate raw: String, amount: String, firstDue: Date, count rawCount: String, paid rawPaid: String) throws -> JSONObject {
        guard raw.range(of: #"^[0-9]+(?:[,.][0-9]{1,6})?$"#, options: .regularExpression) != nil, let rate = Double(raw.replacingOccurrences(of: ",", with: ".")), rate > 0, rate <= 200 else { throw NativeFailure("Informe a taxa anual, maior que zero e até 200%.") }
        guard let cents = NativeDate.cents(amount), cents > 0 else { throw NativeFailure("Informe o valor original da parcela.") }
        guard let count = Int(rawCount), (1...720).contains(count) else { throw NativeFailure("Informe de 1 a 720 parcelas.") }
        let paidNumbers = try Self.paid(rawPaid, count: count), start = calendar.dateComponents([.year, .month, .day], from: firstDue)
        guard let first = calendar.date(from: DateComponents(year: start.year, month: start.month, day: 1)) else { throw NativeFailure("Escolha o primeiro vencimento.") }
        var rows: [JSONValue] = []
        for i in 0..<count {
            guard let month = calendar.date(byAdding: .month, value: i, to: first), let range = calendar.range(of: .day, in: .month, for: month) else { throw NativeFailure("Vencimento inválido.") }
            var parts = calendar.dateComponents([.year, .month], from: month); parts.day = min(start.day!, range.count)
            guard let due = calendar.date(from: parts), date(day(due)) != nil else { throw NativeFailure("Os vencimentos devem ficar entre 2000 e 2099.") }
            rows.append(.object(["number": .number(Double(i + 1)), "dueDate": .string(day(due)), "amountCents": .number(Double(cents)), "paid": .bool(paidNumbers.contains(i + 1))]))
        }
        return ["annualRatePercent": .number(rate), "dayBasis": .number(360), "installments": .array(rows)]
    }
}
