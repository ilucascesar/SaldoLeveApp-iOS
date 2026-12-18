import Foundation

@main struct SyncTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) { if !condition() { fatalError(message) } }
    @MainActor static func main() async throws {
        check(NativeRequestError.isCancellation(CancellationError()) && NativeRequestError.isCancellation(URLError(.cancelled)), "Cancelled reads are not connectivity failures")
        check(!NativeRequestError.isCancellation(URLError(.notConnectedToInternet)) && !NativeRequestError.isCancellation(URLError(.timedOut)), "Genuine connectivity errors remain errors")
        let base = NativeTask(["id": .string("1"), "listId": .string("1"), "title": .string("Carro"), "body": .string("Notas"), "revision": .number(1), "cycleNumber": .number(1), "status": .string("todo"), "checklist": .array([
            .object(["id": .string("a"), "text": .string("Parcela 1"), "done": .bool(false), "amountCents": .number(100000), "paidAmountCents": .null, "completedCount": .number(0)])])])
        var local = base; local.fields["title"] = .string("Meu carro")
        var remote = base; remote.fields["body"] = .string("Notas atualizadas na web"); remote.fields["revision"] = .number(2)
        let merged = NativeTaskMerge(local: local, base: base, remote: remote)
        check(merged.conflicts.isEmpty && merged.task.revision == 2 && merged.task.title == "Meu carro" && merged.task.fields.text("body") == "Notas atualizadas na web", "Stale drafts adopt the latest revision and retain disjoint edits")
        var overlap = remote; overlap.fields["title"] = .string("Carro na web")
        let conflict = NativeTaskMerge(local: local, base: base, remote: overlap)
        check(conflict.conflicts.count == 1 && conflict.task.title == local.title, "Same-field edits remain in the draft for explicit review")
        check(conflict.conflicts[0].takingRemote(in: conflict.task).title == overlap.title, "Choosing the account value resolves only that field")
        let legacy = NativeTaskMerge(local: local, base: nil, remote: remote)
        check(!legacy.conflicts.isEmpty && legacy.task.revision == 2 && legacy.task.title == local.title, "Legacy drafts with no ancestor require a review instead of silently overwriting")

        var remoteAdded = remote
        var serverChecks = remoteAdded.checks.map(\.fields)
        serverChecks[0]["done"] = .bool(true); serverChecks[0]["paidAmountCents"] = .number(65000); serverChecks[0]["completedCount"] = .number(1)
        serverChecks.append(["id": .string("b"), "text": .string("Nova na web"), "done": .bool(false)])
        remoteAdded.fields["checklist"] = .array(serverChecks.map(JSONValue.object))
        var typed = base; var typedChecks = typed.checks.map(\.fields); typedChecks[0]["text"] = .string("Nome no iPhone")
        typed.fields["checklist"] = .array(typedChecks.map(JSONValue.object))
        let duringWrite = NativeTaskMerge(local: typed, base: base, remote: remoteAdded)
        check(duringWrite.conflicts.isEmpty && duringWrite.task.checks.count == 2 && duringWrite.task.checks[0].title == "Nome no iPhone" && duringWrite.task.checks[0].done && duringWrite.task.checks[0].fields.integer("paidAmountCents") == 65000 && duringWrite.task.checks[0].fields.integer("completedCount") == 1, "Typing cannot remove remote additions, payments or history metadata")
        var payment = base; var paidChecks = payment.checks.map(\.fields); paidChecks[0]["done"] = .bool(true); paidChecks[0]["paidAmountCents"] = .number(60000)
        payment.fields["checklist"] = .array(paidChecks.map(JSONValue.object))
        let competingPayment = NativeTaskMerge(local: payment, base: base, remote: remoteAdded)
        check(competingPayment.conflicts.contains { $0.key == "paidAmountCents" }, "Competing payments cannot be merged silently")
        var newCycle = remote; newCycle.fields["cycleNumber"] = .number(2)
        let stalePayment = NativeTaskMerge(local: payment, base: base, remote: newCycle)
        check(!stalePayment.conflicts.isEmpty && stalePayment.task.fields.integer("cycleNumber") == 2, "A stale payment cannot be applied to another monthly cycle automatically")
        var deleted = remote; deleted.fields["checklist"] = .array([])
        check(!NativeTaskMerge(local: typed, base: base, remote: deleted).conflicts.isEmpty, "Editing a remotely deleted subtask needs review")
        check(NativeTaskMerge(local: base, base: base, remote: deleted).task.checks.isEmpty, "Unchanged drafts follow remote deletion")
        var localDeleted = base; localDeleted.fields["checklist"] = .array([])
        check(!NativeTaskMerge(local: localDeleted, base: base, remote: remoteAdded).conflicts.isEmpty, "Local deletion cannot erase a new remote payment without review")

        var writes = 0
        do {
            _ = try await NativeTaskSync.save(local, base: base, write: { _ in writes += 1; throw NativeFailure("Conflict", status: 409) }, read: { remote })
            fatalError("Stale local content was replayed over server data")
        } catch {
            check(writes == 1 && (error as? NativeTaskSaveIssue)?.remote == remote, "Even disjoint stale edits must yield to the server without a second POST")
        }
        writes = 0
        do {
            _ = try await NativeTaskSync.save(local, base: base, write: { _ in writes += 1; throw NativeFailure("Conflict", status: 409) }, read: { overlap })
            fatalError("Overlapping stale edit was accepted")
        } catch { check(writes == 1 && (error as? NativeTaskSaveIssue)?.remote == overlap, "Server version is returned for display without a local draft or replay") }
        writes = 0
        var persistedPayment = payment; persistedPayment.fields["revision"] = .number(2)
        let acknowledged = try await NativeTaskSync.save(payment, base: base, write: { _ in writes += 1; throw URLError(.timedOut) }, read: { persistedPayment })
        check(writes == 1 && acknowledged.canonical == persistedPayment, "A timed-out payment already persisted is acknowledged without a second POST")
        writes = 0
        do {
            _ = try await NativeTaskSync.save(payment, base: base, write: { _ in writes += 1; throw URLError(.timedOut) }, read: { base })
            fatalError("Unconfirmed payment accepted")
        } catch { check(writes == 1, "An ambiguous payment is never replayed automatically") }
        writes = 0
        do {
            _ = try await NativeTaskSync.save(payment, base: base, write: { _ in writes += 1; throw NativeFailure("Conflict", status: 409) }, read: { remoteAdded })
            fatalError("Conflicting payment replayed")
        } catch { check(writes == 1, "Another device's payment requires review") }
        // Several checks and text edits remain together until the explicit save.
        var batch = base
        batch.fields["body"] = .string("Texto editado no meio: pão 🍞 e café, sem perder o final.")
        batch.fields["checklist"] = .array([
            .object(["id":.string("a"),"text":.string("Primeiro item"),"done":.bool(true)]),
            .object(["id":.string("b"),"text":.string("Segundo item"),"done":.bool(true)]),
            .object(["id":.string("c"),"text":.string("Terceiro item"),"done":.bool(false)])])
        batch.fields["financing"] = .object(["annualRatePercent":.number(20.98),"dayBasis":.number(360),"installments":.array((1...8).map { number in
            .object(["number":.number(Double(number)),"dueDate":.string(String(format: "2027-%02d-12", number)),"amountCents":.number(309008),"paid":.bool(true)])
        })])
        writes = 0
        let savedBatch = try await NativeTaskSync.save(batch, base: base, write: { submitted in
            writes += 1
            var confirmed = submitted; confirmed.fields["revision"] = .number(2)
            return confirmed
        }, read: { fatalError("A confirmed write needs no earlier cached read") })
        check(writes == 1 && savedBatch.canonical.checks[0].done && savedBatch.canonical.checks[1].done && !savedBatch.canonical.checks[2].done, "One explicit save confirms all marked items")
        let savedInstallments = savedBatch.canonical.fields["financing"]?.object.objects("installments") ?? []
        check(savedInstallments.count == 8 && savedInstallments.allSatisfy({ $0.flag("paid") }), "Successive installment marks are saved together")
        check(savedBatch.canonical.fields.text("body") == batch.fields.text("body") && !base.checks[0].done, "Text edits and the original confirmed copy remain separate")
        var afterSave = savedBatch.canonical
        var nextChecks = afterSave.checks.map(\.fields); nextChecks[2]["done"] = .bool(true)
        afterSave.fields["checklist"] = .array(nextChecks.map(JSONValue.object))
        let continuation = NativeTaskMerge(local: afterSave, base: savedBatch.canonical, remote: savedBatch.canonical)
        check(continuation.conflicts.isEmpty && continuation.task.checks.allSatisfy(\.done), "A subsequent check does not erase the marks already confirmed")
        print("1.1.23: explicit batch save, successive check and financing marks, text edits and confirmed readback passed.")
        // An acknowledgement of write A must retain edit B made while A was in flight.
        var sent = base; sent.fields["title"] = .string("comprar pão ")
        var sentChecks = sent.checks.map(\.fields); sentChecks[0]["text"] = .string("item editado "); sentChecks[0]["done"] = .bool(true)
        sent.fields["checklist"] = .array(sentChecks.map(JSONValue.object))
        var answer = sent; answer.fields["title"] = .string("Comprar pão"); answer.fields["revision"] = .number(2)
        var answerChecks = answer.checks.map(\.fields); answerChecks[0]["text"] = .string("Item editado")
        answer.fields["checklist"] = .array(answerChecks.map(JSONValue.object))
        var whileWriting = sent; whileWriting.fields["body"] = .string("Continuei digitando 🍞 sem parar")
        var continuedChecks = whileWriting.checks.map(\.fields); continuedChecks.append(["id":.string("b"),"text":.string("segundo item"),"done":.bool(true)])
        whileWriting.fields["checklist"] = .array(continuedChecks.map(JSONValue.object))
        let ack = NativeTaskAcknowledgement(current: whileWriting, submitted: sent, canonical: answer)
        check(ack.conflicts.isEmpty && ack.task.title == "comprar pão " && ack.task.checks[0].title == "item editado ", "Acknowledgement does not replace text under the cursor")
        check(ack.task.checks.count == 2 && ack.task.checks.allSatisfy(\.done) && ack.task.fields.text("body") == whileWriting.fields.text("body"), "New check and text survive the in-flight response")
        check(ack.task != ack.confirmedPresentation && ack.confirmedPresentation.revision == 2, "Unsent changes remain pending at the latest server revision")
        var secondAnswer = ack.task; secondAnswer.fields["revision"] = .number(3)
        let secondAck = NativeTaskAcknowledgement(current: ack.task, submitted: ack.task, canonical: secondAnswer)
        check(secondAck.conflicts.isEmpty && secondAck.task == secondAck.confirmedPresentation, "The subsequent acknowledgement clears only confirmed changes")
        var otherDevice = answer; otherDevice.fields["title"] = .string("Uma mudança real em outro aparelho")
        let rejected = NativeTaskAcknowledgement(current: whileWriting, submitted: sent, canonical: otherDevice)
        check(rejected.task.title != whileWriting.title || !rejected.conflicts.isEmpty, "A different server title is never treated as formatting")
        check(NativeEditorSyncState.resolve(online:true,ready:true,pending:false,writing:false,failed:false) == .synced, "Green means fully confirmed and online")
        check(NativeEditorSyncState.resolve(online:true,ready:true,pending:true,writing:false,failed:false) == .pending, "Pending edits stay grey")
        check(NativeEditorSyncState.resolve(online:true,ready:true,pending:false,writing:true,failed:false) == .pending, "An in-flight write is not green")
        check(NativeEditorSyncState.resolve(online:false,ready:true,pending:false,writing:false,failed:false) == .error, "Offline is never green")
        check(NativeEditorSyncState.resolve(online:true,ready:false,pending:false,writing:false,failed:false) == .pending, "A connection that is still being checked is not green")
        check(NativeEditorSyncState.resolve(online:true,ready:true,pending:false,writing:false,failed:true) == .error, "An unconfirmed save remains red")
        print("1.1.24: ghost acknowledgement, typing and checks during writes, server authority and truthful icon states passed.")
        print("Task sync: server authority, no stale-write replay, payment readback, history and cycle protection passed.")
    }
}
