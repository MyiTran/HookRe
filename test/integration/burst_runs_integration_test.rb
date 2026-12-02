require "test_helper"
require "net/http"
require "standardwebhooks"

class BurstRunsIntegrationTest < ActionDispatch::IntegrationTest
  WEBHOOK_SECRET = "whsec_#{Base64.strict_encode64("burst-runs-custom-secret")}".freeze

  setup do
    SigningSecretStore.reset_to_default!
    SigningSecretStore.set(route_key: "custom", value: WEBHOOK_SECRET)
  end

  teardown do
    SigningSecretStore.reset_to_default!
  end
  class MultiFakeHttp
    attr_accessor :use_ssl, :open_timeout, :read_timeout

    def initialize
      @requests = []
    end

    def request(req)
      resp = Net::HTTPSuccess.new("1.1", "202", "Accepted")
      def resp.body; '{"status":"accepted","id":"evt_int_123"}'; end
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

  test "POST /burst_runs creates durable records and renders in recent runs" do
    fake_http = MultiFakeHttp.new

    with_multi_fake_http(fake_http) do
      post burst_runs_path, params: {
        hookyard_url: "https://hookyard-api.onrender.com/api/v1/events",
        api_token: "test_token",
        event_type: "order.burst",
        idempotency_prefix: "burst-int",
        count: 3,
        concurrency: 2,
        payload: '{"order_id": "ORD-INT-1"}'
      }
    end

    assert_redirected_to root_path(active_burst_id: BurstRun.last.id)
    follow_redirect!

    run = BurstRun.last
    assert_equal 3, run.requested_count
    assert_equal 3, run.burst_event_results.count
    assert_equal "completed", run.status

    assert_select ".burst-runs-table", 1
    assert_select "td", text: /#\d+/
    assert_select "td", text: /order\.burst/
  end

  test "GET /burst_runs/:id/status returns JSON progress" do
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 5,
      concurrency: 2,
      status: "completed",
      accepted_count: 5
    )

    get status_burst_run_path(run)
    assert_response :success

    data = JSON.parse(response.body)
    assert_equal run.id, data["id"]
    assert_equal "completed", data["status"]
    assert_equal 5, data["requested_count"]
    assert_equal 5, data["accepted_count"]
  end

  test "POST /burst_runs/:id/cancel marks run as cancelled" do
    run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 10,
      concurrency: 2,
      status: "running"
    )

    post cancel_burst_run_path(run)
    assert_redirected_to root_path(active_burst_id: run.id)

    run.reload
    assert_equal "cancelled", run.status
    assert run.completed_at.present?
  end

  test "DELETE /burst_runs/clear deletes all burst history" do
    BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: "order.created",
      requested_count: 5,
      status: "completed"
    )
    assert BurstRun.count > 0

    delete clear_burst_runs_path
    assert_redirected_to root_path
    follow_redirect!

    assert_equal 0, BurstRun.count
    assert_select ".flash-notice", text: /Cleared all burst history/
  end

  test "incoming webhooks under sequence mode record scenario_step and render badge" do
    setting = ReceiverSetting.for_route("custom")
    setting.update!(
      response_mode: "sequence",
      sequence_index: 0
    )
    setting.set_sequence_steps([
      { status_code: 503, delay_seconds: 0 },
      { status_code: 200, delay_seconds: 0 }
    ])
    setting.save!

    # Incoming webhook 1 -> Step 1 (503)
    post "/webhooks/custom", params: { order_id: 1 }.to_json,
         headers: signed_webhook_headers("msg_custom_sequence_1", { order_id: 1 }.to_json)
    assert_response 503

    wb1 = ReceivedWebhook.last
    assert_equal 503, wb1.response_status
    assert_equal 1, wb1.scenario_step

    # Incoming webhook 2 -> Step 2 (200)
    post "/webhooks/custom", params: { order_id: 2 }.to_json,
         headers: signed_webhook_headers("msg_custom_sequence_2", { order_id: 2 }.to_json)
    assert_response 200

    wb2 = ReceivedWebhook.last
    assert_equal 200, wb2.response_status
    assert_equal 2, wb2.scenario_step

    # Check that UI renders Scenario step badge
    get root_path(route: "custom")
    assert_response :success
    assert_select ".badge", text: /Scenario step 1/
    assert_select ".badge", text: /Scenario step 2/

    # Check detail page
    get webhook_detail_path(wb1)
    assert_response :success
    assert_select "td", text: /Scenario step 1/
  end

  private

  def signed_webhook_headers(webhook_id, payload)
    timestamp = Time.now.to_i.to_s
    {
      "CONTENT_TYPE" => "application/json",
      "HTTP_WEBHOOK_ID" => webhook_id,
      "HTTP_WEBHOOK_TIMESTAMP" => timestamp,
      "HTTP_WEBHOOK_SIGNATURE" => StandardWebhooks::Webhook.new(WEBHOOK_SECRET).sign(webhook_id, timestamp, payload)
    }
  end
end

