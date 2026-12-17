module Api
  module MiniProgram
    class HospitalsController < BaseController
      PAGE_SIZE = 20

      def index
        area = Area.opened.find_by(id: Directory.id(params[:area_id]))
        return render_error(:unprocessable_content, "area_unavailable", "地区未开放，请重新选择") unless area

        unless Directory.booking.settings["hospital_enabled"] == true
          return render json: { status: "closed", items: [], has_more: false, message: "医院列表暂未开启，请联系客服核实" }
        end

        page = Directory.id(params.fetch(:page, 1))
        return render_error(:bad_request, "page_invalid", "页码无效") unless page && page <= 1_000_000
        rows = Hospital.selectable.where(area_id: Area.subtree_ids(area)).matching(params[:q].to_s.strip.first(200))
          .by_position.offset((page - 1) * PAGE_SIZE).limit(PAGE_SIZE + 1).preload(:area).to_a
        items = rows.first(PAGE_SIZE).map do |campus|
          { id: campus.id, name: campus.name, address: campus.address, area_id: campus.area_id, area_name: campus.area.fullname }
        end
        render json: { status: items.empty? ? "empty" : "open", page: page, items: items, has_more: rows.size > PAGE_SIZE,
          message: (items.empty? ? "找不到医院，可手动填写医院全名和院区信息" : nil) }
      end
    end
  end
end
