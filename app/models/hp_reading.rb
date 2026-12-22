# frozen_string_literal: true

# One settled HP value and when it was true, returned by HasConditions#settle!. For code that needs HP several
# times: keep the reading in a local variable instead of reading the model again. It doesn't change after it's
# made; settle again for a newer one.
HpReading = Struct.new(:value, :max_hp, :as_of, keyword_init: true) do
  def initialize(*)
    super
    freeze
  end
end
