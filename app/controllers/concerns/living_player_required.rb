# frozen_string_literal: true

# A dead player must respawn before doing anything else (Alice, 2026-12-25). See docs/death.md.
#
# On by default: in every ApiController, any request that isn't a read answers 409 { error: "player_dead", death: … } while
# the current user is dead. An action that must keep working then opts out with allow_while_dead, which is not inherited by
# a new action in the same controller. test/controllers/api/v1/dead_player_lockdown_test.rb lists every write route,
# so a new one fails there until someone has decided which kind it is.
#
# Include it after the callbacks that set and settle the current user: dead? reads the stored HP, and a tick that has
# come due since the last request must kill the player (with its penalties) before this looks.
module LivingPlayerRequired
  extend ActiveSupport::Concern

  included do
    class_attribute :actions_allowed_while_dead, instance_accessor: false, default: [].freeze
    before_action :require_alive!
  end

  class_methods do
    def allow_while_dead(*actions)
      self.actions_allowed_while_dead = (actions_allowed_while_dead + actions.map(&:to_s)).freeze
    end
  end

  private

  def require_alive!
    return if request.get? || request.head?
    return if action_name.in?(self.class.actions_allowed_while_dead)

    return unless @current_user&.dead?

    # The client may not know yet: a condition can have killed the player since its last request, or during this one's
    # settling. With the death in the answer it can open the death dialog straight away.
    render json: { error: 'player_dead', death: @current_user.current_death }, status: :conflict
  end
end
