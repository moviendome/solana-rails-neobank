# frozen_string_literal: true

# One attempted period of a RecurringPayment.
#
# Creating this row IS the tick's idempotency claim: the unique index on
# (recurring_payment_id, period_index) guarantees at most one execution —
# and therefore at most one SDP transfer — per period. A duplicate tick's
# INSERT raises ActiveRecord::RecordNotUnique and the tick aborts silently.
class RecurringExecution < ApplicationRecord
  belongs_to :recurring_payment

  enum :status, { pending: "pending", confirmed: "confirmed", failed: "failed" }, default: "pending"

  validates :period_index, presence: true
end
