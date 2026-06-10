# frozen_string_literal: true

require "bigdecimal"

# A standing order: pay <recipient> <amount> SOL every <interval_seconds>.
#
# Recurrence is Rails-scheduled (KTD1): a Solid Queue recurring task scans
# due schedules and enqueues one RecurringTickJob per schedule. Periods are
# anchored to created_at — period_index(t) = how many whole intervals have
# elapsed since creation — so a delayed tick still lands in the right period
# and a duplicate tick collides on the (schedule, period) unique index.
#
# Lifecycle: active → paused (3 consecutive failures, resumable) | cancelled
# (terminal — an in-flight execution may still complete).
class RecurringPayment < ApplicationRecord
  # Real schedules are hourly at the fastest. The demo flag drops the floor
  # to seconds-scale so a "rent" schedule visibly fires twice on camera.
  MIN_INTERVAL_SECONDS = 3600
  DEMO_MIN_INTERVAL_SECONDS = 10
  MAX_CONSECUTIVE_FAILURES = 3

  belongs_to :user
  belongs_to :recipient, class_name: "User"
  has_many :executions, class_name: "RecurringExecution", dependent: :destroy

  enum :status, { active: "active", paused: "paused", cancelled: "cancelled" }, default: "active"

  validates :interval_seconds, presence: true, numericality: { only_integer: true }
  # on: :create — the minimum depends on the DEMO_FAST_INTERVALS flag, and a
  # schedule created under the flag must remain updatable (cancel, resume,
  # advance next_run_at) after a restart without it.
  validate :interval_meets_minimum, on: :create
  validate :amount_is_a_positive_decimal
  validate :recipient_is_payable, on: :create

  before_create { self.next_run_at ||= Time.current + interval_seconds.seconds }

  scope :due, -> { active.where(next_run_at: ..Time.current) }

  # True when seconds-scale intervals are allowed (camera demo only).
  # NOTE: config.x auto-vivifies unset keys to a truthy empty OrderedOptions,
  # so the flag must be compared explicitly, never just truthiness-checked.
  def self.demo_fast_intervals?
    return true if ENV["DEMO_FAST_INTERVALS"] == "1"

    flag = Rails.configuration.x.demo_fast_intervals
    flag == true || flag == "1"
  end

  def self.minimum_interval_seconds
    demo_fast_intervals? ? DEMO_MIN_INTERVAL_SECONDS : MIN_INTERVAL_SECONDS
  end

  # How many whole intervals have elapsed since creation. The tick claims
  # this number as its execution's period_index.
  def period_index(at = Time.current)
    ((at - created_at) / interval_seconds).to_i
  end

  # The period boundary after `period` — where next_run_at points once the
  # period has been handled (confirmed OR failed; failures don't retry
  # within their period, KTD6).
  def boundary_after(period)
    created_at + ((period + 1) * interval_seconds).seconds
  end

  # Uses the loaded association when available so an index page with
  # includes(:executions) never fires a per-row query.
  def last_execution
    if executions.loaded?
      executions.max_by(&:period_index)
    else
      executions.order(:period_index).last
    end
  end

  # "every 30 seconds", "every hour", "every 2 days"
  def humanized_interval
    parts = ActiveSupport::Duration.build(interval_seconds).parts
    text = parts.map { |unit, count| count == 1 ? unit.to_s.singularize : "#{count} #{unit}" }.join(", ")
    "every #{text}"
  end

  private

  def interval_meets_minimum
    return if interval_seconds.blank?
    minimum = self.class.minimum_interval_seconds
    return if interval_seconds.to_i >= minimum

    errors.add(:interval_seconds, "must be at least #{ActiveSupport::Duration.build(minimum).inspect}")
  end

  def amount_is_a_positive_decimal
    parsed = BigDecimal(amount.to_s)
    errors.add(:amount, "must be greater than zero") unless parsed.positive?
  rescue ArgumentError, TypeError
    errors.add(:amount, "must be a number")
  end

  def recipient_is_payable
    return if recipient.nil? # belongs_to presence already covers this

    if recipient == user
      errors.add(:recipient, "can't be yourself")
    elsif !recipient.wallet_ready?
      errors.add(:recipient, "doesn't have a ready wallet yet")
    end
  end
end
