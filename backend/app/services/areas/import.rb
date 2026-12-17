module Areas
  # Input: one full snapshot of a single source, parsed as JSON rows, never executable SQL.
  class Import
    class Invalid < ArgumentError; end
    FIELDS = %i[id parent_id src_id src version name fullname pinyin cidx latitude longitude status is_hot
                last_active_at zip_code created_at updated_at].freeze
    REFRESH = %i[version pinyin cidx latitude longitude zip_code].freeze

    def initialize(rows, zone:)
      @zone = Time.find_zone!(zone)
      raise Invalid, "请选择来源时区" unless @zone
      raise Invalid, "需要一份完整来源快照" unless rows.is_a?(Array) && rows.present?

      parsed = rows.map { |raw| normalize(raw) }
      @source = parsed.first.fetch(:src)
      @rows = parsed.index_by { |r| r[:id] }
      raise Invalid, "批次必须为单一来源" unless parsed.all? { |r| r[:src] == @source }
      raise Invalid, "来源行号或编码重复" unless @rows.size == parsed.size && parsed.pluck(:src_id).uniq.size == parsed.size

      @layers = layers
    end

    def preview
      compare(existing)
    end

    def apply!
      Area.transaction(requires_new: true) do
        # Serialize full snapshots and compare again under the same lock as the writes.
        Area.connection.execute("LOCK TABLE areas IN SHARE ROW EXCLUSIVE MODE")
        current = existing
        report = compare(current)
        raise Invalid, "存在待核差异，未写入：#{report[:review].first(10)}" if report[:review].any?
        ids = current.transform_values(&:id)
        @layers.each do |layer|
          inserts = []
          layer.each do |row|
            code = row.fetch(:src_id)
            if (area = current[code])
              area.assign_attributes(row.slice(*REFRESH))
              area.save! if area.changed?
            else
              parent_code = @rows[row[:parent_id]]&.fetch(:src_id)
              inserts << row.except(:id, :status).merge(parent_id: parent_code && ids.fetch(parent_code))
            end
          end
          next if inserts.empty?

          Area.insert_all!(inserts, returning: %w[id src_id]).each { |r| ids[r.fetch("src_id")] = r.fetch("id") }
        end
        report
      end
    end

    private

    def existing
      Area.where(src: @source).index_by(&:src_id)
    end

    def compare(current)
      incoming = @rows.values.index_by { |r| r[:src_id] }
      review = (current.keys - incoming.keys).map { |code| [ code, "缺失、撤并或更码" ] }
      updated = 0
      incoming.each do |code, row|
        next unless (area = current[code])

        parent = @rows[row[:parent_id]]
        if (parent && current[parent[:src_id]]&.id != area.parent_id) || (!parent && area.parent_id) || (parent && !area.parent_id)
          review << [ code, "父级改变" ]
        end
        review << [ code, "名称不同，核对是否更码" ] unless area.name == row[:name] && area.fullname == row[:fullname]
        updated += 1 if REFRESH.any? { |key| area.public_send(key) != row[key] }
      end
      { source: @source, count: incoming.size, layers: @layers.map(&:size), new: (incoming.keys - current.keys).size,
        changed: updated, review: review }
    end

    def layers
      by_parent = @rows.values.group_by { |row| row[:parent_id] }
      orphans = by_parent.keys.compact - @rows.keys
      raise Invalid, "父地区不存在：#{orphans.first}" if orphans.any?
      levels = []
      rows = by_parent[nil]
      while rows.present?
        levels << rows
        rows = rows.flat_map { |row| by_parent.fetch(row[:id], []) }
      end
      raise Invalid, "地区父链成环" unless levels.sum(&:size) == @rows.size
      levels
    end

    def normalize(raw)
      raise Invalid, "数据格式错误" unless raw.is_a?(Hash)
      row = raw.symbolize_keys
      raise Invalid, "请核对来源字段" unless row.keys.sort == FIELDS.sort
      %i[id src_id parent_id].each do |key|
        value = row[key]
        next if key == :parent_id && value.nil?
        raise Invalid, "无效编号" unless value.is_a?(Integer) && value.between?(key == :parent_id ? 0 : 1, 2**63 - 1)
      end
      row[:parent_id] = nil if row[:parent_id] == 0
      %i[src name fullname version pinyin cidx zip_code].each do |key|
        value = row[key]
        next if value.nil? && !key.in?(%i[src name fullname])
        raise Invalid, "无效文本列：#{key}" unless value.is_a?(String) && value.length <= (key == :zip_code ? 60 : 255)
        raise Invalid, "请补齐来源和地区名" if key.in?(%i[src name fullname]) && value.blank?
      end
      raise Invalid, "来源状态或热门标志异常，请核实" unless row[:status] == 1 && [ 0, 1 ].include?(row[:is_hot])
      row[:is_hot] = row[:is_hot] == 1
      if !row[:latitude].nil? || !row[:longitude].nil?
        { latitude: 90, longitude: 180 }.each do |key, limit|
          number = BigDecimal(row[key].to_s, exception: false)
          raise Invalid, "坐标不完整或越界" unless number&.finite? && number.abs <= limit && number.round(10) == number
          row[key] = number
        end
      end
      %i[created_at updated_at last_active_at].each do |key|
        next if key == :last_active_at && row[key].nil?

        stamp = row[key].to_s
        format = "%Y-%m-%d %H:%M:%S"
        parsed = @zone.strptime(stamp, format)
        raise Invalid, "无效来源时间" unless parsed&.strftime(format) == stamp
        row[key] = parsed
      end
      row
    end
  end
end
