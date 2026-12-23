import Fluent

/// True when an error is a database constraint violation (e.g. a unique index
/// rejecting a duplicate insert). Used by check-then-insert toggles (likes,
/// votes, saves): losing that race just means the row already exists, which is
/// the state the caller wanted — never a 500.
func isConstraintViolation(_ error: any Error) -> Bool {
    (error as? any DatabaseError)?.isConstraintFailure ?? false
}
