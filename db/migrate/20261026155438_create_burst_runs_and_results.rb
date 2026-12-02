class CreateBurstRunsAndResults < ActiveRecord::Migration[8.1]
  def change
    create_table :burst_runs do |t|
      t.string :batch_id, null: false
      t.string :event_type, null: false
      t.integer :requested_count, null: false
      t.integer :concurrency, null: false, default: 5
      t.integer :interval_ms, null: false, default: 0
      t.string :status, null: false, default: "running"
      t.integer :accepted_count, null: false, default: 0
      t.integer :duplicate_count, null: false, default: 0
      t.integer :rejected_count, null: false, default: 0
      t.integer :failed_count, null: false, default: 0
      t.datetime :started_at
      t.datetime :completed_at

      t.timestamps
    end
    add_index :burst_runs, :created_at

    create_table :burst_event_results do |t|
      t.references :burst_run, null: false, foreign_key: true, index: true
      t.integer :sequence, null: false
      t.string :idempotency_key, null: false
      t.string :outcome, null: false
      t.integer :status_code
      t.string :hookyard_event_id
      t.string :error_message
      t.integer :duration_ms
      t.datetime :sent_at
      t.datetime :completed_at

      t.timestamps
    end
    add_index :burst_event_results, [:burst_run_id, :sequence]
  end
end
