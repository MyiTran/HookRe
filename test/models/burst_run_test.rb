require "test_helper"

class BurstRunTest < ActiveSupport::TestCase
  test "burst run and results persist in database and survive reload" do
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 5,
      concurrency: 2,
      interval_ms: 10,
      status: "completed",
      accepted_count: 5,
      started_at: 10.seconds.ago,
      completed_at: 5.seconds.ago
    )

    result = BurstEventResult.create!(
      burst_run: run,
      sequence: 1,
      idempotency_key: "burst-#{run.batch_id[0..7]}-1",
      outcome: "accepted",
      status_code: 202,
      hookyard_event_id: "evt_12345",
      duration_ms: 45,
      sent_at: 10.seconds.ago,
      completed_at: 9.seconds.ago
    )

    # Reload from database
    loaded_run = BurstRun.find(run.id)
    assert_equal run.batch_id, loaded_run.batch_id
    assert_equal 5, loaded_run.requested_count
    assert_equal 1, loaded_run.burst_event_results.count

    loaded_result = loaded_run.burst_event_results.first
    assert_equal "evt_12345", loaded_result.hookyard_event_id
    assert_equal "accepted", loaded_result.outcome
    assert_equal 202, loaded_result.status_code
  end

  test "retention removes only runs older than the latest 20" do
    BurstRun.destroy_all

    # Create 22 runs
    runs = (1..22).map do |i|
      BurstRun.create!(
        batch_id: "batch-#{i}",
        event_type: "order.created",
        requested_count: 1,
        concurrency: 1,
        interval_ms: 0,
        status: "completed",
        created_at: i.minutes.from_now
      )
    end

    assert_equal 20, BurstRun.count
    # The first 2 runs (oldest) should have been destroyed
    assert_not BurstRun.exists?(runs[0].id)
    assert_not BurstRun.exists?(runs[1].id)
    # The newest 20 should exist
    (2..21).each do |idx|
      assert BurstRun.exists?(runs[idx].id)
    end
  end

  test "burst records never contain API token, signing secret, authorization header, or raw payload" do
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 1,
      concurrency: 1,
      status: "completed"
    )

    result = BurstEventResult.create!(
      burst_run: run,
      sequence: 1,
      idempotency_key: "idemp_1",
      outcome: "accepted",
      status_code: 202,
      error_message: "some error"
    )

    run_attrs = run.attributes.keys
    result_attrs = result.attributes.keys

    forbidden = %w[token secret authorization auth payload password body]

    run_attrs.each do |attr|
      assert forbidden.none? { |f| attr.downcase.include?(f) }, "BurstRun should not have #{attr}"
    end

    result_attrs.each do |attr|
      # error_message and status_code are allowed; raw body or token is not
      assert_not %w[token secret auth payload raw_body].include?(attr.downcase), "BurstEventResult should not have #{attr}"
    end
  end
end

