# frozen_string_literal: true

Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Defines the root path route ("/")
  # root "articles#index"

  sidekiq_user = ENV['SIDEKIQ_WEB_USER']
  sidekiq_password = ENV['SIDEKIQ_WEB_PASSWORD']
  if sidekiq_user && sidekiq_password
    Sidekiq::Web.use ActionDispatch::Cookies
    Sidekiq::Web.use ActionDispatch::Session::CookieStore, key: '_interslice_session'
    Sidekiq::Web.use(Rack::Auth::Basic) do |user, password|
      [user, password] == [sidekiq_user, sidekiq_password]
    end
    mount Sidekiq::Web => '/sidekiq'
  end

  # Swagger UI, for trying the API by hand
  if Rails.env.local?
    get 'docs', to: 'api_docs#show'
    get 'docs/openapi.json', to: 'api_docs#openapi'
  end

  namespace :api do
    namespace :v1 do

      # Player
      get 'users/me', to: 'users#me', as: :me
      patch 'users/me', to: 'users#update', as: :update_user
      patch 'users/me/preferences', to: 'users#update_preference', as: :update_preference
      post 'users/me/respawn', to: 'users#respawn', as: :respawn
      post 'users/me/improve_ability', to: 'users#improve_ability', as: :improve_ability
      get 'inventory', to: 'inventory#show', as: :show_inventory
      post 'inventory/set_equipped', to: 'inventory#set_equipped', as: :set_equipped
      post 'inventory/split', to: 'inventory#split', as: :split_stack
      post 'inventory/combine', to: 'inventory#combine', as: :combine_stacks
      get 'base', to: 'base#show', as: :show_base
      post 'base', to: 'base#create', as: :create_base
      get 'journal/runestones', to: 'journal#runestones', as: :runestones
      resources :inventory_items, only: [:update]
      resource :daily_rewards, only: [:show] do
        post 'claim', on: :collection
      end
      get 'actions', to: 'actions#index', as: :actions
      post 'actions', to: 'actions#create', as: :take_action

      # World info
      get 'home', to: 'home#home', as: :home
      resources :realm_locations, only: [:index]

      # Interactive locations
      resources :renewables, only: [:show] do
        post 'collect_all', to: 'renewables#collect_all', as: :collect_all
      end
      resources :runestones, only: [:show] do
        post 'add_to_journal', to: 'runestones#add_to_journal', as: :add_runestone_to_journal
      end
      resources :npcs, only: [:show] do
        resources :trade_offers, only: [] do
          post 'buy', to: 'trade_offers#buy', as: :buy
          post 'sell', to: 'trade_offers#sell', as: :sell
        end
      end
      resources :monster_spawns, only: [:show] do
        post 'search', to: 'monster_spawns#search', as: :search
      end
      resources :battles, only: %i[show create] do
        post 'actions', to: 'battles#take_action', as: :take_action
        post 'abandon', to: 'battles#abandon', as: :abandon
      end
      resources :ley_lines, only: [:show] do
        post 'capture', to: 'ley_lines#capture', as: :capture
      end

      # Other
      get 'users/experience_table', to: 'users#experience_table', as: :experience_table
      get 'compendium/monsters', to: 'compendium#monsters', as: :monsters
      get 'compendium/items', to: 'compendium#items', as: :items
      get 'compendium/portraits', to: 'compendium#portraits', as: :portraits
    end
  end
end
