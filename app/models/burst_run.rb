class BurstRun < ApplicationRecord
  STATUSES = %w[running completed cancelled failed].freeze

  has_many :burst_event_results, -> { order(:sequence) }, dependent: :destroy

  validates :batch_id, :event_type, :requested_count, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :concurrency, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 20 }
  validates :interval_ms, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 5000 }

  after_create :enforce_retention_limit!

  scope :recent_runs, -> { order(created_at: :desc).limit(20) }

  def running?
    status == "running"
  end

  def completed?
    status == "completed"
  end

  def cancelled?
    status == "cancelled"
  end

  def failed?
    status == "failed"
  end

  def cancel!
    return if completed? || cancelled?
    update!(status: "cancelled", completed_at: Time.current)
  end

  def total_completed
    accepted_count.to_i + duplicate_count.to_i + rejected_count.to_i + failed_count.to_i
  end

  def duration_ms
    start = started_at || created_at
    fin = completed_at || (running? ? Time.current : updated_at)
    return 0 unless start && fin

    ((fin - start) * 1000).round
  end

  def rate_per_sec
    ms = duration_ms
    tot = total_completed
    ms > 0 ? ((tot.to_f / ms) * 1000).round(1) : tot.to_f
  end

  def status_badge_class
    case status
    when "completed" then "badge-status-2xx"
    when "running"   then "badge-status-4xx"
    when "cancelled" then "badge-unconfigured"
    when "failed"    then "badge-status-5xx"
    else "badge-unconfigured"
    end
  end

  private

  def enforce_retention_limit!
    excess_ids = BurstRun.order(created_at: :desc).offset(20).pluck(:id)
    BurstRun.where(id: excess_ids).destroy_all if excess_ids.any?
  end
end

