Rails.application.routes.draw do
  resource :session
  resource :registration, only: %i[new create]
  resources :passwords, param: :token
  resource :deposit, only: %i[new create]
  resource :balance, only: :show
  resources :transfers, only: %i[new create] do
    get :receipt, on: :collection
  end
  resources :recurring_payments, only: %i[index new create] do
    member do
      patch :cancel
      patch :resume
    end
  end
  get "activity", to: "activity#index", as: :activity
  get "activity/latest", to: "activity#latest", as: :latest_activity

  root "home#show"
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  # root "posts#index"
end
