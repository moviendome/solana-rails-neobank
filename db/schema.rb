# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_06_12_000002) do
  create_table "recurring_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "error_message"
    t.datetime "executed_at"
    t.integer "period_index", null: false
    t.integer "recurring_payment_id", null: false
    t.string "signature"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["recurring_payment_id", "period_index"], name: "index_recurring_executions_on_payment_and_period", unique: true
    t.index ["recurring_payment_id"], name: "index_recurring_executions_on_recurring_payment_id"
    t.index ["signature"], name: "index_recurring_executions_on_signature"
  end

  create_table "recurring_payments", force: :cascade do |t|
    t.string "amount", null: false
    t.integer "consecutive_failures", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "interval_seconds", null: false
    t.datetime "next_run_at"
    t.integer "recipient_id", null: false
    t.string "status", default: "active", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["recipient_id"], name: "index_recurring_payments_on_recipient_id"
    t.index ["status", "next_run_at"], name: "index_recurring_payments_on_status_and_next_run_at"
    t.index ["user_id"], name: "index_recurring_payments_on_user_id"
  end

  create_table "sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "ip_address"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "solrengine_sdp_transfers", force: :cascade do |t|
    t.string "amount", null: false
    t.datetime "created_at", null: false
    t.string "destination", null: false
    t.string "memo"
    t.string "memo_token", null: false
    t.string "sdp_error"
    t.string "sdp_status"
    t.string "sdp_transfer_id"
    t.datetime "settled_at"
    t.string "signature"
    t.string "source_wallet_id", null: false
    t.string "status", default: "processing", null: false
    t.datetime "submitted_at"
    t.string "token", default: "SOL", null: false
    t.datetime "updated_at", null: false
    t.index ["memo_token"], name: "index_solrengine_sdp_transfers_on_memo_token", unique: true
    t.index ["status"], name: "index_solrengine_sdp_transfers_on_status"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email_address", null: false
    t.string "name"
    t.string "password_digest", null: false
    t.string "sdp_provisioning_error"
    t.string "sdp_provisioning_state", default: "pending", null: false
    t.string "sdp_wallet_id"
    t.datetime "transfer_in_flight_at"
    t.datetime "updated_at", null: false
    t.string "wallet_address"
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
    t.index ["sdp_provisioning_state"], name: "index_users_on_sdp_provisioning_state"
  end

  add_foreign_key "recurring_executions", "recurring_payments"
  add_foreign_key "recurring_payments", "users"
  add_foreign_key "recurring_payments", "users", column: "recipient_id"
  add_foreign_key "sessions", "users"
end
