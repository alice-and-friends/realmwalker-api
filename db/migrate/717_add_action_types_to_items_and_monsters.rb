# frozen_string_literal: true

# What an item lets a player do, and everything a monster can do: keys of ActionTypes, from the 'actions' column of both
# sheets. The abilities of a monster came on top of the plain attack, which every monster had. Now its list is complete,
# so it gets that one too. Weapons get it as well, so nobody is left without an attack until the sheets are imported.
class AddActionTypesToItemsAndMonsters < ActiveRecord::Migration[8.1]
  def up
    add_column :items, :action_type_keys, :string, array: true, default: [], null: false
    execute "UPDATE items SET action_type_keys = '{basic_attack}' WHERE type IN ('weapon', 'melee_weapon', 'ranged_weapon')"
    rename_column :monsters, :abilities, :action_type_keys
    execute "UPDATE monsters SET action_type_keys = array_prepend('basic_attack', action_type_keys)"
  end

  def down
    execute "UPDATE monsters SET action_type_keys = array_remove(action_type_keys, 'basic_attack')"
    rename_column :monsters, :action_type_keys, :abilities
    remove_column :items, :action_type_keys
  end
end
