require "minitest/autorun"
require "open3"

# Pure browser-script behaviour: no Rails or database needed.
class AdminSettingDraftsTest < Minitest::Test
  SCRIPT = File.expand_path("../javascript/admin_setting_drafts.js", __dir__)

  def test_warns_before_losing_a_draft_and_reveals_the_rejected_segment
    skip "node is not installed" unless system("node", "--version", out: File::NULL, err: File::NULL)
    output, status = Open3.capture2e("node", SCRIPT)
    assert status.success?, output
  end
end
