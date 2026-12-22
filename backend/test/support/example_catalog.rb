module ExampleCatalog
  def self.kinds = { "product" => "商品", "service" => "服务", "plan" => "套餐" }
  def self.permissions(admin, scope, kind) = scope.global_admin? ? %i[read manage select all_logs] : []
  def self.positions(kind) = %w[首页 目录]
  def self.allowed?(admin, scope) = scope.global_admin?

  class Source
    attr_accessor :kind, :rows

    def initialize(kind, rows)
      @kind, @rows = kind, rows
    end

    def label = kind ? ExampleCatalog.kinds.fetch(kind) : "项目"
    def allowed?(admin, scope) = ExampleCatalog.allowed?(admin, scope)
    def items(admin) = rows
    def referenced?(id) = rows.any? { |item| item.category_id == id && item.active }
  end
end
