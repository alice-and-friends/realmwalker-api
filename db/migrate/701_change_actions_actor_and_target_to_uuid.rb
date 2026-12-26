# frozen_string_literal: true

# actions.actor_id and actions.target_id were created as bigint, but the entities they point to
# (users and realm_locations/dungeons) use uuid primary keys. No valid row can exist with the old
# types, so the columns are recreated as uuid. The migration refuses to run if the table has data,
# rather than silently dropping it.
class ChangeActionsActorAndTargetToUuid < ActiveRecord::Migration[7.0]
  def up
    must_be_empty!

    remove_reference :actions, :actor, polymorphic: true, index: true
    remove_reference :actions, :target, polymorphic: true, index: true

    add_reference :actions, :actor, polymorphic: true, type: :uuid, null: false, index: true
    add_reference :actions, :target, polymorphic: true, type: :uuid, index: true
  end

  def down
    must_be_empty!

    remove_reference :actions, :actor, polymorphic: true, index: true
    remove_reference :actions, :target, polymorphic: true, index: true

    add_reference :actions, :actor, polymorphic: true, null: false, index: true
    add_reference :actions, :target, polymorphic: true, index: true
  end

  private

  def must_be_empty!
    return unless select_value('SELECT 1 FROM actions LIMIT 1')

    raise 'actions table is not empty; migrate its actor and target ids by hand before changing the column types'
  end
end
