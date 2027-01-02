# frozen_string_literal: true

require 'test_helper'
require 'open3'

# This repo is public, so passwords go in .env, which git ignores, and never in a tracked file.
class SecretsTest < ActiveSupport::TestCase
  test '.env is not tracked by git' do
    tracked, status = Open3.capture2('git', 'ls-files', '.env', chdir: Rails.root.to_s)
    assert status.success?
    assert_empty tracked
  end

  test 'database.yml has no password written out' do
    lines = Rails.root.join('config/database.yml').readlines.grep(/^\s*password:/)
    assert_not_empty lines
    assert(lines.all? { |line| line.match?(/password:\s*<%=.*ENV/) }, 'A password in database.yml is not from ENV')
  end

  test 'database.yml takes the development password from DATABASE_PASSWORD' do
    assert_equal 'from-the-environment', database_password('from-the-environment')
    assert_nil database_password(nil)
  end

  test '.env.example names the variables and holds no secret' do
    example = Rails.root.join('.env.example')
    %w[AUTH0_DOMAIN AUTH0_AUDIENCE REDIS_URL DATABASE_PASSWORD SIDEKIQ_WEB_USER SIDEKIQ_WEB_PASSWORD
       SENTRY_DSN].each { |name| assert_match(/^(# )?#{name}=/, example.read) }
    filled = Dotenv.parse(example).select { |name, value| name.match?(/PASSWORD|SECRET|DSN/) && value.present? }
    assert_empty filled.keys
  end

  private

  def database_password(value)
    previous = ENV.fetch('DATABASE_PASSWORD', nil)
    ENV['DATABASE_PASSWORD'] = value
    yaml = ERB.new(Rails.root.join('config/database.yml').read).result
    YAML.safe_load(yaml, aliases: true).dig('development', 'password')
  ensure
    ENV['DATABASE_PASSWORD'] = previous
  end
end
