require "minitest/autorun"
require "open3"

# Pure browser-script behaviour: no Rails or database needed.
class AdminDatepickerPlacementTest < Minitest::Test
  SCRIPT = File.expand_path("../javascript/admin_datepicker_placement.js", __dir__)

  def test_popup_calendar_side_height_and_cleanup
    skip "node is not installed" unless system("node", "--version", out: File::NULL, err: File::NULL)
    output, status = Open3.capture2e("node", SCRIPT)
    assert status.success?, output
  end
end
