require "test_helper"

class StarterDemoSettingsTest < ActiveSupport::TestCase
  test "deployment setting overrides credentials and absence defaults to normal operation" do
    credentials = Rails.application.credentials
    had_setting = credentials.keys.include?(:starter_demo_mode)
    original_setting = credentials[:starter_demo_mode]
    original_env = ENV.delete("STARTER_DEMO_MODE")

    credentials.delete(:starter_demo_mode)
    refute StarterDemo.enabled?
    credentials[:starter_demo_mode] = true
    assert StarterDemo.enabled?
    ENV["STARTER_DEMO_MODE"] = "0"
    refute StarterDemo.enabled?
    credentials[:starter_demo_mode] = false
    ENV["STARTER_DEMO_MODE"] = "1"
    assert StarterDemo.enabled?
  ensure
    ENV["STARTER_DEMO_MODE"] = original_env
    if had_setting
      credentials[:starter_demo_mode] = original_setting
    else
      credentials.delete(:starter_demo_mode)
    end
  end
end
