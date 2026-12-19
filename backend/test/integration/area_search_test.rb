require "test_helper"

class AreaSearchTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "list and pickers apply identical normalization without widening scope" do
    sign_in create_authorized_admin!(username: "area_match", role: "super_admin")
    %w[甲市 乙市].each_with_index do |name, index|
      city = Area.create!(enabled: true, src: "test", src_id: 330100 + index, name: name, fullname: name)
      Area.create!(enabled: true, src: "test", src_id: 330200 + index, name: "西湖", fullname: "西湖区",
        pinyin: "xi|hu", parent: city)
    end
    { "|" => 0, " | |　| " => 0, "  " => 4, "Xi | Hu" => 2, "西湖" => 2, "330200" => 1, "3302" => 0 }.each do |word, size|
      get admins_areas_path(q: word)
      assert_response :ok
      assert_select "tbody tr", count: size
      [ admins_area_options_path, admins_booking_area_options_path ].each do |url|
        get url, params: { q: word }
        assert_response :ok
        assert_equal size, response.parsed_body.size
        assert_equal [ "甲市 / 西湖区", "乙市 / 西湖区" ], response.parsed_body.pluck("text") if size == 2
      end
    end
  end
end
