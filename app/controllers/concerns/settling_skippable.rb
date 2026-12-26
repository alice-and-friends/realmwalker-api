# frozen_string_literal: true

# ApiController settles the current user at the start of every request (docs/conditions.md, "Where HP is settled"). That
# takes the player's row lock and writes at least once. A page that shows nothing HP, conditions or a death can change
# doesn't need it (Alice, 2026-12-25), and opts out with skip_settling_for.
#
# Only GET requests can skip. A write always settles, listed here or not: whether the player is still alive
# (LivingPlayerRequired) depends on it.
#
# Before adding an action, check that it uses none of: hp, conditions, dead?, and what a death takes (items, equipment,
# xp, level). Only `hp` is guarded (HpSettlement); the rest would silently be out of date.
# test/controllers/api/v1/skip_settling_test.rb lists every GET route, so a new one fails there until someone has decided.
module SettlingSkippable
  extend ActiveSupport::Concern

  included do
    class_attribute :actions_skipping_settling, instance_accessor: false, default: [].freeze
  end

  class_methods do
    def skip_settling_for(*actions)
      self.actions_skipping_settling = (actions_skipping_settling + actions.map(&:to_s)).freeze
    end
  end

  private

  def skip_settling?
    request.get? && action_name.in?(self.class.actions_skipping_settling)
  end
end
