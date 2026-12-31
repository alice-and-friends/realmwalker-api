# frozen_string_literal: true

ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
require 'database_cleaner/active_record'
require 'rails/test_help'
require 'sidekiq/testing' # Fakes jobs: perform_async and friends only record them (Worker.jobs)

class ActiveSupport::TestCase
  # Run tests in parallel with specified workers
  # parallelize(workers: :number_of_processors)

  # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
  DatabaseCleaner.strategy = :deletion, { except: %w[spatial_ref_sys] }
  DatabaseCleaner.clean_with :truncation, { except: %w[spatial_ref_sys] }
  Rails.application.load_seed # With the game's moves: the sheets name them
  require 'support/test_action_types'
  TestActionTypes.put_in(TestActionTypes::ALL)
  self.use_instantiated_fixtures = true
  fixtures :all

  setup { Sidekiq::Job.clear_all }

  # The abilities in the monsters sheet are the game's moves, so a monster has none unless the test gives it one.
  # A test without a transaction would change them for the tests after it. There they are unknown, and skipped.
  setup do
    Monster.update_all(abilities: []) if use_transactional_tests && !is_a?(RealActionTypes) # rubocop:disable Rails/SkipsModelValidations
  end

  def generate_test_user_location
    RealWorldLocation.point_factory.point(10.702654, 59.926097) # Do not edit
  end

  def generate_nearby_location
    RealWorldLocation.point_factory.point(10.703246, 59.926556) # Do not edit
  end

  def generate_far_away_location
    RealWorldLocation.point_factory.point(10.739660, 59.925807) # Do not edit
  end

  def generate_headers
    location = generate_test_user_location
    { Geolocation: "#{location.latitude} #{location.longitude}" }
  end

  def generate_test_user(level = 1)
    test_user_name = Faker::Name.first_name
    test_user_email = Faker::Internet.email(name: test_user_name)
    test_user_unique = Faker::Number.unique.number(digits: 10)
    user = User.create!(
      auth0_user_id: test_user_unique,
      auth0_user_data: Auth0UserData.new(
        sub: "test|#{test_user_unique}",
        given_name: test_user_name,
        family_name: '',
        email: test_user_email,
      ),
      email: test_user_email,
    )
    user.gains_or_loses_xp User.total_xp_needed_for_level(level) if level > 1
    user
  end

  # A Shortsword that isn't worn, so the player loses it on death. Takes away the worn one, so there is only this one.
  # The players from the fixtures have no gear
  def equip_shortsword(user)
    user.equip_item(user.gain_item(Item.find_by!(name: 'Shortsword')), true)
    user.reload
  end

  def give_spare_shortsword(user)
    user.inventory_items.joins(:item).where(items: { name: 'Shortsword' }).destroy_all
    user.gain_item(Item.find_by!(name: 'Shortsword'))
  end

  # What the move test_potion uses up
  def give_test_potion(user)
    attributes = { id: Item.maximum(:id) + 1, type: 'food_and_drink', icon: 'test', rarity: 'common' }
    user.gain_item(Item.create_with(attributes).find_or_create_by!(name: TestActionTypes::POTION_NAME))
  end

  def generate_test_renewable
    Renewable.create!(real_world_location: RealWorldLocation.available.sample)
  end

  def diversify_monster_spawns
    3.times do
      monster_spawn = MonsterSpawn.active.first!
      monster_spawn.defeated!
    end
    MonsterSpawn.active.first!.schedule_expiration!
    MonsterSpawn.defeated.first!.schedule_expiration!
  end

  # Custom assertion to check a user object for sensitive data
  def assert_safe_user_object(user)
    assert_nil user['id']
    assert_nil user['email']
    assert_nil user['auth0UserId']
    assert_nil user['auth0UserData']
    assert_nil user['inventory']
    assert_nil user['base']
    assert_nil user['accessToken']
    assert_nil user['accessTokenExpiresAt']
    assert_nil user['preferences']
  end
end
