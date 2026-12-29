# frozen_string_literal: true

source 'https://rubygems.org'
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

ruby '3.4.13'

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem 'rails', '~> 8.1.4'

# Async workers
gem 'redis' # , "~> 4.0"
gem 'sidekiq', '~> 7.3'
gem 'sidekiq-cron'

gem 'dotenv-rails', groups: [:development, :test]

# Use Postgres as the database for Active Record
gem 'pg'

# Use the Puma web server [https://github.com/puma/puma]
gem 'puma', '~> 5.0'
gem 'rack', '~> 2.2' # Puma 5 can't use Rack 3

# Build JSON APIs with ease [https://github.com/rails/jbuilder]
# gem "jbuilder"

# Use Kredis to get higher-level data types in Redis [https://github.com/rails/kredis]
# gem "kredis"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
# gem "bcrypt", "~> 3.1.7"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
# gem "tzinfo-data", platforms: %i[ mingw mswin x64_mingw jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem 'bootsnap', require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
# gem "image_processing", "~> 1.2"

# Use Rack CORS for handling Cross-Origin Resource Sharing (CORS), making cross-origin AJAX possible
gem 'rack-cors'

# Enforce rate limits
gem 'rack-attack'

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem 'debug', platforms: %i[ mri mingw x64_mingw ]
  gem 'rubocop', require: false
  gem 'rubocop-performance', require: false
  gem 'rubocop-rails', require: false
  gem 'rubocop-rake', require: false
end

group :development do
  # Speed up commands on slow machines / big apps [https://github.com/rails/spring]
  # gem "spring"
end

group :test do
  gem 'database_cleaner-active_record'
  gem 'minitest', '~> 5.0' # Rails 7.1 can't use Minitest 6
  gem 'timecop'
end

# Seeds and generators
gem 'activerecord-import'
gem 'benchmark'
gem 'csv' # Not part of Ruby any more since 3.4
gem 'json', '< 3' # Rails 7.1 can't use JSON 3
gem 'faker', git: 'https://github.com/faker-ruby/faker.git', branch: 'main'

# API
gem 'active_model_serializers', '~> 0.10.13'
gem 'auth0'
gem 'jwt'
gem 'net-http'
gem 'olive_branch'

# Geography and location stuff
gem 'activerecord-postgis-adapter'
gem 'rgeo'
gem 'rgeo-activerecord'
gem 'timezone'

# Natural language processing
gem 'language_filter'

# Logging
gem 'stackprof'
gem 'sentry-ruby'
gem 'sentry-rails'
