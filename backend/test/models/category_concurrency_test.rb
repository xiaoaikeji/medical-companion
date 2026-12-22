require "test_helper"
require_relative "../support/example_catalog"

class CategoryConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "opposite moves serialize and cannot create a cycle" do
    prior = Catalog.policy
    Catalog.policy = ExampleCatalog
    ids = %w[A B].map { |name| Category.create!(kind: "product", name: name).id }
    ready = Queue.new
    start = Queue.new
    workers = ids.map do |id|
      Thread.new do
        Category.connection_pool.with_connection do
          node = Category.find(id)
          ready << true
          start.pop
          node.update(parent_id: (ids - [ id ]).sole)
        end
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    assert_equal 1, workers.map(&:value).count(true)
    assert_equal 1, Category.where(id: ids, parent_id: nil).count
  ensure
    Catalog.policy = prior
    Category.where(id: ids).delete_all if ids
  end
end
