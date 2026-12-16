module Admins::OfficialAccountMenusHelper
  MENU_FIELD_LABELS = {
    "name" => "名称", "type" => "动作类型", "url" => "跳转地址", "appid" => "小程序 AppID",
    "pagepath" => "小程序页面", "key" => "回复标识", "media_id" => "素材 ID",
    "article_id" => "文章 ID", "value" => "内容", "legacy" => "微信原有动作"
  }.freeze

  def menu_differences(submitted, observed, parent = [])
    changes = []
    [ submitted.size, observed.size ].max.times do |index|
      before = submitted.fetch(index, {})
      after = observed.fetch(index, {})
      next if before == after

      path = parent + [ index + 1 ]
      position = path.join(" / ")
      keys = before.keys | after.keys
      if before.empty? || after.empty?
        changes << [ position, "菜单项", before["name"], after["name"] ]
        keys -= [ "name" ]
      end

      (keys - [ "sub_button" ]).each do |key|
        next if before[key] == after[key]
        changes << [ position, MENU_FIELD_LABELS.fetch(key, key), before[key], after[key] ]
      end
      changes.concat(menu_differences(before.fetch("sub_button", []), after.fetch("sub_button", []), path))
    end
    changes
  end
end
