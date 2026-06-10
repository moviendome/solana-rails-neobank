# frozen_string_literal: true

# Solid Queue's recurring task (config/recurring.yml) runs this every ~10s.
# It only fans out: one RecurringTickJob per due schedule. All integrity
# (claiming, cancel race, pause) lives in the tick — double-dispatching the
# same schedule is harmless by design.
class DispatchDueRecurringPaymentsJob < ApplicationJob
  queue_as :default

  def perform
    RecurringPayment.due.find_each do |schedule|
      RecurringTickJob.perform_later(schedule)
    end
  end
end
