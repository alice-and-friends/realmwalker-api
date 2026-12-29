# frozen_string_literal: true

# Coder for JSON columns that hold a string of YAML (InventoryTransaction, User#preferences). The column's default is
# plain JSON (such as []) instead of YAML, and Rails 7.1 and up no longer let that through in their own YAML coder.
module YamlInJson
  def self.load(value)
    return value unless value.is_a?(String)

    YAML.safe_load(value, permitted_classes: [Symbol], aliases: true)
  end

  def self.dump(object)
    YAML.dump(object)
  end
end
