namespace :api do
  post "wechat/pay/:version/:config_ref/:kind", to: "wechat_payment_notifications#create", as: :wechat_payment_notification,
    constraints: { version: /v[23]/, config_ref: /[a-f0-9]{64}/, kind: /payment|refund/ }, format: false
  get "wechat/official_accounts/:appid/messages", to: "wechat_official_account_messages#verify", as: :wechat_official_account_messages
  post "wechat/official_accounts/:appid/messages", to: "wechat_official_account_messages#create"
  get "apps/:provider/:appid/configuration", to: "app_configurations#show", as: :app_configuration
  get "apps/:provider/:appid/configuration/images/:id/:key", to: "app_configurations#image",
    as: :app_configuration_image, constraints: { id: /\d+/, key: /[\w.]+/ }, format: false
  get "apps/:provider/:appid/configuration/organization/image/:key", to: "app_configurations#organization_image",
    as: :app_organization_image, constraints: { key: /[\w.]+/ }, format: false
  get "avatars/:signed_id", to: "user_avatars#show", as: :user_avatar, format: false

  scope "apps/wechat/:appid", module: :mini_program, as: :mini_program do
    post "account/reregistration", to: "reregistrations#create", format: false
    resource :session, only: %i[create destroy]
    get "session/role", to: "session_roles#show", format: false
    post "session/role/staff", to: "session_roles#staff", format: false
    post "session/role/user", to: "session_roles#user", format: false
    resource :me, only: %i[show update], controller: :profiles
    get "account/cancellation/progress", to: "account_cancellations#progress", format: false
    get "account/cancellation/check", to: "account_cancellations#check", format: false
    post "account/cancellation/preview", to: "cancellation_previews#preview", format: false
    post "account/cancellation/benefits/confirm", to: "cancellation_previews#confirm", format: false
    post "account/cancellation/intent", to: "account_closures#intent", format: false
    post "account/cancellation/confirm", to: "account_closures#create", format: false
    get "income", to: "income#show", format: false
    get "income/entries", to: "income#entries", format: false
    get "withdrawals", to: "income#withdrawals", format: false
    get "withdrawals/rules", to: "income#rules", format: false
    post "withdrawals/preview", to: "income#preview", format: false
    post "withdrawals", to: "income#create", format: false
    get "withdrawals/:number", to: "income#withdrawal", format: false
    post "withdrawals/:number/cancel", to: "income#cancel", format: false
    resource :points, only: :show, controller: :points, format: false
    resources :coupons, only: %i[index show], format: false
    resources :coupon_offers, only: :index, format: false do
      post :claim, on: :member
    end
    resources :membership_purchases, only: :index, format: false
    post "membership_purchases/quote", to: "membership_fees#quote", format: false
    post "membership_purchases", to: "membership_fees#create", format: false
    get "membership_purchases/:id/refunds", to: "purchase_refunds#fees", format: false
    post "membership_purchases/:id/refunds/preview", to: "purchase_refund_actions#fee_preview", format: false
    post "membership_purchases/:id/refunds", to: "purchase_refund_actions#fee_request", format: false
    get "appointments/status/:status", to: "appointments#index", format: false,
      constraints: { status: /pending_payment|scheduled|in_service|completed/ }
    resources :appointments, only: %i[index show], param: :number, format: false
    post "appointments/options", to: "appointment_intakes#options", format: false
    post "appointments/preview", to: "appointment_intakes#preview", format: false
    post "appointments", to: "appointment_intakes#create", format: false
    post "appointments/:number/payment/cover", to: "appointment_covers#create", format: false
    get "appointments/:number/review", to: "appointment_feedback#review", as: :appointment_review, format: false
    post "appointments/:number/review", to: "appointment_reviews#create", format: false
    get "appointments/:number/complaints", to: "appointment_feedback#complaints", as: :appointment_complaints, format: false
    post "appointments/:number/complaints", to: "appointment_complaints#create", format: false
    post "appointments/:number/complaints/withdraw", to: "appointment_complaints#withdraw", format: false
    get "appointments/:number/overtime", to: "appointment_overtimes#show", format: false
    post "appointments/:number/overtime/preview", to: "appointment_overtimes#preview", format: false
    post "appointments/:number/overtime/proposal", to: "appointment_overtimes#proposal", format: false
    post "appointments/:number/overtime/response", to: "appointment_overtimes#response_to_offer", format: false
    post "appointments/:number/overtime/purchase", to: "appointment_overtimes#purchase", format: false
    get "appointments/:number/supplements", to: "appointment_supplements#index", as: :appointment_supplements, format: false
    get "appointments/:number/supplements/:segment_number", to: "appointment_supplements#show",
      as: :appointment_supplement, format: false
    post "appointments/:number/payment/checkout", to: "appointment_payments#checkout", format: false
    post "appointments/:number/payment/query", to: "appointment_payments#query", format: false
    post "appointments/:number/supplements/:segment_number/payment/checkout", to: "appointment_payments#checkout", format: false
    post "appointments/:number/supplements/:segment_number/payment/query", to: "appointment_payments#query", format: false
    get "appointments/:number/refunds", to: "appointment_refunds#index", as: :appointment_refunds, format: false
    get "appointments/:number/supplements/:segment_number/refunds", to: "appointment_refunds#index",
      as: :appointment_supplement_refunds, format: false
    get "appointments/:number/refund_estimate", to: "appointment_estimates#show", format: false
    get "appointments/:number/supplements/:segment_number/refund_estimate", to: "appointment_estimates#show", format: false
    post "appointments/:number/refunds/preview", to: "appointment_refund_actions#preview", format: false
    post "appointments/:number/refunds", to: "appointment_refund_actions#create", format: false
    post "appointments/:number/supplements/:segment_number/refunds/preview", to: "appointment_refund_actions#preview", format: false
    post "appointments/:number/supplements/:segment_number/refunds", to: "appointment_refund_actions#create", format: false
    get "appointments/:number/benefit_requests", to: "appointment_benefits#benefit_requests", format: false
    get "appointments/:number/pass_returns", to: "appointment_benefits#pass_returns", format: false
    post "appointments/:number/benefit_requests/preview", to: "appointment_benefit_actions#preview_benefits", format: false
    post "appointments/:number/benefit_requests", to: "appointment_benefit_actions#request_benefits", format: false
    post "appointments/:number/pass_returns/preview", to: "appointment_benefit_actions#preview_pass", format: false
    post "appointments/:number/pass_returns", to: "appointment_benefit_actions#request_pass", format: false
    get "appointments/:number/materials", to: "appointment_progress#materials", format: false
    get "appointments/:number/materials/review", to: "appointment_materials#review", format: false
    post "appointments/:number/materials/supply", to: "appointment_materials#supply", format: false
    post "appointments/:number/materials/consent", to: "appointment_materials#consent", format: false
    post "appointments/:number/cancellation", to: "appointment_cancellations#create", format: false
    get "appointments/:number/completion", to: "appointment_progress#completion", format: false
    post "appointments/:number/completion/early_agreement", to: "appointment_completions#early_agreement", format: false
    post "appointments/:number/completion/confirm", to: "appointment_completions#confirm", format: false
    post "appointments/:number/change/request", to: "appointment_changes#create", format: false
    post "appointments/:number/change/receipt", to: "appointment_changes#receipt", format: false
    post "appointments/:number/change/response", to: "appointment_changes#answer", format: false
    post "appointments/:number/coordination/receipt", to: "appointment_coordinations#receipt", format: false
    post "appointments/:number/coordination/response", to: "appointment_coordinations#answer", format: false
    post "appointments/:number/coordination/checkout/options", to: "appointment_coordinated_checkouts#options", format: false
    post "appointments/:number/coordination/checkout/preview", to: "appointment_coordinated_checkouts#preview", format: false
    post "appointments/:number/coordination/checkout/confirm", to: "appointment_coordinated_checkouts#confirm", format: false
    resources :point_batches, only: :index, format: false
    resources :point_operations, only: :index, format: false
    resources :pass_purchases, only: :index, format: false
    get "pass_purchases/:id/refunds", to: "purchase_refunds#passes", format: false
    post "pass_purchases/:id/refunds/preview", to: "purchase_refund_actions#pass_preview", format: false
    post "pass_purchases/:id/refunds", to: "purchase_refund_actions#pass_request", format: false
    post "pass_purchases/:purchase_id/gift/status", to: "pass_gifts#progress", format: false
    resources :pass_cards, only: %i[index show], format: false
    post "pass_cards/:id/gift/preview", to: "pass_gifts#preview", format: false
    post "pass_cards/:id/gift", to: "pass_gifts#create", format: false
    post "pass_cards/:id/gift/status", to: "pass_gifts#progress", format: false
    post "pass_cards/:id/gift/withdraw", to: "pass_gifts#withdraw", format: false
    post "pass_gifts/preview", to: "pass_gifts#inspect_gift", format: false
    post "pass_gifts/receive", to: "pass_gifts#receive", format: false
    post "pass_gifts/status", to: "pass_gifts#receipt", format: false
    resources :pass_offers, only: :index, format: false
    post "pass_offers/:id/quote", to: "pass_offers#quote", format: false
    post "pass_offers/:id/cover/preview", to: "pass_covers#preview", format: false
    post "pass_offers/:id/cover", to: "pass_covers#create", format: false
    get "membership/benefits", to: "membership_benefits#index", format: false
    resource :membership, only: %i[show create] do
      get :quote
    end
    resource :phone_binding, only: :create
    resources :entry_scenes, only: :create
    resources :public_areas, only: :index
    resources :areas, only: :index
    patch "area_selection", to: "areas#select_area", as: :area_selection
    resources :hospitals, only: :index
    get "patients/archived", to: "patient_actions#archived", format: false
    post "patients/:id/archive", to: "patient_actions#archive", format: false
    post "patients/:id/restore", to: "patient_actions#restore", format: false
    get "patients/:id/documents", to: "patient_actions#documents", format: false
    post "patients/:id/documents", to: "patient_actions#save_document", format: false
    resources :patients, only: %i[index create show], format: false
    patch "patients/:id", to: "patients#update", format: false
    get "staff/leaves", to: "staff_leaves#index", format: false
    post "staff/leaves/preview", to: "staff_leaves#preview", format: false
    post "staff/leaves", to: "staff_leaves#create", format: false
    post "staff/leaves/:no/withdraw", to: "staff_leaves#withdraw", format: false
    get "staff/availability", to: "staff_leaves#availability", format: false
    post "staff/availability", to: "staff_leaves#change_availability", format: false
    post "staff/appointments/:number/:attempt_no/exit", to: "staff_leaves#request_exit", format: false
    get "staff/appointments/:number/:attempt_no/exit_result", to: "staff_leaves#exit_result", format: false
    get "staff/completed_orders", to: "staff_reviews#completed", format: false
    get "staff/completed_orders/:number/review", to: "staff_reviews#internal", format: false
    post "staff/completed_orders/:number/review", to: "staff_reviews#submit", format: false
    get "staff/reviews", to: "staff_reviews#index", format: false
    get "staff/reviews/:number", to: "staff_reviews#show", format: false
    post "staff/reviews/:number/appeal", to: "staff_reviews#appeal", format: false
    get "staff/compensations", to: "staff_compensations#index", format: false
    get "staff/compensations/:number", to: "staff_compensations#show", format: false
    post "staff/compensations/:number", to: "staff_compensations#create", format: false
    get "staff/appointments/:number/:attempt_no/materials", to: "staff_materials#show", format: false
    post "staff/appointments/:number/:attempt_no/materials/read", to: "staff_materials#read", format: false
    post "membership_purchases/:id/payment/query", to: "purchase_payments#fees", format: false
    post "pass_purchases/:id/payment/query", to: "purchase_payments#passes", format: false
    get "staff/application", to: "staff_applications#show", format: false
    post "staff/application/resubmit", to: "staff_applications#resubmit", format: false
    post "staff/application/skill", to: "staff_applications#skill", format: false
    get "staff/maintenance", to: "staff_maintenance#show", format: false
    post "staff/maintenance/skills", to: "staff_maintenance#skill", format: false
    get "staff/projects", to: "staff_maintenance#projects", format: false
    post "staff/projects/:id/preference", to: "staff_maintenance#preference", format: false
    get "staff/schedule/edit", to: "staff_schedule_edits#show", format: false
    post "staff/schedule/preview", to: "staff_schedule_edits#preview", format: false
    post "staff/schedule/confirm", to: "staff_schedule_edits#confirm", format: false
    get "appointments/:number/complaints/:no/materials", to: "appointment_complaints#materials", format: false
    post "appointments/:number/complaints/:no/materials/read", to: "appointment_complaints#read", format: false
    post "appointments/:number/review/photos", to: "appointment_review_photos#create", format: false
    get "staff/completed_orders/:number/review/photos", to: "staff_review_photos#show", format: false
    post "staff/completed_orders/:number/review/photos", to: "staff_review_photos#create", format: false
    post "staff/reviews/:number/appeal/photos", to: "staff_review_photos#appeal", format: false
    get "appointments/:number/contact", to: "appointment_contacts#show", format: false
    post "appointments/:number/contact", to: "appointment_contacts#create", format: false
    post "appointments/:number/review/photos/read", to: "appointment_review_photo_reads#create", format: false
    get "staff/application/options", to: "staff_applications#options", format: false
    get "staff/application/agreement", to: "staff_applications#agreement", format: false
    post "staff/application", to: "staff_applications#create", format: false
    post "appointments/:number/feedback/read", to: "appointment_service_reports#read", format: false
    post "appointments/:number/feedback/photos/read", to: "appointment_service_reports#photo", format: false
    get "appointments/:number/feedback/status", to: "appointment_feedback_statuses#show", format: false
    post "pass_offers/:id/purchase/preview", to: "pass_reservations#preview", format: false
    post "pass_offers/:id/purchase", to: "pass_reservations#create", format: false
    post "membership_purchases/:id/payment/checkout", to: "purchase_checkouts#fees", format: false
    post "pass_purchases/:id/payment/checkout", to: "purchase_checkouts#passes", format: false
    post "people/:id/reviews/:review_id/photos/read", to: "people_catalog#review_photo", format: false
    get "staff/profile", to: "staff#profile", format: false
    get "staff/invitations", to: "staff_orders#invitations", format: false
    get "staff/invitations/:number/:attempt_no", to: "staff_orders#invitation", format: false
    post "staff/invitations/:number/:attempt_no/response", to: "staff_orders#answer", format: false
    get "staff/appointments", to: "staff_orders#appointments", format: false
    get "staff/appointments/:number/:attempt_no", to: "staff_orders#appointment", format: false
    post "appointments/:number/start_code", to: "appointment_start_codes#create", format: false
    post "staff/appointments/:number/:attempt_no/arrival", to: "staff_fulfillments#arrival", format: false
    post "staff/appointments/:number/:attempt_no/contact", to: "staff_fulfillments#contact", format: false
    post "staff/appointments/:number/:attempt_no/absence", to: "staff_fulfillments#absence", format: false
    post "staff/appointments/:number/:attempt_no/start", to: "staff_fulfillments#start", format: false
    post "staff/appointments/:number/:attempt_no/completion", to: "staff_fulfillments#completion", format: false
    post "staff/appointments/:number/:attempt_no/interrupt", to: "staff_fulfillments#interrupt", format: false
    get "staff/appointments/:number/:attempt_no/overtime", to: "staff_overtimes#show", format: false
    post "staff/appointments/:number/:attempt_no/overtime/preview", to: "staff_overtimes#preview", format: false
    post "staff/appointments/:number/:attempt_no/overtime/proposal", to: "staff_overtimes#proposal", format: false
    post "staff/appointments/:number/:attempt_no/overtime/response", to: "staff_overtimes#response_to_offer", format: false
    post "staff/appointments/:number/:attempt_no/supplements/:segment_number/enter", to: "staff_overtimes#enter", format: false
    post "staff/appointments/:number/:attempt_no/supplements/:segment_number/finish", to: "staff_overtimes#finish", format: false
    get "staff/schedule", to: "staff#schedule", format: false
    %w[people services].each do |collection|
      scope defaults: { collection: collection }, format: false do
        post "#{collection}/:id/view", to: "catalog_views#create"
        get "#{collection}/favorites", to: "favorites#index"
        get "#{collection}/:id/favorite", to: "favorites#show"
        post "#{collection}/:id/favorite", to: "favorites#update"
      end
    end
    resources :people, only: %i[index show], controller: :people_catalog, format: false
    resources :services, only: %i[index show], format: false
    get "services/:id/cover/:key", to: "services#cover", as: :service_cover,
      constraints: { id: /[1-9]\d*/, key: /[a-f0-9]{64}/ }, format: false
    get "people/:id/availability", to: "people#availability", format: false
  end
end
