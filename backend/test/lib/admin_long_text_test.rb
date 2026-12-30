require "minitest/autorun"
require "open3"
# Pure browser-script behaviour: no Rails or database needed.
class AdminLongTextTest < Minitest::Test
  SCRIPT = File.expand_path("../javascript/admin_long_text.js", __dir__)
  def test_clamps_only_overflow_and_keeps_the_expanded_state
    skip "node is not installed" unless system("node", "--version", out: File::NULL, err: File::NULL)
    output, status = Open3.capture2e("node", SCRIPT)
    assert status.success?, output
  end
end
