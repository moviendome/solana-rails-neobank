# frozen_string_literal: true

# Standing orders: create, list, cancel, resume. Execution itself lives in
# RecurringTickJob (Solid Queue recurring scan → dispatch → tick).
class RecurringPaymentsController < ApplicationController
  before_action :require_ready_wallet
  before_action :set_schedule, only: %i[cancel resume]

  def index
    @schedules = Current.user.recurring_payments
                        .includes(:recipient, :executions)
                        .order(created_at: :desc)
    @paused = @schedules.select(&:paused?)
  end

  def new
    @schedule = Current.user.recurring_payments.build
    @recipients = recipients
    @interval_options = interval_options
  end

  def create
    @schedule = Current.user.recurring_payments.build(
      recipient: User.find_by(id: params[:recipient_id]),
      amount: params[:amount],
      interval_seconds: params[:interval_seconds]
    )

    if @schedule.save
      redirect_to recurring_payments_path,
        notice: "Recurring payment set up — first payment fires #{helpers.time_ago_in_words(@schedule.next_run_at)} from now."
    else
      @recipients = recipients
      @interval_options = interval_options
      render :new, status: :unprocessable_entity
    end
  end

  def cancel
    if @schedule.cancelled?
      redirect_to recurring_payments_path, alert: "That schedule is already cancelled."
    else
      @schedule.update!(status: "cancelled")
      redirect_to recurring_payments_path,
        notice: "Recurring payment cancelled — any in-progress payment will still complete."
    end
  end

  def resume
    if @schedule.paused?
      @schedule.update!(
        status: "active",
        consecutive_failures: 0,
        next_run_at: @schedule.boundary_after(@schedule.period_index)
      )
      redirect_to recurring_payments_path, notice: "Recurring payment resumed."
    else
      redirect_to recurring_payments_path, alert: "Only a paused schedule can be resumed."
    end
  end

  private

  def set_schedule
    @schedule = Current.user.recurring_payments.find(params[:id])
  end

  def require_ready_wallet
    return if Current.user.wallet_ready?

    redirect_to root_path, alert: "Your wallet is still being set up — try again in a moment."
  end

  # Everyone you can pay: other users whose custody wallet is provisioned.
  def recipients
    User.where.not(id: Current.user.id)
        .where.not(sdp_wallet_id: [ nil, "" ])
        .where.not(wallet_address: [ nil, "" ])
        .order(:name)
  end

  # [label, seconds] pairs for the interval picker. Seconds-scale options
  # only exist behind the demo flag (so "rent" can fire twice on camera).
  def interval_options
    options = []
    if RecurringPayment.demo_fast_intervals?
      options += [ [ "Every 10 seconds (demo)", 10 ], [ "Every 30 seconds (demo)", 30 ], [ "Every minute (demo)", 60 ] ]
    end
    options + [ [ "Every hour", 3600 ], [ "Every day", 86_400 ], [ "Every week", 604_800 ], [ "Every 30 days", 2_592_000 ] ]
  end
end
