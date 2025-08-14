# frozen_string_literal: true

module HitTypes
  MISS = 'miss'
  HIT = 'hit'
  CRIT = 'crit'

  ALL = [MISS, HIT, CRIT].freeze

  def self.valid?(value)
    ALL.include?(value)
  end

  def miss?
    hit_type == HitTypes::MISS
  end

  def hit?
    hit_type == HitTypes::HIT
  end

  def crit?
    hit_type == HitTypes::CRIT
  end
end
