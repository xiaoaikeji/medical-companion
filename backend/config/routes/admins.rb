devise_for :admins, path: "admins", only: :sessions, controllers: { sessions: "admins/sessions" }

namespace :admins do
  root "dashboard#index"
  get "tasks", to: "dashboard#tasks", as: :tasks
  scope "marketing/:kind", constraints: { kind: /coupon|plan/ } do
    resources :offers, controller: "marketing_offers", except: %i[show destroy] do
      get :recipients, on: :member
      post :issue, on: :member
      patch :status, on: :member
    end
    resources :benefits, only: %i[index show] do
      patch :adjust, on: :member
      post :pass_review, on: :member
    end
    resource :marketing_settings, only: %i[show update]
  end
  get "leaves", to: "leaves#index", as: :leaves
  get "leaves/:id", to: "leaves#show", as: :leave
  post "leaves/:id/review", to: "leaves#review", as: :review_leave
  resources :commissions, only: :index
  resources :withdrawals, only: :index do
    post :handle, on: :member
    post :verify_account, on: :member
    post :transfer_proof, on: :member
  end
  resource :review_settings, only: %i[show update]
  resource :complaint_settings, only: %i[show update]
  resource :commission_settings, only: %i[show update]
  resource :withdrawal_settings, only: %i[show update]
  resources :orders, only: %i[index show] do
    post :coordinate, on: :member
    post :schedule, on: :member
    post :service_review, on: :member
    post :refund_review, on: :member
    post :refund_follow_up, on: :member
    post :cancellation_review, on: :member
    post :commission_review, on: :member
    post :recovery_review, on: :member
    post :compensation_review, on: :member
    post :review_visibility, on: :member
    post :review_photo, on: :member
    post :review_case, on: :member
    post :review_evidence, on: :member
    post :complaint_review, on: :member
    post :complaint_photo, on: :member
    post :compensation_photo, on: :member
    post :termination, on: :member
    post :overtime_review, on: :member
    post :overtime_refund_review, on: :member
    post :pass_return, on: :member
    post :benefit_review, on: :member
    post :fulfillment, on: :member
    post :arrival_evidence, on: :member
    post :change_arrangement, on: :member
    post :invitation, on: :member
    post :materials, on: :member
  end
  resource :availability, only: :show
  resources :takers, except: :destroy do
    member do
      match :account, via: %i[get post]
      post :bind_account
      post :decide
      post :change_project
      get :schedule
      patch :update_schedule
      get :qualification
      post :submit_skill
      post :review_skill
      get :proof
    end
  end
  resources :skills, except: :destroy do
    patch :status, on: :member
  end
  resources :services, except: :destroy do
    get :estimate_users, on: :member
    get :image, on: :member
  end
  resources :categories, except: %i[show destroy] do
    patch :status, on: :member
    get :image, on: :member
  end
  resources :area_options, only: :index
  resources :areas, only: %i[index show edit update] do
    patch :status, on: :member
  end
  resources :hospitals, only: %i[index show new create edit update] do
    member do
      patch :status
      patch :archive
      patch :restore
    end
  end
  resource :booking_settings, only: %i[show update]
  resource :buyer_notices, only: %i[show update]
  get "booking_settings/area_options", to: "area_options#opened", as: :booking_area_options
  get "directory/:kind/history", to: "directory_history#index", as: :directory_history
  resources :posters, only: %i[index new create edit update destroy] do
    get :background, on: :member
  end
  resource :poster_code, only: :create
  resource :background_jobs, only: :show
  resource :account, only: %i[edit update]
  resources :plugins, only: :index
  resource :user_sharing, only: %i[edit update], controller: "user_sharing"
  resources :group_notices, except: %i[show destroy] do
    post :preview, on: :collection
    patch :enable, on: :member
    patch :disable, on: :member
  end
  resources :notifications, only: %i[index show] do
    post :retry_failed, on: :member
  end
  resources :template_messages, only: :index
  resources :reply_contents, only: :index
  resources :wechat_notifications, only: :index
  resources :official_account_menus, only: :index
  resources :official_account_fans, only: :index
  resources :channel_qrcodes, only: :index
  resource :mini_program_appearance, only: :show
  resources :page_links, only: %i[index new create edit update destroy] do
    patch :status, on: :member
    get :image, on: :member
  end
  resources :apps do
    patch "page_presentation", to: "mini_program_appearances#update", as: :page_presentation
    patch :disable, on: :member
    resource :template_message, only: %i[update destroy], controller: "template_messages"
    resources :reply_contents, only: %i[new create edit update] do
      post :media, on: :collection
      get :image, on: :collection
    end
    resource :reply_rules, only: %i[edit update]

    resources :channel_qrcodes, only: %i[new create show edit update]
    resources :fans, controller: "official_account_fans", only: :show do
      post :sync, on: :collection
    end
    resource :official_account_menu, only: [], controller: "official_account_menus" do
      post :publish
      post :pull
      post :media
      get :articles
      get :image
    end
    resources :plugins, only: %i[create update destroy], controller: "app_plugins" do
      post :verify, on: :member
    end
    resource :qrcode, only: :show, controller: "wechat_qrcodes" do
      post :refresh
    end
  end
  resources :administrators, only: %i[index new create edit update]
  resource :personal_appearance, only: %i[update destroy], controller: "personal_appearance"
  namespace :system_settings do
    resource :wechat_pay, only: %i[edit update], controller: "wechat_pay"
    resource :map, only: %i[edit update], controller: "map"
    resource :organization, only: %i[edit update], controller: "organization" do
      get :image
    end
    resource :contact, only: %i[edit update], controller: "contact"
    resource :storage, only: %i[edit update], controller: "storage"
    resource :wecom_notifications, only: %i[edit update], controller: "wecom_notifications"
    resource :appearance, only: %i[edit update], controller: "appearance"
  end
  # 兼容旧存储页的书签和已打开的表单。
  resource :system_settings, only: %i[edit update], controller: "system_settings/storage"
  resources :system_logs, only: :index
  get "payment_records", to: "financial_records#index", defaults: { kind: "payments" }
  get "refund_records", to: "financial_records#index", defaults: { kind: "refunds" }
  resources :operation_logs, only: %i[index show]
  resources :membership_levels, except: %i[show destroy], constraints: { id: /[1-9]\d*/ } do
    patch :status, on: :member
  end
  get "membership_roster", to: "membership_rosters#index"
  resource :membership_settings, only: %i[show update]
  resources :point_accounts, only: :index
  resources :point_flows, only: :index
  resource :point_settings, only: %i[show update]
  resources :users, only: %i[index show] do
    resources :patients, only: %i[index show]
    resource :membership, only: :show do
      post :gift
      post :review
      post :fee_review
    end
    resources :points, only: %i[index new create] do
      get :correct, on: :member
      post :preview, on: :collection
    end
  end
end
