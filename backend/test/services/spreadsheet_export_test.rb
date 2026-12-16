require "test_helper"

class SpreadsheetExportTest < ActiveSupport::TestCase
  test "identifiers remain strings, formulas stay inert and oversized selections fail" do
    data, count = SpreadsheetExport.build([ [ "00123", "=1+2" ] ], title: "记录", headers: %w[编号 名称]) { |row| row }
    assert_equal 1, count
    Zip::File.open_buffer(data) do |archive|
      xml = archive.read("xl/worksheets/sheet1.xml")
      assert_includes xml, "00123"
      assert_includes xml, "=1+2"
      assert_not_includes xml, "<f>"
    end
    assert_raises(SpreadsheetExport::TooLarge) do
      SpreadsheetExport.build(1..1001, title: "记录", headers: %w[编号]) { |n| [ n ] }
    end
  end

  test "selected IDs cannot bypass the caller's filtered scope" do
    a = Admin.create!(username: "allowed", role: "operator")
    b = Admin.create!(username: "other", role: "operator")
    selection = Struct.new(:params) { include Admins::ExportSelection }.new({ export_scope: "selected", selected_ids: [ a.id.to_s ] })
    scope = Admin.where(id: a.id)
    assert_equal [ a ], selection.send(:export_selection, scope)
    selection.params[:selected_ids] << b.id.to_s
    assert_nil selection.send(:export_selection, scope)
  end
end
