require "test_helper"
require "net/http"

class BurstEventSenderTest < ActiveSupport::TestCase
  class MultiFakeHttp
    attr_accessor :use_ssl, :open_timeout, :read_timeout
    attr_reader :captured_requests, :peak_concurrency

    def initialize(delay: 0, response_builder: nil)
      @delay = delay
      @captured_requests = []
      @mutex = Mutex.new
      @active_requests = 0
      @peak_concurrency = 0
      @response_builder = response_builder || ->(_req) {
        resp = Net::HTTPSuccess.new("1.1", "202", "Accepted")
        def resp.body; '{"status":"accepted","id":"evt_test_123"}'; end
        resp
      }
    end

    def request(req)
      @mutex.synchronize do
        @captured_requests << req
        @active_requests += 1
        @peak_concurrency = [@peak_concurrency, @active_requests].max
      end

      sleep(@delay) if @delay > 0

      resp = @response_builder.call(req)

      @mutex.synchronize do
        @active_requests -= 1
      end

      resp
    end
  end

  def with_multi_fake_http(fake_http)
    orig_new = Net::HTTP.method(:new)
    Net::HTTP.singleton_class.define_method(:new) { |*_args| fake_http }
    yield
  ensure
    Net::HTTP.singleton_class.define_method(:new, orig_new)
  end

  test "every burst event has unique idempotency key and sequence" do
    fake_http = MultiFakeHttp.new
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 5,
      concurrency: 2,
      interval_ms: 0,
      status: "running"
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "https://hookyard-api.onrender.com/api/v1/events",
      token: "secret_tok",
      payload_json: '{"order_id": "ORD-1"}',
      idempotency_prefix: "order-test"
    )

    with_multi_fake_http(fake_http) do
      sender.call
    end

    run.reload
    assert_equal "completed", run.status
    assert_equal 5, run.accepted_count
    assert_equal 5, run.burst_event_results.count

    results = run.burst_event_results.order(:sequence).to_a
    keys = results.map(&:idempotency_key)
    sequences = results.map(&:sequence)

    assert_equal [1, 2, 3, 4, 5], sequences
    assert_equal 5, keys.uniq.size

    keys.each_with_index do |k, idx|
      assert_equal "order-test-#{run.batch_id[0..7]}-#{idx + 1}", k
    end
  end

  test "concurrency does not exceed configured limit" do
    fake_http = MultiFakeHttp.new(delay: 0.05)
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 8,
      concurrency: 3,
      interval_ms: 0,
      status: "running"
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "https://hookyard-api.onrender.com/api/v1/events",
      token: "secret_tok",
      payload_json: '{"amount": 500}'
    )

    with_multi_fake_http(fake_http) do
      sender.call
    end

    assert fake_http.peak_concurrency <= 3, "Peak concurrency was #{fake_http.peak_concurrency}, expected <= 3"
    assert_equal 8, run.reload.accepted_count
  end

  test "invalid JSON sends zero requests" do
    fake_http = MultiFakeHttp.new
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 5,
      concurrency: 2,
      status: "running"
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "https://hookyard-api.onrender.com/api/v1/events",
      token: "secret_tok",
      payload_json: "{not valid json"
    )

    res = nil
    with_multi_fake_http(fake_http) do
      res = sender.call
    end

    assert_not res[:success]
    assert_equal 0, fake_http.captured_requests.size
    assert_equal 0, run.reload.burst_event_results.count
    assert_equal "failed", run.status
  end

  test "invalid URL sends zero requests" do
    fake_http = MultiFakeHttp.new
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 5,
      concurrency: 2,
      status: "running"
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "ftp://invalid-url.com",
      token: "secret_tok",
      payload_json: "{}"
    )

    res = nil
    with_multi_fake_http(fake_http) do
      res = sender.call
    end

    assert_not res[:success]
    assert_equal 0, fake_http.captured_requests.size
    assert_equal 0, run.reload.burst_event_results.count
    assert_equal "failed", run.status
  end

  test "duplicate response is recorded as duplicate" do
    fake_http = MultiFakeHttp.new(
      response_builder: ->(_req) {
        resp = Net::HTTPOK.new("1.1", "200", "OK")
        def resp.body; '{"status":"duplicate","id":"evt_existing_99"}'; end
        resp
      }
    )

    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 3,
      concurrency: 1,
      status: "running"
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "https://hookyard-api.onrender.com/api/v1/events",
      token: "tok",
      payload_json: "{}"
    )

    with_multi_fake_http(fake_http) do
      sender.call
    end

    run.reload
    assert_equal "completed", run.status
    assert_equal 3, run.duplicate_count
    assert_equal 0, run.accepted_count
    assert_equal "duplicate", run.burst_event_results.first.outcome
    assert_equal "evt_existing_99", run.burst_event_results.first.hookyard_event_id
  end

  test "partial network failure preserves results for all other events" do
    count = 0
    fake_http = MultiFakeHttp.new(
      response_builder: ->(_req) {
        count += 1
        if count == 2
          raise Errno::ECONNREFUSED, "Connection refused - connect(2)"
        else
          resp = Net::HTTPSuccess.new("1.1", "202", "Accepted")
          def resp.body; '{"status":"accepted","id":"evt_ok"}'; end
          resp
        end
      }
    )

    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 4,
      concurrency: 1,
      status: "running"
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "https://hookyard-api.onrender.com/api/v1/events",
      token: "tok",
      payload_json: "{}"
    )

    with_multi_fake_http(fake_http) do
      sender.call
    end

    run.reload
    assert_equal 4, run.burst_event_results.count
    assert_equal 3, run.accepted_count
    assert_equal 1, run.failed_count

    failed_result = run.burst_event_results.find_by(sequence: 2)
    assert_equal "failed", failed_result.outcome
    assert_match(/Connection refused/, failed_result.error_message)

    ok_results = run.burst_event_results.where(outcome: "accepted")
    assert_equal 3, ok_results.count
  end

  test "cancellation stops unsent events and preserves submitted results" do
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 10,
      concurrency: 1,
      interval_ms: 10,
      status: "running"
    )

    sent_count = 0
    fake_http = MultiFakeHttp.new(
      response_builder: ->(_req) {
        sent_count += 1
        # When 3 events have been processed, cancel the run
        run.cancel! if sent_count >= 3
        resp = Net::HTTPSuccess.new("1.1", "202", "Accepted")
        def resp.body; '{"status":"accepted","id":"evt_ok"}'; end
        resp
      }
    )

    sender = BurstEventSender.new(
      burst_run: run,
      url: "https://hookyard-api.onrender.com/api/v1/events",
      token: "tok",
      payload_json: "{}"
    )

    with_multi_fake_http(fake_http) do
      sender.call
    end

    run.reload
    assert_equal "cancelled", run.status
    # Only 3 events should have been submitted; remaining 7 were stopped before starting
    assert_equal 3, run.burst_event_results.count
    assert_equal 3, run.accepted_count
    assert_equal 0, run.failed_count
  end
end
