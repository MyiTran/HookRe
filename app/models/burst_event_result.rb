class BurstEventResult < ApplicationRecord
  OUTCOMES = %w[accepted duplicate rejected failed].freeze

  belongs_to :burst_run

  validates :sequence, :idempotency_key, :outcome, presence: true
  validates :outcome, inclusion: { in: OUTCOMES }

  def outcome_badge_class
    case outcome
    when "accepted"  then "badge-status-2xx"
    when "duplicate" then "badge-unconfigured"
    when "rejected"  then "badge-status-4xx"
    when "failed"    then "badge-status-5xx"
    else "badge-unconfigured"
    end
  end

  def readable_outcome
    outcome.to_s.capitalize
  end
end

