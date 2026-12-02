require "net/http"
require "uri"
require "json"
require "securerandom"

class BurstEventSender
  attr_reader :burst_run, :url, :token, :payload_json, :idempotency_prefix

  def initialize(burst_run:, url:, token:, payload_json:, idempotency_prefix: "burst")
    @burst_run = burst_run
    @url = url.to_s.strip
    @token = token.to_s.strip
    @payload_json = payload_json.to_s.strip
    @idempotency_prefix = idempotency_prefix.to_s.strip.presence || "burst"
  end

  def call
    # 1. Validate payload JSON
    base_payload = begin
      JSON.parse(payload_json)
    rescue JSON::ParserError => e
      burst_run.update!(
        status: "failed",
        completed_at: Time.current
      )
      return { success: false, error: "Invalid JSON payload: #{e.message}" }
    end

    # 2. Validate URL
    uri = begin
      URI.parse(url)
    rescue URI::InvalidURIError => e
      burst_run.update!(
        status: "failed",
        completed_at: Time.current
      )
      return { success: false, error: "Invalid HookYard API URL: #{e.message}" }
    end

    unless uri.is_a?(URI::HTTP) || uri.is_a?(URI::HTTPS)
      burst_run.update!(
        status: "failed",
        completed_at: Time.current
      )
      return { success: false, error: "Invalid HookYard API URL: Must start with http:// or https://" }
    end

    count = burst_run.requested_count.to_i
    concurrency = burst_run.concurrency.to_i
    interval_ms = burst_run.interval_ms.to_i
    batch_id = burst_run.batch_id
    event_type = burst_run.event_type

    clean_prefix = idempotency_prefix.gsub(/[^a-zA-Z0-9_\-]/, "-").sub(/-+$/, "")
    clean_prefix = "burst" if clean_prefix.blank?

    tasks = (1..count).map do |seq|
      idempotency_key = "#{clean_prefix}-#{batch_id[0..7]}-#{seq}"
      sent_time = Time.current.utc

      injected = {
        "sequence" => seq,
        "batch_id" => batch_id,
        "sent_at" => sent_time.iso8601
      }

      merged_payload = if base_payload.is_a?(Hash)
        base_payload.merge(injected)
      else
        { "data" => base_payload }.merge(injected)
      end

      {
        sequence: seq,
        idempotency_key: idempotency_key,
        payload_json: merged_payload.to_json,
        sent_time: sent_time
      }
    end

    queue = Queue.new
    tasks.each { |t| queue << t }

    actual_workers = [concurrency, count].min
    workers = Array.new(actual_workers) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          loop do
            # Check cancellation before taking a task
            if burst_run.reload.status == "cancelled"
              break
            end

            task = begin
              queue.pop(true)
            rescue ThreadError
              break
            end

            sleep(interval_ms / 1000.0) if interval_ms > 0

            # Double check cancellation after sleep
            if burst_run.reload.status == "cancelled"
              break
            end

            item_start_monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            sent_at = Time.current

            res = EventSender.new(
              url: url,
              token: token,
              event_type: event_type,
              idempotency_key: task[:idempotency_key],
              payload_json: task[:payload_json]
            ).call

            completed_at = Time.current
            item_elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - item_start_monotonic) * 1000).round

            # Classify outcome
            parsed_body = begin
              JSON.parse(res.body.to_s)
            rescue JSON::ParserError
              {}
            end

            hookyard_event_id = parsed_body["id"] || parsed_body.dig("event", "id")
            hookyard_status = parsed_body["status"].to_s.downcase

            outcome = if hookyard_status == "duplicate" || res.body.to_s.include?("duplicate") || res.status_code == 409
              "duplicate"
            elsif res.status_code == 202 || hookyard_status == "accepted" || (res.success? && res.status_code.to_i.between?(200, 299))
              "accepted"
            elsif res.status_code.present? && res.status_code.to_i.between?(400, 499)
              "rejected"
            else
              "failed"
            end

            BurstEventResult.create!(
              burst_run: burst_run,
              sequence: task[:sequence],
              idempotency_key: task[:idempotency_key],
              outcome: outcome,
              status_code: res.status_code,
              hookyard_event_id: hookyard_event_id,
              error_message: res.error&.truncate(255),
              duration_ms: item_elapsed,
              sent_at: sent_at,
              completed_at: completed_at
            )

            # Atomically increment counter
            column_to_increment = case outcome
            when "accepted" then :accepted_count
            when "duplicate" then :duplicate_count
            when "rejected" then :rejected_count
            else :failed_count
            end

            BurstRun.update_counters(burst_run.id, column_to_increment => 1)
          end
        end
      end
    end

    workers.each(&:join)

    burst_run.reload
    if burst_run.status == "running"
      burst_run.update!(status: "completed", completed_at: Time.current)
    elsif burst_run.status == "cancelled" && burst_run.completed_at.nil?
      burst_run.update!(completed_at: Time.current)
    end

    { success: true, burst_run: burst_run }
  end
end
