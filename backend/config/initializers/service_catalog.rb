Rails.application.config.to_prepare do
  Catalog.policy = Catalog.source = PeizhenCatalog
end
