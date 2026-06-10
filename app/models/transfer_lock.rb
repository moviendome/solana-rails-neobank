# frozen_string_literal: true

# Per-user in-flight transfer guard (KTD6).
#
# SDP has no idempotency key and confirms transfers synchronously, so two
# concurrent sends from the same user could double-spend. The lock is a
# timestamp column on users acquired with a single atomic UPDATE ... WHERE,
# so two racing requests can never both pass — exactly one row update wins.
#
# A lock older than STALE_AFTER is treated as abandoned (crashed request)
# and may be re-acquired; a healthy transfer round-trip takes seconds.
class TransferLock
  STALE_AFTER = 2.minutes

  # True if this call took the lock. Atomic: the WHERE clause guards against
  # an existing fresh lock, and update_all reports how many rows matched.
  def self.acquire(user)
    User.where(id: user.id)
        .where("transfer_in_flight_at IS NULL OR transfer_in_flight_at < ?", STALE_AFTER.ago)
        .update_all(transfer_in_flight_at: Time.current) == 1
  end

  def self.release(user)
    User.where(id: user.id).update_all(transfer_in_flight_at: nil)
  end

  def self.held?(user)
    timestamp = User.where(id: user.id).pick(:transfer_in_flight_at)
    timestamp.present? && timestamp >= STALE_AFTER.ago
  end
end
