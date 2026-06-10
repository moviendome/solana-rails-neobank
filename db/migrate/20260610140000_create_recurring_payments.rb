class CreateRecurringPayments < ActiveRecord::Migration[8.1]
  def change
    create_table :recurring_payments do |t|
      t.references :user, null: false, foreign_key: true
      t.references :recipient, null: false, foreign_key: { to_table: :users }
      t.string :amount, null: false # decimal string, same convention as transfers (KTD3)
      t.integer :interval_seconds, null: false
      t.string :status, null: false, default: "active" # active | paused | cancelled
      t.integer :consecutive_failures, null: false, default: 0
      t.datetime :next_run_at

      t.timestamps
    end

    # The dispatcher scans for due schedules: status = active AND next_run_at <= now.
    add_index :recurring_payments, [ :status, :next_run_at ]
  end
end
