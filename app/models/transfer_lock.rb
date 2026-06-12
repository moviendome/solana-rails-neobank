# frozen_string_literal: true

# Per-user in-flight transfer guard (KTD6).
#
# SDP has no idempotency key and confirms transfers synchronously, so two
# concurrent sends from the same user could double-spend. The lock is a
# timestamp column on users acquired with a single atomic UPDATE ... WHERE,
# so two racing requests can never both pass — exactly one row update wins.
#
# A lock older than STALE_AFTER is treated as abandoned (crashed request)
# and may be re-acquired; a healthy transfer round-trip takes seconds. The
# timestamp doubles as the release token: release only clears the lock when
# the column still holds the token this caller wrote, so a slow request can
# never release a lock that was re-acquired after going stale.
class TransferLock
  STALE_AFTER = 2.minutes

  # The token (the timestamp written) if this call took the lock, nil
  # otherwise. Atomic: the WHERE clause guards against an existing fresh
  # lock, and update_all reports how many rows matched.
  def self.acquire(user)
    token = Time.current
    rows = User.where(id: user.id)
               .where("transfer_in_flight_at IS NULL OR transfer_in_flight_at < ?", STALE_AFTER.ago)
               .update_all(transfer_in_flight_at: token)
    rows == 1 ? token : nil
  end

  # Clears the lock only if it still carries `token` — a no-op when another
  # request has re-acquired it since.
  def self.release(user, token)
    User.where(id: user.id, transfer_in_flight_at: token).update_all(transfer_in_flight_at: nil)
  end
end
