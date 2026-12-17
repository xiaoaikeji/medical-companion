require "test_helper"

class AreasImportTest < ActiveSupport::TestCase
  def node(id, parent, name, code)
    { id: id, parent_id: parent, src_id: code, src: "示例区划", version: "1", name: name, fullname: name,
      pinyin: "xi|hu", cidx: "0", latitude: "30.1", longitude: "120.1234567890", status: 1,
      is_hot: 0, last_active_at: nil, zip_code: "", created_at: "2026-11-01 12:00:00", updated_at: "2026-11-12 10:00:00" }
  end

  def rows
    [ node(11, 0, "杭州市", 330100), node(15, 11, "西湖区", 330106),
      node(19, 0, "南昌市", 360100), node(21, 19, "西湖区", 360103),
      node(31, 0, "北京市", 110000), node(42, 31, "东城区", 110101) ]
  end

  def import(data = rows) = Areas::Import.new(data, zone: "Asia/Shanghai")

  test "dry run, stable ids, remapped parents, municipalities and searchable branch labels" do
    assert_no_difference("Area.count") { assert_equal [ 3, 3 ], import.preview[:layers] }
    assert_difference("Area.count", 6) { import(rows.reverse).apply! }
    assert_equal [ "南昌市 / 西湖区", "杭州市 / 西湖区" ].sort, Area.matching("西湖").map(&:full_path).sort
    assert_equal 6, Area.matching("xihu").count
    assert_equal "北京市 / 东城区", Area.matching("110101").first.full_path
    first = Area.find_by!(src_id: 330106)
    assert_equal "", first.zip_code
    assert_equal 4, first.created_at.utc.hour
    first.update!(is_hot: true)
    changed = rows.map { |r| r.merge(id: r[:id] + 10, parent_id: r[:parent_id].zero? ? 0 : r[:parent_id] + 10) }
    assert_no_difference("Area.count") { import(changed.shuffle).apply! }
    assert first.reload.is_hot?
    assert_equal "杭州市 / 西湖区", first.full_path
    assert_equal [ first.parent_id, first.id ], Area.subtree_ids(first.parent)
    [ rows.drop(2), rows.map { |r| r[:id] == 15 ? r.merge(parent_id: 19) : r } ].each do |list|
      assert_not_empty import(list).preview[:review]
      assert_raises(Areas::Import::Invalid) { import(list).apply! }
    end
    assert_equal 330100, first.reload.parent.src_id
  end

  test "invalid snapshots and errors during second layer leave no partial data" do
    [ { id: 15 }, { src_id: 330106 }, { parent_id: 55 }, { parent_id: 15 },
      { latitude: 120, longitude: 30 }, { longitude: "nan" }, { latitude: nil }, { status: 0 } ].each do |bad|
      assert_raises(Areas::Import::Invalid) { import([ rows.first.merge(bad) ] + rows.drop(1)).apply! }
    end
    # Raise after inserting the first layer, inside the import transaction.
    calls = 0
    hook = ->(*args) {
      if args.last[:sql].include?('INSERT INTO "areas"')
        calls += 1
        raise "injected interruption" if calls == 1
      end
    }
    assert_no_difference("Area.count") do
      assert_raises(RuntimeError) { ActiveSupport::Notifications.subscribed(hook, "sql.active_record") { import.apply! } }
    end
  end
end
