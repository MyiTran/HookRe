class HomeController < ApplicationController
  skip_before_action :verify_authenticity_token, only: [:send_event, :send_burst_events]

  def index
    load_form_defaults
    load_receiver_data
    @recent_burst_runs = BurstRun.recent_runs
    @active_burst_run = BurstRun.find_by(id: params[:active_burst_id]) || BurstRun.where(status: 'running').order(created_at: :desc).first
  end

  def send_event
    hookyard_url = params[:hookyard_url].presence || "https://hookyard-api.onrender.com/api/v1/events"
    api_token = params[:api_token]
    event_type = params[:event_type].presence || "order.created"
    idempotency_key = params[:idempotency_key].presence || generate_idempotency_key
    payload = params[:payload].presence || default_payload

    result = EventSender.new(
      url: hookyard_url,
      token: api_token,
      event_type: event_type,
      idempotency_key: idempotency_key,
      payload_json: payload
    ).call

    flash[:event_result] = {
      "success" => result.success?,
      "status_code" => result.status_code,
      "body" => result.body,
      "error" => result.error
    }

    flash[:event_form] = {
      "mode" => "single",
      "hookyard_url" => hookyard_url,
      "event_type" => event_type,
      "idempotency_key" => idempotency_key,
      "payload" => payload
    }

    redirect_to root_path
  end

  def send_burst_events
    hookyard_url = params[:hookyard_url].presence || "https://hookyard-api.onrender.com/api/v1/events"
    api_token = params[:api_token]
    event_type = params[:event_type].presence || "order.created"
    count = params[:count].presence || 10
    concurrency = params[:concurrency].presence || 5
    interval_ms = params[:interval_ms].presence || 0
    idempotency_prefix = params[:idempotency_prefix].presence || "burst"
    payload = params[:payload].presence || default_payload

    result = BurstEventSender.new(
      url: hookyard_url,
      token: api_token,
      event_type: event_type,
      payload_json: payload,
      count: count,
      concurrency: concurrency,
      interval_ms: interval_ms,
      idempotency_prefix: idempotency_prefix
    ).call

    burst_summary = {
      "batch_id" => result.batch_id,
      "success" => result.success?,
      "partial_success" => result.partial_success?,
      "total_events" => result.total_events,
      "concurrency" => result.concurrency,
      "interval_ms" => result.interval_ms,
      "success_count" => result.success_count,
      "failure_count" => result.failure_count,
      "duration_ms" => result.duration_ms,
      "rate_per_sec" => result.rate_per_sec,
      "status_counts" => result.status_counts,
      "error" => result.error,
      "results" => result.results.map { |r|
        {
          "sequence" => r.sequence,
          "idempotency_key" => r.idempotency_key,
          "success" => r.success?,
          "status_code" => r.status_code,
          "duration_ms" => r.duration_ms,
          "error" => r.error
        }
      }
    }

    respond_to do |format|
      format.html do
        flash[:burst_result] = burst_summary
        flash[:event_form] = {
          "mode" => "burst",
          "hookyard_url" => hookyard_url,
          "event_type" => event_type,
          "payload" => payload,
          "count" => count,
          "concurrency" => concurrency,
          "interval_ms" => interval_ms,
          "idempotency_prefix" => idempotency_prefix
        }
        redirect_to root_path
      end
      format.json do
        render json: burst_summary, status: result.success? ? :ok : :unprocessable_entity
      end
    end
  end

  private

  def load_form_defaults
    @api_token = ""
    @active_sender_mode = params[:sender_mode].presence || "single"

    if flash[:event_form].present?
      form_data = flash[:event_form]
      @active_sender_mode = form_data["mode"] || "single"
      @hookyard_url = form_data["hookyard_url"]
      @event_type = form_data["event_type"]
      @idempotency_key = form_data["idempotency_key"] || generate_idempotency_key
      @payload = form_data["payload"] || default_payload
      @burst_count = form_data["count"] || 10
      @burst_concurrency = form_data["concurrency"] || 5
      @burst_interval_ms = form_data["interval_ms"] || 0
      @burst_idempotency_prefix = form_data["idempotency_prefix"] || "burst"
    else
      @hookyard_url = "https://hookyard-api.onrender.com/api/v1/events"
      @event_type = "order.created"
      @idempotency_key = generate_idempotency_key
      @payload = default_payload
      @burst_count = 10
      @burst_concurrency = 5
      @burst_interval_ms = 0
      @burst_idempotency_prefix = "burst"
    end

    if flash[:burst_result].present?
      @active_sender_mode = "burst"
      @burst_result = flash[:burst_result]
    end

    if flash[:event_result].present?
      @active_sender_mode = "single"
      res = flash[:event_result]
      @result = EventSender::Result.new(
        success: res["success"],
        status_code: res["status_code"],
        body: res["body"],
        error: res["error"]
      )
    end
  end

  def generate_idempotency_key
    "evt_#{Time.current.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(4)}"
  end

  def default_payload
    JSON.pretty_generate({
      order_id: "ORD-001",
      amount: 120000
    })
  end

  def load_receiver_data
    @receiver_routes = %w[success failure slow custom]
    @route_settings = @receiver_routes.index_with { |key| ReceiverSetting.for_route(key) }
    @default_setting = ReceiverSetting.for_route("default")
    @response_mode = ReceiverSetting.current_response_mode

    @active_route = params[:route].presence || "all"
    @webhooks = ReceivedWebhook.recent.for_route(@active_route).limit(100)
    @webhook_count = ReceivedWebhook.for_route(@active_route).count
    @total_webhook_count = ReceivedWebhook.count
  end
end
