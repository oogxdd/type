import Foundation
import Testing
@testable import TypeDomain

private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

@Test func editsDebounceAndAreCappedByTheFirstEdit() {
    let policy = SyncPolicy()
    var pending = policy.next(nil, .edit, at: t0)
    #expect(pending == PendingSync(due: t0 + 45, firstEdit: t0, urgent: false))
    pending = policy.next(pending, .edit, at: t0 + 30)
    #expect(pending.due == t0 + 75)
    pending = policy.next(pending, .edit, at: t0 + 170)
    #expect(pending.due == t0 + 180)
    #expect(pending.firstEdit == t0)
}

@Test func editsNeverPostponeAnUrgentSync() {
    let policy = SyncPolicy()
    var pending = policy.next(nil, .action, at: t0)
    #expect(pending == PendingSync(due: t0 + 1.5, firstEdit: nil, urgent: true))
    pending = policy.next(pending, .edit, at: t0 + 1)
    #expect(pending.due == t0 + 1.5)
    #expect(pending.urgent)
    pending = policy.next(pending, .now, at: t0 + 1.2)
    #expect(pending.due == t0 + 1.2)
    // A later action does not move an earlier deadline either.
    pending = policy.next(pending, .action, at: t0 + 1.3)
    #expect(pending.due == t0 + 1.2)
}

@Test func retriesBackOffThenSettle() {
    let policy = SyncPolicy()
    #expect((1...8).map(policy.retryDelay) == [2, 5, 10, 30, 60, 300, 300, 300])
    #expect(policy.retryDelay(after: 0) == 2)
}
