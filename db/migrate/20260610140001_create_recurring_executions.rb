class CreateRecurringExecutions < ActiveRecord::Migration[8.1]
  def change
    create_table :recurring_executions do |t|
      t.references :recurring_payment, null: false, foreign_key: true
      t.integer :period_index, null: false
      t.string :status, null: false, default: "pending" # pending | confirmed | failed
      t.string :signature
      t.string :error_message
      t.datetime :executed_at

      t.timestamps
    end

    # THE idempotency mechanism for recurring ticks (KTD6): a tick claims its
    # period by inserting this row; a duplicate tick for the same period hits
    # this unique index and aborts before any SDP call.
    add_index :recurring_executions, [ :recurring_payment_id, :period_index ],
              unique: true, name: "index_recurring_executions_on_payment_and_period"

    # Activity-feed labeling looks executions up by signature.
    add_index :recurring_executions, :signature
  end
end
