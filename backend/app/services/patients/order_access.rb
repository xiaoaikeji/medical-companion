module Patients
  # The order adapter supplies locked facts. Saving a number is never consent.
  class OrderAccess
    Facts = Data.define(:id, :version, :user_id, :patient_id, :service_id, :hospital_id, :campus_id,
      :location_revision, :taker_id, :taker_user_id, :attempt_no, :assignment, :status, :ended_at, :eligible, :materials) do
      def scope = [ id, user_id, patient_id, service_id, hospital_id, campus_id, location_revision ]
      def assignment_key = [ *scope, taker_id, taker_user_id, attempt_no ]
    end

    def initialize(session, source: Appointments::PatientOrders.new)
      raise Denied unless session.is_a?(Session)

      @session, @source = session, source
    end

    # The actual list is confirmed for this person and location. Only the subset
    # the assignee needs to read requires consent. A project preset is not proof.
    def self.requirements(order, required:, to_view:)
      raise Denied unless order.is_a?(Facts) && types?(required) && types?(to_view) && (to_view - required).empty?

      { "scope" => order.scope, "required_documents" => required, "view_documents" => to_view,
        "authorized_documents" => [], "revisions" => {} }
    end

    def self.types?(types)
      types.is_a?(Array) && types.uniq == types && (types - Patient::DOCUMENTS.keys).empty?
    end

    # Called under the same account and patient locks as the correction. The
    # adapter must lock *all* open orders, including those still unassigned.
    # replace_materials! checks the version and advances it in this transaction.
    def self.revoke_open!(source, patient, types, owner)
      orders = source&.lock_open_for!(patient: patient)
      raise Denied, "暂时无法核对未完成订单" unless orders.is_a?(Array)

      orders.each do |order|
        raise Denied unless order.is_a?(Facts) && order.user_id == owner.id && order.patient_id == patient.id

        data = order.materials
        next if data.nil?

        raise Denied unless data.is_a?(Hash) && types?(data["authorized_documents"]) && data["revisions"].is_a?(Hash)

        removed = data["authorized_documents"] & types
        next if removed.empty?

        values = data.merge("authorized_documents" => data["authorized_documents"] - removed,
          "revisions" => data["revisions"].except(*removed.map(&:to_s)))
        raise Denied unless source.replace_materials!(order, values) == true

        removed.each { |type| Audit.write!("invalidate", owner, patient, type: type, reason: "correct", order_id: order.id) }
      end
    end

    def review(id)
      with_order(id, owner: true) do |order, patient, _|
        needed = order.materials.fetch("required_documents")
        missing = needed.reject { |type| patient.public_send(Patient::DOCUMENTS.fetch(type)).present? }
        allowed = self.class.authorized(order, patient)
        { required: needed, missing: missing, authorized: allowed, pending: order.materials.fetch("view_documents") - allowed,
          ticket: verifier.generate(basis(order, patient), expires_in: 20.minutes) }
      end
    end

    def decide!(id, type:, allow:, ticket:)
      with_order(id, owner: true) do |order, patient, actor|
        raise Denied unless Patient::DOCUMENTS.key?(type) && [ true, false ].include?(allow) && order.materials.fetch("view_documents").include?(type)
        unless ticket.is_a?(String) && verifier.verified(ticket) == basis(order, patient)
          raise Conflict, "订单、承接人或资料已变化，请重新核对"
        end

        field = Patient::DOCUMENTS.fetch(type)
        raise Denied if allow && patient.public_send(field).blank?
        types = self.class.authorized(order, patient)
        next if types.include?(type) == allow

        types = allow ? types + [ type ] : types - [ type ]
        values = order.materials.merge("authorized_documents" => types, "assignment" => order.assignment_key,
          "revisions" => types.to_h { |key| [ key.to_s, patient[Patient::REVISIONS.fetch(key)] ] })
        raise Denied unless @source.replace_materials!(order, values, session: @session) == true

        Audit.write!(allow ? "grant" : "revoke", actor, patient, order_id: order.id, type: type)
        nil
      end
    end

    def check_materials!(id, attempt: nil, version: nil)
      with_order(id, owner: false, attempt: attempt, version: version) do |order, patient, _|
        materials = order.materials
        if materials.fetch("required_documents").any? { |type| patient.public_send(Patient::DOCUMENTS.fetch(type)).blank? }
          raise Conflict, "请下单人补充所需资料"
        end
        raise Conflict, "请下单人确认本单资料授权" if (materials.fetch("view_documents") - self.class.authorized(order, patient)).any?

        true
      end
    end

    def read!(id, type:, attempt: nil, version: nil)
      with_order(id, owner: false, attempt: attempt, version: version) do |order, patient, actor|
        raise Denied unless Patient::DOCUMENTS.key?(type) && self.class.authorized(order, patient).include?(type)

        Audit.write!("read", actor, patient, order_id: order.id, type: type, reason: "fulfill")
        patient.public_send(Patient::DOCUMENTS.fetch(type))
      end
    end

    private

    def with_order(id, owner:, attempt: nil, version: nil)
      @session.transaction do |actor, identity|
        number = Directory.id(id)
        raise Denied unless number && @source

        order = @source.lock_current!(number)
        raise Denied unless order.is_a?(Facts) && order.id == number && order.eligible == true
        raise Denied unless order.status.in?(%w[pending_confirmation scheduled in_service]) && order.ended_at.nil?
        raise Denied unless order.assignment == "accepted" && order.attempt_no.is_a?(String) && order.attempt_no.present?
        ids = [ order.user_id, order.patient_id, order.service_id, order.taker_id, order.taker_user_id ]
        raise Denied unless (ids + [ order.hospital_id, order.campus_id ].compact).all? { |key| key.is_a?(Integer) && Directory.id(key) }
        raise Denied unless [ order.version, order.location_revision ].all? { |v| v.is_a?(Integer) && v >= 0 }

        raise Denied unless owner || (attempt == order.attempt_no && version == order.version)
        taker = Taker.live.lock("FOR SHARE NOWAIT").find_by!(id: order.taker_id, status: [ 1, 4 ])
        raise Denied if !taker.user_id || taker.user_id != order.taker_user_id || taker.user_id == order.user_id
        raise Denied unless User.where(id: [ taker.user_id, order.user_id ], status: "active").lock("FOR SHARE NOWAIT").pluck(:id).size == 2
        if owner
          raise Denied unless actor.id == order.user_id
        else
          raise Denied unless actor.id == taker.user_id && @source.current_taker?(identity, taker) == true
        end

        validate_materials!(order)
        patient = Patient.active.lock("FOR SHARE NOWAIT").find_by!(id: order.patient_id, user_id: order.user_id)
        yield order, patient, actor
      end
    rescue ActiveRecord::LockWaitTimeout
      raise Conflict, "订单资料正在更新，请重新核对"
    end

    def validate_materials!(order)
      materials = order.materials
      raise Denied unless materials.is_a?(Hash) && materials["scope"] == order.scope
      required, view, allowed = materials.values_at("required_documents", "view_documents", "authorized_documents")
      raise Denied unless [ required, view, allowed ].all? { |items| self.class.types?(items) }
      raise Denied unless (view - required).empty? && (allowed - view).empty? && materials["revisions"].is_a?(Hash)
    end

    def self.authorized(order, patient)
      materials = order.materials
      return [] unless materials["assignment"] == order.assignment_key

      materials.fetch("authorized_documents").select do |type|
        materials["revisions"][type.to_s] == patient[Patient::REVISIONS.fetch(type)] &&
          patient.public_send(Patient::DOCUMENTS.fetch(type)).present?
      end
    end

    def basis(order, patient)
      # A signed ticket must not expose internal account or assignment IDs.
      Digest::SHA256.hexdigest([ order.version, order.assignment_key, patient.lock_version ].to_json)
    end

    def verifier = Rails.application.message_verifier("patient-order-materials")
  end
end
