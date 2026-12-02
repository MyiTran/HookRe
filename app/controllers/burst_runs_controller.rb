class BurstRunsController < ApplicationController
  skip_before_action :verify_authenticity_token

  def create
    hookyard_url = params[:hookyard_url].presence || "https://hookyard-api.onrender.com/api/v1/events"
    api_token = params[:api_token]
    event_type = params[:event_type].presence || "order.created"
    count = [[params[:count].to_i, 1].max, 100].min
    concurrency = [[(params[:concurrency].presence || 5).to_i, 1].max, 20].min
    interval_ms = [[(params[:interval_ms].presence || 0).to_i, 0].max, 5000].min
    idempotency_prefix = params[:idempotency_prefix].presence || "burst"
    payload = params[:payload].presence || default_payload

    # Quick pre-validation of JSON and URL before creating record
    begin
      JSON.parse(payload)
    rescue JSON::ParserError => e
      flash[:alert] = "Invalid JSON payload: #{e.message}"
      return respond_to do |format|
        format.html { redirect_to root_path }
        format.json { render json: { error: "Invalid JSON payload: #{e.message}" }, status: :unprocessable_entity }
      end
    end

    begin
      uri = URI.parse(hookyard_url)
      unless uri.is_a?(URI::HTTP) || uri.is_a?(URI::HTTPS)
        flash[:alert] = "Invalid HookYard API URL: Must start with http:// or https://"
        return respond_to do |format|
          format.html { redirect_to root_path }
          format.json { render json: { error: "Invalid HookYard API URL: Must start with http:// or https://" }, status: :unprocessable_entity }
        end
      end
    rescue URI::InvalidURIError => e
      flash[:alert] = "Invalid HookYard API URL: #{e.message}"
      return respond_to do |format|
        format.html { redirect_to root_path }
        format.json { render json: { error: "Invalid HookYard API URL: #{e.message}" }, status: :unprocessable_entity }
      end
    end

    burst_run = BurstRun.create!(
      batch_id: SecureRandom.uuid,
      event_type: event_type,
      requested_count: count,
      concurrency: concurrency,
      interval_ms: interval_ms,
      status: "running",
      started_at: Time.current
    )

    # In Rails test environment, run synchronously for deterministic assertions.
    # In development/production, spawn worker thread.
    execute_sender = -> {
      BurstEventSender.new(
        burst_run: burst_run,
        url: hookyard_url,
        token: api_token,
        payload_json: payload,
        idempotency_prefix: idempotency_prefix
      ).call
    }

    if Rails.env.test? && !params[:async_test]
      execute_sender.call
    else
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          execute_sender.call
        end
      end
    end

    flash[:notice] = "Burst run ##{burst_run.id} started (#{count} events)."
    respond_to do |format|
      format.html { redirect_to root_path(active_burst_id: burst_run.id) }
      format.json do
        render json: {
          id: burst_run.id,
          batch_id: burst_run.batch_id,
          status: burst_run.status,
          requested_count: burst_run.requested_count
        }, status: :created
      end
    end
  end

  def status
    burst_run = BurstRun.find(params[:id])
    results = burst_run.burst_event_results.order(:sequence).map do |r|
      {
        sequence: r.sequence,
        idempotency_key: r.idempotency_key,
        outcome: r.outcome,
        status_code: r.status_code,
        hookyard_event_id: r.hookyard_event_id,
        error_message: r.error_message,
        duration_ms: r.duration_ms
      }
    end

    render json: {
      id: burst_run.id,
      batch_id: burst_run.batch_id,
      event_type: burst_run.event_type,
      status: burst_run.status,
      requested_count: burst_run.requested_count,
      total_completed: burst_run.total_completed,
      accepted_count: burst_run.accepted_count,
      duplicate_count: burst_run.duplicate_count,
      rejected_count: burst_run.rejected_count,
      failed_count: burst_run.failed_count,
      duration_ms: burst_run.duration_ms,
      rate_per_sec: burst_run.rate_per_sec,
      results: results
    }
  end

  def cancel
    burst_run = BurstRun.find(params[:id])
    burst_run.cancel!
    flash[:notice] = "Burst run ##{burst_run.id} cancelled."

    respond_to do |format|
      format.html { redirect_to root_path(active_burst_id: burst_run.id) }
      format.json { render json: { id: burst_run.id, status: burst_run.status } }
    end
  end

  def clear
    BurstRun.destroy_all
    flash[:notice] = "Cleared all burst history."
    redirect_to root_path
  end

  private

  def default_payload
    <<~JSON.strip
      {
        "order_id": "ORD-001",
        "amount": 120000
      }
    JSON
  end
end
