import Foundation

func check(_ condition: @autoclosure () -> Bool, _ description: String) {
    guard condition() else { fatalError(description) }
}

let address = SiteAddress("https://tools.ilucas.com.br/SaldoLeveApp/sistema.php")!
check(TaskScope.fixedDrawerScopes == [.all, .today, .overdue], "Only Everything, Today and Overdue stay fixed in the drawer")
check(TaskScope.additionalDrawerScopes == [.tomorrow, .upcoming, .done, .archived, .trash, .assigned, .notes], "All other task scopes stay in More filters in the requested order")
check(Set((TaskScope.fixedDrawerScopes + TaskScope.additionalDrawerScopes).map(\.key)).count == TaskScope.allCases.count, "Drawer scopes must cover every filter without duplicates")
let noteDraft = NativeTask(["title": .string("Apartamento 401"), "listId": .string("1"), "body": .string("  0012\n\nTexto  "), "dueAt": .string("2027-01-10T12:00:00Z"),
    "checklist": .array([.object(["id": .string("one"), "text": .string("123,00")])])]).noteDraft(pendingLine: "última linha")
check(noteDraft.isNote && noteDraft.checks.isEmpty && noteDraft.listDate == nil
    && noteDraft.fields.text("body") == "  0012\n\nTexto  \n123,00\núltima linha", "Notes preserve literal text and numbers when switching a new draft")
check(TaskScope.all.matches(noteDraft) && TaskScope.notes.matches(noteDraft) && !TaskScope.today.matches(noteDraft)
    && NativeTaskIndex.dates(noteDraft).isEmpty, "Notes stay out of agenda and date filters")
check(TaskScope.notes.matches(noteDraft.protectedPreview) && noteDraft.protectedPreview.fields.text("body").isEmpty,
    "A protected note remains findable without exposing its text")
let inlineFile: JSONValue = .object(["fileId": .string("48")])
let legacyFile: JSONValue = .object(["fileId": .string("53")])
let inlineFields: JSONObject = ["body": .string("ignorando a projeção antiga"), "noteBlocks": .array([.string("Antes🙂"), inlineFile, .string("Depois")])]
let inlineDocument = NativeNoteDocument.blocks(inlineFields, fileIDs: ["48", "53"])
check(inlineDocument == [.string("Antes🙂"), inlineFile, .string("Depois"), legacyFile, .string("")]
    && NativeNoteDocument.text(inlineDocument) == "Antes🙂Depois", "Inline files preserve surrounding text and legacy media append to the note")
let styledRun = NativeNoteRun(text: "Antes🙂", bold: true, italic: true, size: 2)
let styledFields: JSONObject = ["noteFormatting": .array([.object(["index": .number(0), "runs": .array([.object(styledRun.fields)])])])]
check(NativeNoteDocument.runs(styledFields, index: 0, text: "Antes🙂") == [styledRun]
    && NativeNoteDocument.runs(styledFields, index: 0, text: "Texto antigo editado") == [NativeNoteRun(text: "Texto antigo editado")],
    "Formatting must round trip without altering the plain text shown to older clients")
check(address.contains(URL(string: "https://tools.ilucas.com.br/SaldoLeveApp/login.php")!), "Login shares the configured HTTPS origin")
check(address.contains(URL(string: "https://tools.ilucas.com.br:443/SaldoLeveApp/api.php?api=export")!), "Default HTTPS port")
check(address.contains(URL(string: "https://TOOLS.ILUCAS.COM.BR/SaldoLeveApp/nova_senha.php")!), "Host case")
check(!address.contains(URL(string: "https://tools.ilucas.com.br.evil.test/SaldoLeveApp/sistema.php")!), "No suffix host matching")
check(!address.contains(URL(string: "http://tools.ilucas.com.br/SaldoLeveApp/sistema.php")!), "No cleartext navigation")
check(!address.contains(URL(string: "https://tools.ilucas.com.br:8443/SaldoLeveApp/sistema.php")!), "Port is part of the origin")
check(!address.contains(URL(string: "https://user:secret@tools.ilucas.com.br/SaldoLeveApp/sistema.php")!), "No URL credentials")
for invalid in ["http://example.com/sistema.php", "https://example.com/login.php", "file:///sistema.php",
                "https://user:password@example.com/sistema.php", "https://example.com/sistema.php?token=secret",
                "https://example.com/sistema.php#fragment", "", "example.com/sistema.php"] {
    check(SiteAddress(invalid) == nil, "Invalid configuration accepted: \(invalid)")
}
check(address.origin == "https://tools.ilucas.com.br", "Origin excludes the URL path")
check(SiteAddress(" HTTPS://TOOLS.ILUCAS.COM.BR:443/SaldoLeveApp/sistema.php ")?.origin == address.origin,
      "HTTPS origins must be canonicalized")
print("SiteAddress: HTTPS, origin, login, port and untrusted URL tests passed.")

let encodedTask = Data(#"{"id":"7","listId":"1","title":"Aluguel","body":"Original","status":"todo","revision":12,"dueAt":null,"moneyMode":"receive","cycleNumber":4,"dateRemindersEnabled":true,"checklist":[{"id":"c1","text":"Janeiro","done":false,"amountCents":12345,"remindAt":"2027-01-15T02:00:00Z","repeatMonthly":false,"lastCompletedAt":"2026-12-15T12:00:00Z"}],"futureMetadata":{"preserve":true}}"#.utf8)
var task = try JSONDecoder().decode(NativeTask.self, from: encodedTask)
task.fields["title"] = .string("Aluguel editado")
let roundTrip = try JSONDecoder().decode(NativeTask.self, from: JSONEncoder().encode(task))
check(roundTrip.fields["futureMetadata"] == task.fields["futureMetadata"], "Editing must preserve unknown server metadata")
check(roundTrip.fields.integer("cycleNumber") == 4 && roundTrip.revision == 12, "Editing must preserve cycle and revision")
check(roundTrip.checks[0].fields["repeatMonthly"] == .bool(false), "Monthly exceptions must be preserved")
let integerJSON = String(data: try JSONEncoder().encode(task), encoding: .utf8)!
check(integerJSON.contains("\"amountCents\":12345") && !integerJSON.contains("12345.0"), "PHP requires integer cents, not floating point JSON")
check(NativeDate.cents("1.234,56") == 123456, "Brazilian money conversion")
check(NativeDate.cents("0,01") == 1 && NativeDate.cents("999999999,99") == 99999999999, "Money bounds and cent precision")
check(NativeDate.cents("12abc") == nil && NativeDate.cents("-1") == nil && NativeDate.cents("1,234") == nil, "Malformed money must not be silently accepted")
let captureKey = NativeTask.draft(categoryID: "1").fields.text("captureKey")
check(captureKey.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil, "Native capture keys must match PHP idempotency contract")
check(NativeDate.quarter(NativeDate.parse("2027-01-01T12:07:13Z")!) == NativeDate.parse("2027-01-01T12:15:00Z"), "Quarter-hour rounding")

var checklistCalendar = Calendar(identifier: .gregorian)
checklistCalendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
let monthChecks = [
    NativeCheck(["id": .string("next-1"), "remindAt": .string("2027-01-08T12:00:00Z")]),
    NativeCheck(["id": .string("this-1"), "remindAt": .string("2027-01-01T01:30:00Z")]),
    NativeCheck(["id": .string("this-2"), "remindAt": .string("2026-12-10T12:00:00Z")]),
    NativeCheck(["id": .string("next-2"), "remindAt": .string("2027-01-12T12:00:00Z"), "repeatMonthly": .bool(false)]),
    NativeCheck(["id": .string("paid"), "remindAt": .string("2027-02-12T12:00:00Z"), "done": .bool(true)]),
    NativeCheck(["id": .string("undated")])
]
let monthGroups = NativeChecklistMonth.pendingGroups(monthChecks, frequency: "monthly", calendar: checklistCalendar)
check(monthGroups.map(\.id) == ["2026-12", "2027-01", "undated"], "Checklist groups by the displayed local month and year")
check(monthGroups.map(\.ids) == [["this-1", "this-2"], ["next-1", "next-2"], ["undated"]], "Month grouping preserves manual order and leaves out completed rows")
check(monthGroups[0].title == "Dezembro de 2026", "The separator displays a Brazilian month and year")
check(NativeChecklistMonth.pendingGroups(Array(monthChecks.dropFirst()), frequency: "monthly", calendar: checklistCalendar).isEmpty, "One recurring month needs no automatic separators")
check(NativeChecklistMonth.pendingGroups(monthChecks, frequency: "none", calendar: checklistCalendar).isEmpty, "Ordinary checklists keep their layout")

var snapshot = NativeSnapshot()
snapshot.configured = true
snapshot.lists = [NativeCategory(["id": .string("1"), "name": .string("Casa"), "archived": .bool(false), "canEdit": .bool(true)])]
snapshot.items = [task]
let now = NativeDate.parse("2027-01-10T12:00:00Z")!
let reminders = NativeReminderPlan.build(snapshot, now: now)
check(!reminders.isEmpty && reminders.allSatisfy { $0.taskID == "7" }, "Subtask reminders must open the parent task")
check(reminders.allSatisfy { $0.body.contains("Janeiro") }, "Independent subtask text")
var brazil = Calendar(identifier: .gregorian); brazil.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
check(reminders.allSatisfy { (6..<23).contains(brazil.component(.hour, from: $0.date)) }, "All local alerts must respect quiet hours")
check(Set(reminders.map(\.date)).count == reminders.count, "Night repeats must not pile up at 06:00")
check(NativeReminderPlan.build(snapshot, now: now, limit: 2).count == 2, "Local notification queue is bounded")
snapshot.items[0].fields["status"] = .string("done")
check(NativeReminderPlan.build(snapshot, now: now).isEmpty, "Completed tasks cancel local reminders")
snapshot.items = [task]; snapshot.items[0].fields["dateRemindersEnabled"] = .bool(false)
check(NativeReminderPlan.build(snapshot, now: now).isEmpty, "Disabled task reminders must remain disabled")
snapshot.items = [task]; snapshot.lists[0].fields["archived"] = .bool(true)
check(NativeReminderPlan.build(snapshot, now: now).isEmpty, "Archived categories never notify")
snapshot.lists[0].fields["archived"] = .bool(false)
let chosenDeadline = "2027-01-16T13:17:00Z"
var snoozedTask = task
let testsChecks: [JSONValue] = [
    .object(["id": .string("bills"), "text": .string("Conta"), "remindAt": .string(chosenDeadline), "remindersDeferredUntil": .string(chosenDeadline)]),
    .object(["id": .string("other"), "text": .string("Outra"), "remindAt": .string("2027-01-12T12:00:00Z")])
]
snoozedTask.fields["checklist"] = .array(testsChecks)
snoozedTask.fields["weekendAdvance"] = .bool(true)
snapshot.items = [snoozedTask]
let rescheduled = NativeReminderPlan.build(snapshot, now: now)
let billAlarms = rescheduled.filter { $0.checkID == "bills" }
let deadline = NativeDate.parse(chosenDeadline)!
check(billAlarms.first?.date == deadline && billAlarms.allSatisfy { $0.date >= deadline && $0.sourceDate == deadline },
    "A postponed Saturday bill sends at the chosen minute without early or Friday alerts")
check(rescheduled.contains { $0.checkID == "other" && $0.date < deadline }, "Postponing one bill keeps another subtask's alarms")
let quietDeferral = NativeAlertPause.filter([billAlarms[0]], until: deadline.addingTimeInterval(60))
check(quietDeferral.first?.checkID == "bills" && quietDeferral.first?.sourceDate == deadline,
    "An alert held by the pause still identifies the exact subtask and deadline")
check(NativeDatedNotification(taskID: "7", checkID: "bills", identifier: billAlarms[0].id, thread: "sl-task-7") == .task(id: "7", checkID: "bills")
    && NativeDatedNotification(taskID: "7", checkID: nil, identifier: "sl-task-location-any", thread: "sl-task-location") == nil,
    "Dated task actions target the original row and location actions cannot change deadlines")
let expensePlan = NativeStandaloneReminderPlan.build([["id": .string("41"), "expenseId": .string("23"), "recurrence": .string("monthly"),
    "timezone": .string("America/Sao_Paulo"), "scheduledAt": .string(chosenDeadline), "postponed": .bool(true),
    "resumeAt": .string("2027-02-15T12:00:00Z"), "anchorDay": .number(15)]], now: now, preferences: .init(), expenses: true)
check(expensePlan.first?.date == deadline && expensePlan.dropFirst().first?.date == NativeDate.parse("2027-02-15T12:00:00Z"),
    "The expense's postponed occurrence is followed by its regular schedule")
check(NativeDatedNotification(taskID: "expense:23", checkID: nil, identifier: "sl-task-expense-41-0", thread: "sl-task-expense:23")
    == .expense(id: "23", reminderID: "41"), "Existing iPhone alerts identify the exact expense reminder")
print("Native task models: metadata, money, capture idempotency, dates and local reminder tests passed.")

// Match the web's exact-day filters and ordering without losing archived lists.
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
let reference = NativeDate.parse("2027-01-10T12:00:00Z")!
func sample(_ id: String, _ due: String?, status: String = "todo") -> NativeTask {
    var value = NativeTask.draft(categoryID: "1"); value.fields["id"] = .string(id); value.fields["title"] = .string("Tarefa " + id); value.fields["status"] = .string(status)
    value.fields["dueAt"] = due.map(JSONValue.string) ?? .null; return value
}
var collection = NativeSnapshot(); collection.configured = true
collection.lists = [NativeCategory(["id": .string("1"), "name": .string("Casa"), "archived": .bool(false), "canEdit": .bool(true)])]
collection.items = [sample("1", "2027-01-09T09:00:00Z"), sample("2", "2027-01-10T00:00:00Z"), sample("3", "2027-01-11T09:00:00Z"), sample("4", nil), sample("5", "2027-01-10T00:00:00Z", status: "done")]
check(NativeTaskQuery.select(collection, scope: .today, now: reference, calendar: cal).map(\.id) == ["2"], "Today must not silently include yesterday")
check(NativeTaskQuery.select(collection, scope: .overdue, now: reference, calendar: cal).map(\.id) == ["1"], "All-day tasks become overdue only on the following day")
check(NativeTaskQuery.select(collection, scope: .tomorrow, now: reference, calendar: cal).map(\.id) == ["3"], "Tomorrow must match the website")
check(NativeTaskQuery.select(collection, scope: .today, includeDone: true, now: reference, calendar: cal).map(\.id) == ["2", "5"], "Completed rows must remain available below pending tasks")
let grouped = NativeTaskQuery.groups(NativeTaskQuery.select(collection, scope: .all, now: reference, calendar: cal), scope: .all, sort: .due, now: reference, calendar: cal)
check(grouped.map(\.id) == ["overdue", "today", "tomorrow", "nodate"], "Groups must follow the same date hierarchy as the web")
collection.lists[0].fields["archived"] = .bool(true)
check(NativeTaskQuery.select(collection, scope: .all, now: reference, calendar: cal).isEmpty && NativeTaskQuery.select(collection, scope: .archived, now: reference, calendar: cal).count == 5, "Archived-category tasks must be visible only in the archive")
let parsed = NativeQuickCapture.parse("Revisar orçamento amanhã às 9h #casa ~Casa", categoryID: "0", categories: collection.lists, now: reference, calendar: cal)
check(parsed.title == "Revisar orçamento" && parsed.categoryID == "1" && parsed.tags == ["casa"] && parsed.listDate == NativeDate.parse("2027-01-11T09:00:00Z"), "Quick capture must preserve the intended date, tag and category")
let submitted = task
var local = submitted; var changed = local.checks[0].fields; changed["text"] = .string("Nome digitado durante o envio"); local.fields["checklist"] = .array([.object(changed)])
var canonical = submitted; var nextCycle = canonical.checks[0].fields; nextCycle["done"] = .bool(false); nextCycle["remindAt"] = .string("2027-02-15T02:00:00Z"); canonical.fields["checklist"] = .array([.object(nextCycle)]); canonical.fields["revision"] = .number(13)
let merged = local.rebased(after: submitted, server: canonical)
check(merged.revision == 13 && merged.checks[0].title == "Nome digitado durante o envio" && merged.checks[0].date == NativeDate.parse("2027-02-15T02:00:00Z"), "Autosave must retain typing without rolling back the server's monthly cycle")
let table = try NativeTableImport.parse("Internet\t1.234,56\t15/01/2027\nRevisar contrato", categoryID: "1")
check(table.count == 2 && table[0].pendingAmount == 123456 && table[1].moneyMode == "normal", "Table imports must use integer cents and preserve plain tasks")
do { _ = try NativeTableImport.parse("Internet\tabc\t31/02/2027", categoryID: "1"); fatalError("Malformed table was accepted") } catch { }
func namedList(_ id: String, _ name: String, _ owner: String = "1") -> NativeCategory { NativeCategory(["id": .string(id), "name": .string(name), "ownerId": .string(owner), "canEdit": .bool(true)]) }
let financingFirst = [namedList("9", "Financiamento"), namedList("8", "Casa"), namedList("7", " geral ", "2"), namedList("6", "Geral")]
check(NativeCategory.preferred(financingFirst, userID: "1")?.id == "6", "New tasks go to the user's own Geral category")
check(NativeCategory.preferred(Array(financingFirst.prefix(3)), userID: "1")?.id == "7", "A shared Geral category is the next choice")
check(NativeCategory.preferred(Array(financingFirst.prefix(2)))?.id == "8" && NativeCategory.preferred([financingFirst[0]])?.id == "9" && NativeCategory.preferred([]) == nil, "Without Geral, new tasks avoid the financing category when possible")
var aloneLocal = submitted; var aloneCheck = aloneLocal.checks[0].fields; aloneCheck["repeatAlone"] = .bool(true); aloneLocal.fields["checklist"] = .array([.object(aloneCheck)])
let aloneMerge = NativeTaskMerge(local: aloneLocal, base: submitted, remote: submitted)
check(aloneMerge.conflicts.isEmpty && aloneMerge.task.checks[0].fields.flag("repeatAlone"), "Monthly repetition of one subtask survives the merge")
print("Web parity: filters, archive, groups, quick capture, autosave rebase and table import tests passed.")

var filterData = NativeSnapshot()
filterData.lists = [NativeCategory(["id": .string("1"), "name": .string("Teste"), "archived": .bool(false)])]
func filterTask(_ id: String, _ name: String, _ created: String, _ due: String?) -> NativeTask {
    var value = sample(id, due); value.fields["title"] = .string(name); value.fields["createdAt"] = .string(created); value.fields["updatedAt"] = .string(created); return value
}
filterData.items = [filterTask("901", "Zebra", "2027-01-01T10:00:00Z", "2027-01-10T23:59:59Z"), filterTask("902", "Arvore", "2027-01-09T10:00:00Z", "2027-01-11T00:00:00Z"), filterTask("903", "Casa", "2027-01-05T10:00:00Z", nil)]
check(NativeTaskQuery.select(filterData, scope: .all, sort: .created).map(\.id) == ["902","903","901"], "Newest tasks sort by creation rather than last update")
check(NativeTaskQuery.select(filterData, scope: .all, sort: .oldest).map(\.id) == ["901","903","902"], "Oldest creation dates come first")
check(NativeTaskQuery.select(filterData, scope: .all, sort: .title).map(\.id) == ["902","903","901"] && NativeTaskQuery.select(filterData, scope: .all, sort: .titleDescending).map(\.id) == ["901","903","902"], "Alphabetical task ordering works in both directions")
let exactDay = NativeTaskDateFilter(period: "custom", field: "due", from: "2027-01-10", to: "2027-01-10")
check(NativeTaskQuery.select(filterData, scope: .all, now: reference, calendar: cal, dateFilter: exactDay).map(\.id) == ["901"], "Custom periods include the last second of the final day and exclude undated tasks")
let addedDays = NativeTaskDateFilter(period: "custom", field: "created", from: "2027-01-09", to: "2027-01-10")
check(NativeTaskQuery.select(filterData, scope: .all, now: reference, calendar: cal, dateFilter: addedDays).map(\.id) == ["902"], "Creation-date periods are independent from task deadlines")
check(NativeTaskDateFilter(period: "last7", field: "created").matches(filterData.items[2], now: reference, calendar: cal), "Rolling periods use the current date")
check(!NativeTaskDateFilter(period: "custom", from: "2027-01-11", to: "2027-01-10").valid && NativeTaskDateFilter.date("2027-02-30") == nil, "Reversed ranges and invalid dates cannot become defaults")
let filterDefaults = UserDefaults(suiteName: "SaldoLeve.TaskFilterTests")!
filterDefaults.removePersistentDomain(forName: "SaldoLeve.TaskFilterTests")
var filterLayout = NativeLayoutPreferences(); filterLayout.taskDefaultScope = "today"; filterLayout.taskDefaultSort = NativeTaskSort.created.rawValue; filterLayout.taskDateFilter = addedDays; filterLayout.save(filterDefaults)
let reopenedFilters = NativeLayoutPreferences.read(filterDefaults)
check(reopenedFilters.taskDefaultSort == NativeTaskSort.created.rawValue && reopenedFilters.taskDateFilter == addedDays && reopenedFilters.taskDefaultScope == "all", "Saved ordering and period survive reopening while the initial tab stays Everything")
filterDefaults.removePersistentDomain(forName: "SaldoLeve.TaskFilterTests")
print("Task filters: newest/oldest, alphabetical order, inclusive periods, date-field choice, rolling dates and persisted defaults passed.")

var notificationPreferences = NativeNotificationPreferences()
let night = NativeDate.parse("2027-01-15T02:30:00Z")! // 23:30 in Brasília
check(notificationPreferences.deliveryDate(night) == NativeDate.parse("2027-01-15T09:00:00Z"), "Quiet time crosses midnight and postpones to 06:00 Brasília")
notificationPreferences.quietEnabled = false
check(notificationPreferences.deliveryDate(night) == night, "Quiet time must be optional")
notificationPreferences.quietEnabled = true; notificationPreferences.quietStart = 12 * 60; notificationPreferences.quietEnd = 14 * 60
check(notificationPreferences.deliveryDate(NativeDate.parse("2027-01-15T16:00:00Z")!) == NativeDate.parse("2027-01-15T17:00:00Z"), "Daytime quiet windows must also work")
notificationPreferences.quietEnd = notificationPreferences.quietStart
check(notificationPreferences.deliveryDate(night) == night, "Equal quiet times must not silence the entire day")
notificationPreferences.tasks = false
snapshot.lists[0].fields["archived"] = .bool(false)
check(NativeReminderPlan.build(snapshot, now: now, preferences: notificationPreferences).isEmpty, "Global task opt out must clear alarms")
notificationPreferences = NativeNotificationPreferences(); notificationPreferences.twoDaysBefore = false; notificationPreferences.oneDayBefore = false; notificationPreferences.repeatOverdue = false
snapshot.items = [task]
let dueOnly = NativeReminderPlan.build(snapshot, now: now, preferences: notificationPreferences)
check(dueOnly.count == 1, "Due-only settings must not schedule advance alerts or repeated alarms")
notificationPreferences.quietEnabled = false
let unsilenced = NativeReminderPlan.build(snapshot, now: now, preferences: notificationPreferences)
check(unsilenced.first?.date == task.checks.first?.date, "Disabling quiet time restores the original due time")
notificationPreferences.subtasks = false
check(NativeReminderPlan.build(snapshot, now: now, preferences: notificationPreferences).isEmpty, "Subtask opt out must not silently switch to parent alarms")
print("Notification preferences: optional quiet time, daytime windows, boundaries, opt outs and due-only scheduling passed.")

let financeJSON = Data(#"{"user":{"activeMonth":"2027-01"},"expenses":[{"id":"4","name":"Cartão","percent":50}],"transactions":[{"id":"8","expenseId":"4","amount":100,"type":"installment"}],"payments":[{"expenseId":"4","month":"2027-01"}],"calc":{"months":{"2027-01":{"expenses":{"4":{"integral":33.34,"considered":16.67}}}},"tx":{"8":{"from":"2027-01","to":"2027-03","activeValue":33.34}},"active":{"paymentChanges":{"4":{"difference":10}}}}}"#.utf8)
let financial = try JSONDecoder().decode(NativeFinanceSnapshot.self, from: financeJSON)
check(financial.transactions("4", activeOnly: true).count == 1, "Native finance must use server periods, not a nonexistent active flag")
check(financial.expenseCalculation("4").decimal("considered") == 16.67 && financial.isPending("4"), "Shared totals and changed payments must come from server calculations")
let percentageSplit = try NativeFinanceFormat.shares(["1":"33,34","2":"33,33","3":"33,33"], ids:["1","2","3"])
check(percentageSplit.decimal("1") == 33.34, "Share validation must preserve hundredths of a percent")
do { _ = try NativeFinanceFormat.shares(["1":"50","2":"49,99"], ids:["1","2"]); fatalError("Incomplete share split accepted") } catch { }
check(NativeFinanceFormat.date("2027-02-31") == nil, "Finance dates must be strict")
let widgetRoundTrip = try JSONDecoder().decode(SaldoWidgetFeed.self, from: JSONEncoder().encode(SaldoWidgetFeed.sample))
check(widgetRoundTrip.items[0].deepLink.absoluteString.contains("saldoleve://tasks?id=1"), "Widgets must open the native task without putting credentials into URLs")
let openInvoice: JSONObject = ["bank": .object(["changedAt": .string("2026-12-23T01:45:03+00:00"), "closed": .bool(false), "closedOn": .null, "dueDate": .null])]
let openNote = NativeInvoiceBankNote(openInvoice)
check(openNote?.updated == "Valor atualizado em 22/12 às 22:45" && openNote?.closed == "", "Invoice update time uses the Brazilian time zone")
let closedInvoice: JSONObject = ["bank": .object(["changedAt": .null, "closed": .bool(true), "closedOn": .string("2026-12-29"), "dueDate": .string("2027-01-06")])]
check(NativeInvoiceBankNote(closedInvoice)?.closed == "Fatura fechada em 29/12 · vence 06/01", "Closed invoice shows closing and due dates")
check(NativeInvoiceBankNote(["total": .number(10)]) == nil && NativeInvoiceBankNote(nil) == nil, "Invoices without bank data stay unchanged")
print("Finance and widget models: periods, pending changes, server totals, share precision, dates and native links passed.")

let layoutDefaults = UserDefaults(suiteName: "SaldoLeve.LayoutTests")!
layoutDefaults.removePersistentDomain(forName: "SaldoLeve.LayoutTests")
layoutDefaults.set(Data(#"{"layoutRevision":2,"tabOrder":["tasks","tasks","invalid"],"startPage":"invalid","textScale":3,"dashboardOrder":["pending"],"dashboardHidden":["totals","invalid"]}"#.utf8), forKey: NativeLayoutPreferences.key)
var layout = NativeLayoutPreferences.read(layoutDefaults)
check(layout.tabOrder == ["tasks", "dashboard"] && layout.startPage == "tasks", "Stored layouts keep the two merged tabs: Despesas and Agenda")
var mergedTabs = NativeLayoutPreferences(); mergedTabs.tabOrder = ["expenses", "tasks", "dashboard"]; mergedTabs.startPage = "expenses"; mergedTabs.taskDetailLayout = "invalid"; mergedTabs.normalize()
check(mergedTabs.tabOrder == ["dashboard", "tasks"] && mergedTabs.startPage == "dashboard" && mergedTabs.taskDetailLayout == "elegant", "The old Despesas tab migrates into the merged Despesas tab without duplicates")
var detailPreset = NativeLayoutPreferences(); detailPreset.applyTaskDetailPreset("minimal")
check(detailPreset.taskDetailLayout == "minimal" && detailPreset.taskDetailGrouping == "none" && !detailPreset.taskDetailProgress && !detailPreset.taskDetailMetadata, "A task detail style applies its recommended options")
detailPreset.taskDetailMetadata = true; detailPreset.save(layoutDefaults)
check(NativeLayoutPreferences.read(layoutDefaults).taskDetailLayout == "minimal" && NativeLayoutPreferences.read(layoutDefaults).taskDetailMetadata, "Personalized task detail options persist on top of the chosen style")
detailPreset.applyTaskDetailPreset("unknown")
check(detailPreset.taskDetailLayout == "minimal", "Unknown task detail styles are ignored")
check(layout.textScale == 1.3 && layout.cardShowActions && layout.visibleDashboard.first == "pending" && !layout.visibleDashboard.contains("totals"), "Partial settings migrate with defaults, bounded fonts and preserved section visibility")
layout.cardColumns = 2; layout.taskQuickCapture = false; layout.save(layoutDefaults)
check(NativeLayoutPreferences.read(layoutDefaults).cardColumns == 2 && !NativeLayoutPreferences.read(layoutDefaults).taskQuickCapture, "Layout choices persist across relaunches")
layoutDefaults.removePersistentDomain(forName: "SaldoLeve.LayoutTests")
let balanced = SaldoWidgetSelection.items(SaldoWidgetFeed.sample.items, limit: 3, grouped: true, states: ["today", "overdue", "upcoming"], focus: true)
check(balanced.map(\.state) == ["today", "overdue", "upcoming"], "A grouped widget reserves room for all three selected groups")
let hidden = SaldoWidgetSelection.items(SaldoWidgetFeed.sample.items, limit: 14, grouped: true, states: ["today"], focus: true)
check(hidden.count == 1 && hidden[0].state == "today", "Hidden widget groups cannot leak into the daily list")
check(SaldoWidgetSelection.items(SaldoWidgetFeed.sample.items, limit: 0, grouped: true, states: ["today"], focus: true).isEmpty, "Zero available rows cannot overflow a widget")
print("Layout migration, persisted preferences, widget group visibility and balanced list selection passed.")
let largeRows = SaldoWidgetLayout.capacity(height: 330, rowHeight: 19, showSubtotals: true, groupCount: 3, requested: 30)
let portraitRows = SaldoWidgetLayout.capacity(height: 650, rowHeight: 19, showSubtotals: true, groupCount: 3, requested: 30)
check(portraitRows > largeRows && portraitRows > 14, "The portrait widget uses its extra height for more list rows")
check(SaldoWidgetLayout.capacity(height: 650, rowHeight: 19, showSubtotals: true, groupCount: 3, requested: 10) == 10, "A taller widget preserves the user's chosen row limit")
check(SaldoWidgetLayout.capacity(height: 50, rowHeight: 19, showSubtotals: true, groupCount: 3, requested: 30) == 0, "A small usable area cannot force an overflowing row")
check(SaldoWidgetLayout.capacity(height: 10_000, rowHeight: 19, showSubtotals: false, groupCount: 0, requested: 999) == 30, "Widget lists stay bounded even on a very large surface")
check(SaldoWidgetLayout.capacity(height: 650, rowHeight: 34, showSubtotals: true, groupCount: 3, requested: 30) < portraitRows, "Larger text, dates and amounts reduce the number of rows that fit")
let manyWidgetItems = (0..<40).map { index in SaldoWidgetItem(id: String(index), itemId: String(index), title: "Task \(index)", subtitle: nil, dueAt: nil, dueDay: nil, state: ["today", "overdue", "upcoming"][index % 3], dueLabel: "Hoje", amountLabel: nil) }
let portraitSelection = SaldoWidgetSelection.items(manyWidgetItems, limit: portraitRows, grouped: true, states: ["today", "overdue", "upcoming"], focus: true)
check(portraitSelection.count == portraitRows && Set(portraitSelection.map(\.state)).count == 3, "A tall populated widget fills its rows while preserving all selected groups")
print("Widget portrait layout: adaptive height, requested limits, overflow protection and balanced long lists passed.")

collection.lists[0].fields["archived"] = .bool(false)
collection.items[1].fields["dueAt"] = .string("2027-01-10T03:00:00Z")
collection.items[1].fields["timezone"] = .string("America/Sao_Paulo")
check(NativeDailyQuery.select(collection, state: "today", now: reference).map(\.id) == ["2"], "Daily focus keeps an all-day task in Today until the end of its day")
check(NativeDailyQuery.select(collection, state: "upcoming", days: 1, now: reference).map(\.id) == ["3"], "Daily focus excludes today and undated tasks from upcoming")
var groupedTask = sample("6", nil)
groupedTask.fields["timezone"] = .string("America/Sao_Paulo")
groupedTask.fields["checklist"] = .array([
    .object(["id": .string("a"), "text": .string("Parcela A"), "done": .bool(false), "remindAt": .string("2027-01-11T09:00:00Z")]),
    .object(["id": .string("b"), "text": .string("Parcela B"), "done": .bool(false), "remindAt": .string("2027-01-11T10:00:00Z")])])
collection.items.append(groupedTask)
check(NativeDailyQuery.select(collection, state: "upcoming", days: 1, now: reference).map(\.id) == ["3", "6"], "Subtasks in the same group count as one task in daily focus")
collection.items[collection.items.count - 1].fields["pausedUntil"] = .string("2027-01-12T00:00:00Z")
check(NativeDailyQuery.select(collection, state: "upcoming", now: reference).map(\.id) == ["3"], "Paused tasks do not inflate daily subtotals")
print("Daily focus: day boundaries, upcoming horizon, unique task counts and pauses passed.")

layoutDefaults.set(Data(#"{"cardColumns":1,"taskDefaultScope":"today","expenseDefaultFilter":"active","dashboardExpenseLimit":3,"dashboardHidden":["expenses"]}"#.utf8), forKey: NativeLayoutPreferences.key)
let migratedLayout = NativeLayoutPreferences.read(layoutDefaults)
check(migratedLayout.cardColumns == 3 && migratedLayout.taskDefaultScope == "all" && migratedLayout.expenseDefaultFilter == "all" && migratedLayout.dashboardExpenseLimit == 0 && migratedLayout.dashboardHidden.isEmpty, "Existing installs migrate once to three columns and unfiltered defaults")
var fourColumns = migratedLayout; fourColumns.cardColumns = 4; fourColumns.save(layoutDefaults)
check(NativeLayoutPreferences.read(layoutDefaults).cardColumns == 4, "Four-column preferences survive relaunch and are not reset by migration")
layoutDefaults.removePersistentDomain(forName: "SaldoLeve.LayoutTests")
check(NativeExpenseOrder.moving("3", before: "1", in: ["1", "2", "3"]) == ["3", "1", "2"], "Dragging a card changes visual order without dropping any expense")
check(NativeExpenseOrder.moving("unknown", before: "1", in: ["1", "2"]) == nil, "External drag data cannot insert an unknown expense")
let index = NativeTaskIndex(collection, userID: "", now: reference, calendar: cal)
for scope in TaskScope.allCases { check((index.scopes[scope.key] ?? 0) == NativeTaskQuery.select(collection, scope: scope, now: reference, calendar: cal).count, "Indexed counts must match the original scope: " + scope.key) }
let nextDay = NativeDate.parse("2027-01-11T09:00:00Z")!
let expectedDayCount = collection.items.filter { $0.isActive && NativeTaskIndex.dates($0).contains { cal.isDate($0, inSameDayAs: nextDay) } }.count
check(index.count(day: nextDay, calendar: cal) == expectedDayCount, "Calendar counts tasks once per day, even with several subtasks on that day")
let selectedDay = NativeTaskQuery.select(collection, scope: .all, includeDone: true, now: reference, calendar: cal, day: nextDay)
check(selectedDay.map(\.id) == ["3", "6"], "Filtering a calendar day before sorting preserves the selected tasks")
print("Three/four-column migration, unfiltered defaults, drag order and indexed/calendar parity passed.")

var loan = NativeTask.draft(categoryID: "1"); loan.fields["moneyMode"] = .string("pay")
loan.fields["checklist"] = .array(["a", "b", "c"].map { .object(["id": .string($0), "text": .string("Parcela " + $0), "done": .bool(false), "amountCents": .number(100000), "repeatMonthly": .bool(false), "note": .string("Preservar")]) })
var paymentDraft = NativeInstallmentDraft(loan)
check(paymentDraft.selected == ["a"], "The payment screen opens with both fields available on the next pending installment")
paymentDraft.setPaid("650,00", id: "a"); paymentDraft.setOriginal("1200,00", id: "a")
check(paymentDraft.paid["a"] == "650,00" && paymentDraft.discount("a") == 55000, "Editing original value must preserve an explicitly entered payment and recalculate discount")
let registered = try paymentDraft.applying(to: loan)
check(registered.checks[0].fields["amountCents"]?.number == 120000 && registered.checks[0].fields["paidAmountCents"]?.number == 65000 && registered.checks[0].done, "Both original and actual amounts must be submitted and retained")
check(!registered.checks[1].done && registered.checks[0].fields.text("note") == "Preservar" && !loan.checks[0].done, "Preparation is atomic and preserves metadata and unselected installments")
var invalidDraft = paymentDraft; invalidDraft.setPaid("1200,01", id: "a")
do { _ = try invalidDraft.applying(to: loan); fatalError("Payment above original was accepted") } catch { }
invalidDraft.setOriginal("", id: "a")
do { _ = try invalidDraft.applying(to: loan); fatalError("Empty original value was accepted") } catch { }
var futureDraft = NativeInstallmentDraft(loan, checkID: "c")
futureDraft.setPaid("0,00", id: "c")
let futurePayment = try futureDraft.applying(to: loan)
check(futurePayment.checks[2].done, "The last installment can be selected independently, including a fully discounted settlement")
print("Installment entry: two editable amounts, exact discounts, selected-only updates, metadata, cancellation and validation passed.")
var sixty = loan
sixty.fields["checklist"] = .array((1...60).map { number in .object(["id": .string("parcel-\(number)"), "text": .string("Parcela \(number)/60"), "done": .bool(false), "amountCents": .number(100000), "remindAt": .string("2030-01-15T12:00:00Z")]) })
var fiftySeven = NativeInstallmentDraft(sixty, checkID: "parcel-57")
check(fiftySeven.selected == ["parcel-57"], "Opening installment 57 selects its identity, never the earliest due date")
fiftySeven.setPaid("650,00", id: "parcel-57")
let paidFiftySeven = try fiftySeven.applying(to: sixty)
check(paidFiftySeven.checks.filter(\.done).map(\.id) == ["parcel-57"], "Only installment 57 out of 60 is completed")
check(paidFiftySeven.checks[56].fields["paidAmountCents"]?.number == 65000 && !paidFiftySeven.checks[0].done, "The entered value belongs to installment 57 and the first stays pending")
check(NativeInstallmentDraft(sixty, checkID: "removed").selected.isEmpty, "An obsolete explicit selection cannot fall back to another installment")
check(NativeInstallmentDraft(paidFiftySeven, checkID: "parcel-57").selected.isEmpty, "An already paid installment cannot silently select another pending one")
print("Exact installment identity: 57 of 60, paid amount, untouched siblings and stale selection passed.")

let legacyCache = Data(#"{"user":{"id":"1","name":"Lucas","login":"lucas"},"snapshot":{"configured":true,"items":[{"id":"1","title":"Título no servidor","revision":7}]},"drafts":{"1":{"id":"1","title":"Rascunho antigo","revision":2}},"draftBases":{"1":{"id":"1","title":"Antigo","revision":1}},"syncedAt":null}"#.utf8)
let serverCache = try JSONDecoder().decode(NativeLocalData.self, from: legacyCache)
check(serverCache.snapshot.items.first?.title == "Título no servidor", "A legacy local draft cannot replace cached server data")
let rewrittenCache = try JSONSerialization.jsonObject(with: JSONEncoder().encode(serverCache)) as! [String: Any]
check(rewrittenCache["drafts"] == nil && rewrittenCache["draftBases"] == nil, "Legacy drafts and draft ancestors are never written back to the device")
print("Server-only cache: legacy drafts ignored and permanently removed on rewrite passed.")

var leapBirthday = NativeBirthday.fresh()
leapBirthday.fields.merge(["name": .string("Ana"), "month": .number(2), "day": .number(29)]) { _, n in n }
check(leapBirthday.year == nil && leapBirthday.age(at: reference) == nil, "Birthday without year never invents age")
check(leapBirthday.calendar.component(.day, from: leapBirthday.occurrence(year: 2027)!) == 28, "February 29 defaults to February 28 in non leap years")
leapBirthday.fields["leapPolicy"] = .string("mar01")
check(leapBirthday.calendar.component(.month, from: leapBirthday.occurrence(year: 2027)!) == 3, "February 29 may be observed March 1")
leapBirthday.fields["leapPolicy"] = .string("leapOnly")
check(leapBirthday.occurrence(year: 2027) == nil && leapBirthday.occurrence(year: 2028) != nil, "Leap only policy skips non leap years")
var newYearBirthday = NativeBirthday.fresh()
newYearBirthday.fields.merge(["id": .string("1"), "name": .string("Virada"), "daysBefore": .array([.number(7), .number(0)])]) { _, n in n }
let yearEnd = NativeDate.parse("2026-12-30T12:00:00Z")!
check(newYearBirthday.calendar.component(.year, from: newYearBirthday.nextDate(now: yearEnd)!) == 2027, "Next birthday crosses calendar years")
let birthdayPlans = NativeBirthdayPlan.build([newYearBirthday], now: yearEnd, preferences: NativeNotificationPreferences())
check(birthdayPlans.filter { !$0.id.contains("-repeat-") }.count == 2 && birthdayPlans.allSatisfy { $0.date > yearEnd }, "Each reminder offset gets the next future occurrence, including across years")
check(birthdayPlans.contains { $0.id.contains("-repeat-") }, "A pending birthday keeps reminding after its time, like an overdue task")
let birthdayNow = NativeDate.parse("2027-01-02T15:00:00Z")!
check(newYearBirthday.isLate(now: birthdayNow) && !newYearBirthday.isCompleted(now: birthdayNow), "A birthday from yesterday stays open until marked as done")
let doneBirthday = newYearBirthday.settingCompleted(true, now: birthdayNow)
check(doneBirthday.completedYears == [2027] && doneBirthday.isCompleted(now: birthdayNow) && doneBirthday.currentOccurrence(now: birthdayNow) == newYearBirthday.currentOccurrence(now: birthdayNow), "Marking a birthday as done keeps it in the same place of the list")
check(!NativeBirthdayPlan.build([doneBirthday], now: birthdayNow, preferences: NativeNotificationPreferences()).contains { $0.id.contains("-repeat-") }, "A completed birthday stops its persistent alerts")
check(!doneBirthday.settingCompleted(false, now: birthdayNow).isCompleted(now: birthdayNow), "A completed birthday can be reopened")
var quietBirthday = newYearBirthday; quietBirthday.fields["persistent"] = .bool(false)
check(!NativeBirthdayPlan.build([quietBirthday], now: yearEnd, preferences: NativeNotificationPreferences()).contains { $0.id.contains("-repeat-") }, "Persistent birthday alerts can be turned off per person")
check(!newYearBirthday.isLate(now: NativeDate.parse("2027-01-05T15:00:00Z")!), "After two days the checkbox moves to the next year")
let platformDefaults = try JSONDecoder().decode(NativePlatformSnapshot.self, from: Data("{}".utf8))
check(platformDefaults.birthdays.isEmpty && platformDefaults.revision == 0, "Optional platform fields decode safely")
print("Birthdays: optional age, leap policies, next year, future alerts, completion, persistence and decoding passed.")

var spokenCalendar = Calendar(identifier: .gregorian); spokenCalendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
let spokenNow = NativeDate.parse("2027-01-10T15:07:00Z")!
let inTwoHours = NativeSpokenReminder.parse("me avise de tirar o lixo daqui 2 horas", now: spokenNow, calendar: spokenCalendar)
check(inTwoHours.title == "Tirar o lixo" && inTwoHours.due == NativeDate.parse("2027-01-10T17:15:00Z"), "Siri: 'daqui 2 horas' creates the task two hours later, on a quarter hour")
check(NativeSpokenReminder.parse("comprar pão daqui 2h", now: spokenNow, calendar: spokenCalendar).due == NativeDate.parse("2027-01-10T17:15:00Z"), "Siri: '2h' is understood")
let halfHour = NativeSpokenReminder.parse("pagar a luz em meia hora", now: spokenNow, calendar: spokenCalendar)
check(halfHour.title == "Pagar a luz" && halfHour.due == NativeDate.parse("2027-01-10T15:45:00Z"), "Siri: 'meia hora' is understood")
let tomorrowNine = NativeSpokenReminder.parse("ligar para o João amanhã às 9", now: spokenNow, calendar: spokenCalendar)
check(tomorrowNine.title == "Ligar para o João" && tomorrowNine.due == NativeDate.parse("2027-01-11T12:00:00Z"), "Siri: 'amanhã às 9' uses tomorrow at 09:00")
check(NativeSpokenReminder.parse("revisar contrato", now: spokenNow, calendar: spokenCalendar).due == nil, "Siri: without a time the task has no date")
check(NativeSpokenReminder.parse("criar tarefa comprar pão", now: spokenNow, calendar: spokenCalendar).title == "Comprar pão", "Siri: 'criar tarefa' is not part of the title")
check(NativeSpokenReminder.parse("adicionar lembrete de pagar a luz", now: spokenNow, calendar: spokenCalendar).title == "Pagar a luz", "Siri: 'adicionar lembrete' is not part of the title")
check(NativeSpokenReminder.parse("de tirar o lixo daqui 2 horas", now: spokenNow, calendar: spokenCalendar).title == "Tirar o lixo", "Siri: the answer to 'me lembre' drops the leading 'de'")
print("Siri phrases: relative hours, half hours, tomorrow at a time and plain titles passed.")

let pauseEnd = NativeDate.parse("2027-01-10T12:00:00Z")!
let held = NativeAlertPause.filter([
    PlannedReminder(id: "a", taskID: "1", title: "", body: "", date: NativeDate.parse("2027-01-10T10:00:00Z")!),
    PlannedReminder(id: "b", taskID: "1", title: "", body: "", date: NativeDate.parse("2027-01-10T11:00:00Z")!),
    PlannedReminder(id: "c", taskID: "2", title: "", body: "", date: NativeDate.parse("2027-01-10T10:30:00Z")!),
    PlannedReminder(id: "d", taskID: "2", title: "", body: "", date: NativeDate.parse("2027-01-10T13:00:00Z")!)], until: pauseEnd)
check(held.map(\.id) == ["a", "d"] && held[0].date == pauseEnd, "Paused alerts are held: one alert per item when the pause ends, later alerts kept")
check(NativeAlertPause.filter(held, until: nil) == held, "Without a pause nothing changes")
print("Alert pause: held alerts, one reminder at the end and later alerts passed.")

var ledger = NativeLayoutPreferences(); ledger.applyTaskDetailPreset("ledger")
check(ledger.taskDetailLayout == "ledger" && ledger.taskDetailNumbers && ledger.taskDetailDensity == "compact" && ledger.taskDetailGrouping == "none", "The ledger style numbers subtasks in compact columns")
var badDensity = NativeLayoutPreferences(); badDensity.taskDetailDensity = "huge"; badDensity.normalize()
check(badDensity.taskDetailDensity == "regular", "Unknown task detail density falls back to regular")
let pendingCheck = NativeCheck(["id": .string("x"), "text": .string("Parcela"), "done": .bool(false), "remindAt": .string("2027-01-09T12:00:00Z")])
check(NativeCheckState.of(pendingCheck, now: spokenNow, calendar: spokenCalendar) == "overdue", "A past subtask is overdue")
check(NativeSubtaskValue.cents(in: "Parcela 12/60 · R$ 1.234,56 + taxa R$ 0,44") == 123500, "Subtask values use Brazilian cent precision and sum explicit currency amounts")
check(NativeSubtaskValue.cents(in: "Parcela 12/60 · dia 15") == nil && NativeSubtaskValue.cents(in: "R$ 12,345 / R$ 1.23") == nil, "Plain numbers and malformed amounts are ignored")
let amountTask = NativeTask(["moneyMode": .string("pay"), "checklist": .array([
    .object(["id": .string("auto"), "text": .string("Internet R$\u{00a0}89,90"), "amountCents": .number(1200)]),
    .object(["id": .string("legacy"), "text": .string("Valor anterior"), "amountCents": .number(1010)]),
    .object(["id": .string("finished"), "text": .string("Pago R$ 1.000,00"), "done": .bool(true)])
])])
check(amountTask.pendingAmount == 10000 && amountTask.nextPendingCheck?.id == "auto", "The pending sum uses the title, legacy fallback and excludes completed subtasks")
check(!amountTask.usesManualPayment(amountTask.checks[0]) && amountTask.usesManualPayment(amountTask.checks[1]), "Automatic values need no payment form; legacy installments retain it")
print("Opened task styles: ledger preset, density and subtask situations passed.")

let oldDisplay = try JSONDecoder().decode(SaldoWidgetDisplay.self, from: Data(#"{"scope":"all","count":5}"#.utf8))
check(oldDisplay.count == 5 && !oldDisplay.showHeader && oldDisplay.accent == "blue" && oldDisplay.showFooter, "Older widget settings decode with the new appearance defaults")
var overdueFirst = SaldoWidgetDisplay(); overdueFirst.overdueFirst = true
check(overdueFirst.states == ["overdue", "today", "upcoming"], "Atrasadas can come before Hoje")
check(SaldoWidgetLayout.capacity(height: 330, rowHeight: 19, showSubtotals: false, groupCount: 2, requested: 30, header: false) > SaldoWidgetLayout.capacity(height: 330, rowHeight: 19, showSubtotals: false, groupCount: 2, requested: 30), "Without the title the widget fits more rows")
print("Widget appearance: tolerant decoding, group order and title space passed.")

var market = sample("31", nil); market.fields["locationReminder"] = .object(["placeId": .string("p1"), "trigger": .string("arrive")])
var milk = sample("32", nil); milk.fields["locationReminder"] = .object(["placeId": .string("p1"), "trigger": .string("arrive")])
var door = sample("33", nil); door.fields["locationReminder"] = .object(["placeId": .string("p1"), "trigger": .string("leave")])
var unknownPlace = sample("34", nil); unknownPlace.fields["locationReminder"] = .object(["placeId": .string("missing"), "trigger": .string("arrive")])
var emptyList = sample("35", nil); emptyList.fields["locationReminder"] = .object(["placeId": .string("p1"), "trigger": .string("arrive")])
var boughtList = sample("36", nil); boughtList.fields["locationReminder"] = .object(["placeId": .string("p1"), "trigger": .string("arrive")])
boughtList.fields["checklist"] = .array([.object(["id": .string("b1"), "text": .string("Café"), "done": .bool(true)])])
func withList(_ task: NativeTask, _ item: String) -> NativeTask {
    var copy = task
    copy.fields["checklist"] = .array([.object(["id": .string("i" + task.id), "text": .string(item), "done": .bool(false)]), .object(["id": .string("d" + task.id), "text": .string("Feito"), "done": .bool(true)])])
    return copy
}
market = withList(market, "Arroz"); milk = withList(milk, "Leite"); door = withList(door, "Chave"); unknownPlace = withList(unknownPlace, "Pão")
var placeSnapshot = NativeSnapshot(); placeSnapshot.items = [market, milk, door, unknownPlace, emptyList, boughtList]
let placeGroups = NativeLocationReminder.groups(placeSnapshot, places: [NativePlace(["id": .string("p1"), "name": .string("Mercado"), "latitude": .number(-23.55), "longitude": .number(-46.63), "radius": .number(50)])])
check(placeGroups.count == 2 && placeGroups[0].taskIDs == ["31", "32"] && placeGroups[0].trigger == "arrive" && placeGroups[0].place.radius == 100, "Tasks for the same place and direction share one grouped alert")
check(placeGroups[0].items == [["Arroz"], ["Leite"]], "Only pending subtasks are listed; tasks without pending subtasks do not warn")
check(placeGroups[0].summary.contains("Arroz") && !placeGroups[0].summary.contains("Feito"), "The location alert shows the pending items")
check(NativePlace.list(["places": .array([.object(["id": .string("z"), "name": .string("Sem coordenadas")])])]).isEmpty, "Places without coordinates are ignored")
print("Location reminders: grouped alerts, unknown places and invalid coordinates passed.")

// 2.8: copying never carries a previous payment or its completion identity.
var copySource = NativeTask.draft(categoryID: "1")
copySource.fields.merge(["id": .string("44"), "revision": .number(7), "title": .string("Aluguéis"), "moneyMode": .string("receive"), "status": .string("done"), "cycleNumber": .number(5), "pausedUntil": .string("2030-01-01T12:00:00Z"), "checklist": .array([.object(["id": .string("original-check"), "text": .string("Primavera"), "done": .bool(true), "amountCents": .number(90000), "paidAmountCents": .number(85000), "completedCount": .number(3), "remindAt": .string("2027-01-15T12:00:00Z")])])]) { _, new in new }
let copiedTask = NativeTaskCopy.make(copySource)
check(copiedTask.id.isEmpty && copiedTask.title == "Aluguéis (cópia)" && copiedTask.status == "todo", "A duplicate is a new pending task in the same category")
check(copiedTask.checks[0].id != "original-check" && !copiedTask.checks[0].done && copiedTask.checks[0].fields["paidAmountCents"] == .null && copiedTask.checks[0].fields["completedCount"] == nil, "Copy does not carry payments or historic completion metadata")
check(copiedTask.checks[0].fields["amountCents"]?.number == 90000 && copySource.checks[0].done, "Copy preserves original amount and does not change the source")
func featureCard(_ progress: JSONObject, total: Double = 1000) -> NativeExpenseCardPayment {
    let snapshot = NativeFinanceSnapshot(["user": .object(["activeMonth": .string("2027-01")]), "calc": .object(["months": .object(["2027-01": .object(["expenses": .object(["4": .object(["integral": .number(total)])])])]), "active": .object(["paymentProgress": .object(["4": .object(progress)])])])])
    return NativeExpenseCardPayment(snapshot, id: "4")
}
var featureProgress: JSONObject = ["ledger": .bool(true), "complete": .bool(false), "paidCents": .number(50000), "pendingCents": .number(50000), "participants": .array([.object(["id": .string("1"), "name": .string("Lucas"), "dueCents": .number(50000), "paidCents": .number(50000), "pendingCents": .number(0)]), .object(["id": .string("2"), "name": .string("Maria"), "dueCents": .number(50000), "paidCents": .number(0), "pendingCents": .number(50000)])])]
let halfCard = featureCard(featureProgress)
check(!halfCard.complete && halfCard.settledCount == 1 && halfCard.peopleCount == 2 && halfCard.fraction == 0.5, "One paid participant never stamps the whole shared expense PAGO")
featureProgress["complete"] = .bool(true); featureProgress["pendingCents"] = .number(0); featureProgress["paidCents"] = .number(100000)
check(featureCard(featureProgress).complete && featureCard(featureProgress).fraction == 1, "100 percent paid stamps the expense")
check(!featureCard(featureProgress, total: 0).complete, "An empty zero-value expense is never marked paid")
let partialPerson = NativeParticipantPayment(fields: ["id": .string("3"), "name": .string("Ana Souza"), "dueCents": .number(50000), "paidCents": .number(10000), "pendingCents": .number(40000)])
check(partialPerson.partial && partialPerson.label == "Parcial" && partialPerson.shortName == "Ana", "Partial payments have their own visible state")
let standaloneNow = NativeDate.parse("2027-01-01T12:00:00Z")!
let standaloneRecord: JSONObject = ["id": .string("7"), "title": .string("Ligar"), "body": .string("Mensagem"), "scheduledAt": .string("2027-01-31T12:00:00Z"), "timezone": .string("America/Sao_Paulo"), "recurrence": .string("monthly"), "status": .string("active")]
let standalonePlan = NativeStandaloneReminderPlan.build([standaloneRecord], now: standaloneNow, preferences: .init())
check(standalonePlan.count == 8 && standalonePlan[1].date == NativeDate.parse("2027-02-28T12:00:00Z") && standalonePlan[2].date == NativeDate.parse("2027-03-31T12:00:00Z"), "Standalone monthly reminders preserve day 31 through short months")
var advancedStandalone = standaloneRecord; advancedStandalone["scheduledAt"] = .string("2027-02-28T12:00:00Z"); advancedStandalone["anchorDay"] = .number(31)
let advancedStandalonePlan = NativeStandaloneReminderPlan.build([advancedStandalone], now: standaloneNow, preferences: .init())
check(advancedStandalonePlan[1].date == NativeDate.parse("2027-03-31T12:00:00Z"), "Server-advanced standalone reminders keep their original monthly day")
check(standalonePlan[0].taskID == "reminder:7" && standalonePlan[0].body == "Mensagem", "Standalone notification opens its own reminder and preserves its message")
var cancelledStandalone = standaloneRecord; cancelledStandalone["status"] = .string("cancelled")
check(NativeStandaloneReminderPlan.build([cancelledStandalone], now: standaloneNow, preferences: .init()).isEmpty, "Cancelled standalone reminders are not scheduled")
print("2.8: task copies, exact shared payment status, partial and zero-value cards, standalone recurrence and cancellation passed.")

var incomeDraft = NativeIncomeDraft(month: "2027-01", record: ["amount": .number(3000), "version": .string("server-version")])
check(incomeDraft.baseAmount == "3000,00" && incomeDraft.extras.isEmpty && (try! incomeDraft.payload()).decimal("amount") == 3000, "Legacy income remains the principal without extras")
incomeDraft.extras = [NativeIncomeExtra(id: "extra-001", name: "Venda", amount: "250,10"), NativeIncomeExtra(id: "extra-002", name: "Troco", amount: "0,20")]
let namedIncome = try! incomeDraft.payload()
check(namedIncome.decimal("amount") == 3250.3 && namedIncome.decimal("baseAmount") == 3000 && namedIncome.text("version") == "server-version" && namedIncome.text("month") == "2027-01", "Extras sum exact cents and preserve server version and month")
incomeDraft.baseAmount = ""; incomeDraft.extras.removeFirst()
check((try! incomeDraft.payload()).decimal("amount") == 0.2, "Extras-only income and removing an entry do not retain its amount")
incomeDraft.extras[0].amount = "0"
check((try? incomeDraft.payload()) == nil, "An extra must have a positive amount")
incomeDraft.extras[0].amount = "0,20"; incomeDraft.extras[0].name = " "
check((try? incomeDraft.payload()) == nil, "An extra must be named")
incomeDraft.extras = [NativeIncomeExtra(id: "extra-001", name: "Venda", amount: "0,01")]; incomeDraft.baseAmount = "99999999,99"
check((try? incomeDraft.payload()) == nil, "Combined income respects the server maximum")
print("2.8.1: named income extras, exact cents, legacy principal, removal, validation, month and server version passed.")

func verifyReceiptImport() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("receipt")
    let pdf = Data("%PDF-1.4\nreceipt fixture\n".utf8)
    try pdf.write(to: file)
    let importedPDF = try SharedReceipt.readFile(at: file, suggestedName: "../Comprovante Caixa.pdf")
    check(importedPDF.name == "Comprovante Caixa.pdf" && importedPDF.type == "application/pdf" && importedPDF.data == pdf, "Shared PDF preserves its bytes and safe filename")
    try (pdf + Data(count: 2_097_152)).write(to: file)
    check((try? SharedReceipt.readFile(at: file, suggestedName: nil)) == nil, "Oversized shared PDF is rejected")
    let gif = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!
    try gif.write(to: file)
    let image = try SharedReceipt.readFile(at: file, suggestedName: "Imagem.gif")
    check(image.name == "Imagem.gif" && image.type == "image/gif" && image.data == gif, "Shared images within the limit preserve exact file bytes")
    try Data("not a receipt".utf8).write(to: file)
    check((try? SharedReceipt.readFile(at: file, suggestedName: "Invalid.pdf")) == nil, "An extension alone does not make an invalid file a receipt")
}
try! verifyReceiptImport()
print("Receipt import: exact PDF/image bytes, filename and file limits passed.")

let numberedChecklist = NativeTask(["title": .string("Presença"), "checklist": .array([
    .object(["id": .string("first"), "text": .string("Lucas"), "done": .bool(true)]),
    .object(["id": .string("second"), "text": .string("Maria"), "done": .bool(false)]),
    .object(["id": .string("third"), "text": .string("Adriano"), "done": .bool(true)]),
    .object(["id": .string("fourth"), "text": .string("João"), "done": .bool(false)])
])])
check(numberedChecklist.checklistReport == "Concluídos:\n1) Lucas\n3) Adriano\n\nPendentes:\n2) Maria\n4) João",
    "Copied checklists preserve the original number in each status group")
var categoryLayouts = NativeLayoutPreferences()
categoryLayouts.taskCategoryLayouts = ["12": "ledger", "13": "cards"]
categoryLayouts.expenseCategoryStyles = ["home": "compact"]
check(categoryLayouts.forTaskCategory("12").taskDetailDensity == "compact"
    && categoryLayouts.forTaskCategory("13").taskDetailLayout == "cards"
    && categoryLayouts.forTaskCategory("14").taskDetailLayout == "elegant", "Task detail layouts are isolated by category")
check(categoryLayouts.forExpenseCategory("home").cardStyle == "compact"
    && categoryLayouts.forExpenseCategory("card").cardStyle == "cards", "Expense card styles are isolated by type")
print("2.9.4: original checklist numbering and per-category layout passed.")

let privateTask = NativeTask(["id": .string("9"), "listId": .string("12"), "title": .string("Contrato"), "status": .string("todo"), "body": .string("Confidencial"), "amountCents": .number(1000), "checklist": .array([.object(["id": .string("child"), "text": .string("Pessoa"), "done": .bool(false)])])])
let protectedPreview = privateTask.protectedPreview
check(protectedPreview.title == "Contrato" && protectedPreview.id == privateTask.id && protectedPreview.checks.isEmpty
    && protectedPreview.fields.text("body").isEmpty && protectedPreview.fields["amountCents"] == nil,
    "Protected tasks remain identifiable in Tudo and hide every content preview")
let reminderExamples = [
    PlannedReminder(id: "a1", taskID: "a", title: "Pendente", body: "", date: Date(timeIntervalSince1970: 100)),
    PlannedReminder(id: "a2", taskID: "a", title: "Pendente", body: "", date: Date(timeIntervalSince1970: 200)),
    PlannedReminder(id: "b1", taskID: "b", title: "Pendente", body: "", date: Date(timeIntervalSince1970: 300), checkID: "b-check")
]
check(NativeReminderPlan.select(reminderExamples, limit: 2).map(\.id) == ["a1", "b1"], "Repeated alarms cannot occupy the entire queue ahead of another pending item")
print("2.10.0: protected task titles and fair reminder scheduling passed.")

var customLayout = NativeLayoutPreferences()
customLayout.taskItemLayouts = ["9":"compact"]
customLayout.taskCheckLayouts = ["9:child":"regular"]
customLayout.taskCompactTextScale = 1.15;customLayout.taskCompactNumbers = true
let compactTask = customLayout.forTask(privateTask)
check(compactTask.taskDetailLayout == "compact" && compactTask.taskDetailMetadata && compactTask.taskDetailNumbers && compactTask.textScale == 1.15,"A task uses the configured compact template and always shows the date")
check(compactTask.forCheck(privateTask.checks[0],taskID:"9").taskDetailLayout == "elegant","An individual subtask can override the compact task")
var unchanged = privateTask;unchanged.fields["id"] = .string("10")
check(customLayout.forTask(unchanged).taskDetailLayout == "elegant","Choosing compact does not affect other tasks")
customLayout.cardColumns = 4;customLayout.taskShowTags = false
customLayout.resetArea("expenses")
check(customLayout.cardColumns == 3 && !customLayout.taskShowTags && customLayout.taskItemLayouts["9"] == "compact","Restoring Expenses preserves Tasks and individual choices")
customLayout.resetArea("task")
check(customLayout.taskCompactTextScale == 1 && customLayout.taskItemLayouts["9"] == "compact","Restoring the compact template preserves where it is applied")
check(NativeRepeatLabel.title(["frequency":.string("monthly"),"interval":.number(6)]) == "A cada 6 meses" && NativeRepeatLabel.title(["frequency":.string("monthly"),"interval":.number(12)]) == "A cada 12 meses","Repeat labels preserve six- and twelve-month intervals")
print("2.12.0: reusable compact layouts, individual overrides, scoped reset and recurrence labels passed.")

let financing119 = try! NativeFinancingModel.make(rate: "20,98", amount: "3090,08", firstDue: NativeFinancingModel.date("2026-08-12")!, count: "60", paid: "1-6,55-60")
let financing119Rows = financing119.objects("installments")
check(NativeFinancingModel.quote(financing119Rows[6], on: "2026-12-15", rate: 20.98)?.payable == 299512, "Financing installment 7 matches statement")
check(NativeFinancingModel.quote(financing119Rows[6], on: "2026-12-22", rate: 20.98)?.payable == 300623, "Financing future date uses calendar days")
check(financing119Rows.reduce(0) { $0 + (NativeFinancingModel.quote($1, on: "2026-12-15", rate: 20.98)?.payable ?? 0) } == 10100256, "Financing 48 open installments match payoff total")
check(NativeFinancingModel.quote(financing119Rows[6], on: "2027-02-13", rate: 20.98) == nil && NativeFinancingModel.quote(financing119Rows[59], on: "2026-12-15", rate: 20.98) == nil, "Paid and overdue installments are not selectable")
var financing119Local = NativeTask(["id": .string("financing-fixture"), "title": .string("Carro"), "financing": .object(financing119)])
let financing119Base = NativeTask(["id": .string("financing-fixture"), "title": .string("Carro")])
check(NativeTaskMerge(local: financing119Local, base: financing119Base, remote: financing119Base).task.fields["financing"] == .object(financing119), "Financing model participates in task save reconciliation")
print("1.1.19: embedded task financing, annual/day discount, paid/overdue exclusion and task reconciliation passed.")

check((try? NativeInvoiceFile.format(Data("%PDF-1.7".utf8), name: "invoice.pdf")) == "pdf", "PDF invoice remains accepted")
check((try? NativeInvoiceFile.format(Data("date,title,amount\n2026-12-15,Loja,12.50".utf8), name: "invoice.CSV")) == "csv", "CSV invoice accepted")
check((try? NativeInvoiceFile.format(Data("<OFX>".utf8), name: "invoice.ofx")) == "ofx", "OFX invoice accepted")
do { _ = try NativeInvoiceFile.format(Data("wrong".utf8), name: "invoice.pdf"); check(false, "Invalid file rejected") } catch { }
print("1.1.20: PDF, CSV and OFX file routing passed.")

do {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
    defer { try? FileManager.default.removeItem(at: temporary) }
    try Data("date,title,amount\n2026-12-15,Loja,12.50".utf8).write(to: temporary)
    let invoice = try SharedReceipt.readFile(at: temporary, suggestedName: "invoice.csv", pdfLimit: SharedReceipt.invoiceMaxBytes)
    check(invoice.type == "text/csv" && invoice.name == "invoice.csv", "Share sheet routes CSV to invoice flow")
    check((try? SharedReceipt.readFile(at: temporary, suggestedName: "invoice.csv")) == nil, "CSV is not accepted as a task receipt")
} catch { fatalError("CSV sharing: \(error)") }

let financing121Paid = try NativeFinancingModel.settingPaid(financing119, number: 7, paid: true)
check(financing121Paid.objects("installments")[6].flag("paid"), "Installment 7 marked paid")
check(NativeFinancingModel.quote(financing121Paid.objects("installments")[6], on: "2026-12-17", rate: 20.98) == nil, "Real paid installments leave simulation")
check((try? NativeFinancingModel.settingPaid(financing121Paid, number: 7, paid: false)) == financing119, "Undo preserves the complete contract")
check(financing121Paid.objects("installments")[7] == financing119.objects("installments")[7], "Paying one installment preserves next installment")
print("1.1.21: real installment payment, undo, simulation exclusion and contract preservation passed.")
