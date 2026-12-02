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

ActiveRecord::Schema[8.1].define(version: 2026_10_26_155455) do
  create_table "burst_event_results", force: :cascade do |t|
    t.integer "burst_run_id", null: false
    t.integer "sequence", null: false
    t.string "idempotency_key", null: false
    t.string "outcome", null: false
    t.integer "status_code"
    t.string "hookyard_event_id"
    t.string "error_message"
    t.integer "duration_ms"
    t.datetime "sent_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["burst_run_id", "sequence"], name: "index_burst_event_results_on_burst_run_id_and_sequence"
    t.index ["burst_run_id"], name: "index_burst_event_results_on_burst_run_id"
  end

  create_table "burst_runs", force: :cascade do |t|
    t.string "batch_id", null: false
    t.string "event_type", null: false
    t.integer "requested_count", null: false
    t.integer "concurrency", default: 5, null: false
    t.integer "interval_ms", default: 0, null: false
    t.string "status", default: "running", null: false
    t.integer "accepted_count", default: 0, null: false
    t.integer "duplicate_count", default: 0, null: false
    t.integer "rejected_count", default: 0, null: false
    t.integer "failed_count", default: 0, null: false
    t.datetime "started_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_burst_runs_on_created_at"
  end

  create_table "received_webhooks", force: :cascade do |t|
    t.string "request_id"
    t.string "webhook_id"
    t.string "event_type"
    t.text "headers"
    t.text "body"
    t.datetime "received_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "verification_status"
    t.text "verification_error"
    t.integer "response_status"
    t.string "receiver_path"
    t.integer "delay_seconds", default: 0
    t.integer "scenario_step"
    t.index ["receiver_path"], name: "index_received_webhooks_on_receiver_path"
  end

  create_table "receiver_settings", force: :cascade do |t|
    t.string "response_mode", default: "200", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "route_key", default: "default", null: false
    t.integer "status_code", default: 200, null: false
    t.integer "delay_seconds", default: 0, null: false
    t.text "response_body"
    t.string "scenario_mode", default: "static", null: false
    t.integer "scenario_threshold", default: 2, null: false
    t.integer "request_count", default: 0, null: false
    t.text "sequence_steps", default: "[]", null: false
    t.integer "sequence_index", default: 0, null: false
    t.index ["route_key"], name: "index_receiver_settings_on_route_key", unique: true
  end

  add_foreign_key "burst_event_results", "burst_runs"
end
