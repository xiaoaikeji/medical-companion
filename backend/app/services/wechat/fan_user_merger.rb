module Wechat
  module FanUserMerger
    module_function

    def pure_fan_user?(user, allowed_appids:, unionid: nil)
      return false unless user && user.platform == "wechat" && user.status == "active"
      return false if user.last_login_at.present?
      return false if user.nickname.present? || user.avatar_url.present?
      return false if ActiveStorage::Attachment.exists?(record_type: "User", record_id: user.id)
      return false if user.mobile.present? || user.mobile_verified_at.present?
      return false if user.login_profile.present?

      identities = user.user_apps.includes(:app).to_a
      return false if identities.empty?

      normalized_unionid = unionid&.to_s&.strip&.presence
      valid_identities = identities.all? do |ua|
        ua.provider == "wechat" &&
          ua.app&.app_type == "official_account" &&
          allowed_appids.include?(ua.appid) &&
          ua.status == "active" &&
          ua.sign_in_count.zero? &&
          ua.last_sign_in_at.nil? &&
          ua.sessions.blank? &&
          ua.first_entry.blank? &&
          (normalized_unionid.nil? || ua.unionid.blank? || ua.unionid == normalized_unionid)
      end
      return false unless valid_identities
      return false if user.business_history?
      return false if Notification.where(subject_type: "User", subject_id: user.id).exists?
      return false if Log.where("(actor_type = 'User' AND actor_id = :id) OR (target_type = 'User' AND target_id = :id)", id: user.id).exists?

      true
    end

    def mergeable_pure_fan?(fan_user, target:, allowed_appids:, unionid: nil)
      return false if fan_user.nil? || target.nil? || fan_user.id == target.id || target.platform != "wechat" || target.status == "cancelled"
      return false unless pure_fan_user?(fan_user, allowed_appids: allowed_appids, unionid: unionid)

      (fan_user.user_apps.pluck(:appid) & target.user_apps.pluck(:appid)).empty?
    end

    def merge_pure_fan!(fan_user, **options)
      User.transaction(requires_new: true) { merge_locked!(fan_user, **options) }
    end

    def merge_locked!(fan_user, into:, allowed_appids:, unionid:, reason:, actor: nil)
      group = MiniProgramLoginSettings.trusted_group(allowed_appids.first, lock: "FOR SHARE")
      return unless group && group.sort == allowed_appids.sort

      apps = App.wechat_accounts.where(appid: group).select(:id, :open_platform_account_id).order(:id).to_a
      return unless UserIdentity.confirmed_group?(apps, group)

      locked = User.where(id: [ fan_user.id, into.id ]).order(:id).lock.index_by(&:id)
      source = locked[fan_user.id]
      target = locked[into.id]
      return unless source && target && unionid.present?

      fan_identities = source.user_apps.order(:id).lock.to_a
      return unless fan_identities.any? { |identity| identity.unionid == unionid }
      return unless target.user_apps.where(provider: "wechat", appid: allowed_appids, unionid: unionid).exists?
      return unless mergeable_pure_fan?(source, target: target, allowed_appids: allowed_appids, unionid: unionid)

      updated = UserApp.where(id: fan_identities.map(&:id), user_id: source.id).update_all(user_id: target.id, updated_at: Time.current)
      raise ActiveRecord::StaleObjectError.new(source, "merge") unless updated == fan_identities.size

      source.reload
      if source.user_apps.exists? || source.business_history?
        raise ActiveRecord::RecordNotDestroyed.new("原粉丝用户仍有关联记录", source)
      end

      source.destroy!
      Log.record!(
        category: "wechat",
        source: actor ? "admin" : "system",
        action: "wechat.fan_user_merge",
        actor: actor,
        target: target,
        status: "success",
        details: { merged_user_id: source.id, reattached_user_app_ids: fan_identities.map(&:id), reason: reason }
      )
      target
    end

    private_class_method :merge_locked!

    def audit
      unionids = UserApp.where(provider: "wechat")
        .where("NULLIF(BTRIM(unionid), '') IS NOT NULL")
        .group(:unionid)
        .having("COUNT(DISTINCT user_id) > 1")
        .order(:unionid)
        .pluck(:unionid)

      wechat_settings = Setting.find_by(key: "wechat")&.settings
      groups = MiniProgramLoginSettings.groups(wechat_settings&.[](MiniProgramLoginSettings::FIELD))
      apps_by_appid = App.wechat_accounts.select(:id, :appid, :app_type, :nickname, :open_platform_account_id).index_by(&:appid)

      mergeable = []
      conflicts = []

      unionids.each do |unionid|
        identities = UserApp.where(provider: "wechat", unionid: unionid).includes(:user, :app, :official_account_fan).order(:id).to_a
        by_group = identities.group_by { |ua| groups.index { |group| group.include?(ua.appid) } }
        ungrouped = by_group.delete(nil) || []

        if ungrouped.any? || by_group.keys.size > 1
          conflicts << conflict_entry(
            unionid: unionid,
            reason: "sharing_not_allowed",
            identities: ungrouped.any? ? (ungrouped + by_group.values.flatten) : identities
          )
          next if ungrouped.any? && by_group.empty?
        end

        by_group.each do |group_index, group_identities|
          next unless group_identities.map(&:user_id).uniq.size > 1

          group_appids = groups[group_index]
          group_apps = group_appids.filter_map { |appid| apps_by_appid[appid] }
          unless UserIdentity.confirmed_group?(group_apps, group_appids)
            conflicts << conflict_entry(unionid: unionid, reason: "open_platform_mismatch", identities: group_identities, sharing_group: group_appids)
            next
          end

          users = group_identities.map(&:user).uniq(&:id).sort_by(&:id)
          pure_fans, targets = users.partition { |user| pure_fan_user?(user, allowed_appids: group_appids, unionid: unionid) }

          if targets.size > 1
            conflicts << conflict_entry(unionid: unionid, reason: "multiple_target_users", identities: group_identities, sharing_group: group_appids)
          elsif targets.empty?
            conflicts << conflict_entry(unionid: unionid, reason: "no_mini_program_target", identities: group_identities, sharing_group: group_appids)
          else
            target = targets.first
            all_appids = target.user_apps.pluck(:appid) + pure_fans.flat_map { |fan| fan.user_apps.pluck(:appid) }
            if all_appids.uniq.size != all_appids.size
              conflicts << conflict_entry(unionid: unionid, reason: "duplicate_app_binding", identities: group_identities, sharing_group: group_appids)
            else
              mergeable << {
                unionid: unionid,
                sharing_group: group_appids,
                target_user_id: target.id,
                target_user_no: target.user_no,
                source_user_ids: pure_fans.map(&:id),
                reattach_user_app_ids: pure_fans.flat_map { |fan| fan.user_apps.order(:id).pluck(:id) }
              }
            end
          end
        end
      end

      {
        summary: {
          total_multi_user_unionids: unionids.size,
          mergeable_unionid_count: mergeable.size,
          mergeable_fan_user_count: mergeable.sum { |entry| entry[:source_user_ids].size },
          conflict_count: conflicts.size,
          conflict_reasons: conflicts.group_by { |c| c[:reason] }.transform_values(&:size)
        },
        mergeable: mergeable,
        conflicts: conflicts
      }
    end

    def apply!(dry_run: true, actor: nil)
      report = audit
      return report.merge(applied_merges: []) if dry_run

      applied = []
      report[:mergeable].each do |entry|
        UserApp.transaction(requires_new: true) do
          wechat_settings = Setting.where(key: "wechat").lock("FOR SHARE").pick(:settings)
          groups = MiniProgramLoginSettings.groups(wechat_settings&.[](MiniProgramLoginSettings::FIELD))
          group = groups.find { |members| members.sort == entry[:sharing_group].sort }
          next unless group

          group_apps = App.wechat_accounts.where(appid: group).select(:id, :appid, :open_platform_account_id).to_a
          next unless UserIdentity.confirmed_group?(group_apps, group)

          UserIdentity.lock_unionid!(entry[:unionid])
          all_ids = ([ entry[:target_user_id] ] + entry[:source_user_ids]).uniq.sort
          locked_users = User.where(id: all_ids).order(:id).lock.index_by(&:id)
          target = locked_users[entry[:target_user_id]]
          next unless target
          current_ids = UserApp.where(provider: "wechat", appid: group, unionid: entry[:unionid])
            .order(:id).lock.pluck(:user_id).uniq.sort
          next unless current_ids == all_ids

          entry[:source_user_ids].each do |source_id|
            source = locked_users[source_id]
            next unless source
            reattached_ids = source.user_apps.order(:id).pluck(:id)
            next unless merge_pure_fan!(source, into: target, allowed_appids: group, unionid: entry[:unionid], reason: "historical_duplicate", actor: actor)
            applied << { target_user_id: target.id, target_user_no: target.user_no, merged_user_id: source.id, reattached_user_app_ids: reattached_ids }
          end
        end
      end

      audit.merge(applied_merges: applied)
    end

    def conflict_entry(unionid:, reason:, identities:, sharing_group: nil)
      {
        unionid_digest: Digest::SHA256.hexdigest(unionid).first(12),
        reason: reason,
        sharing_group: sharing_group,
        user_ids: identities.map(&:user_id).uniq.sort,
        appids: identities.map(&:appid).uniq.sort
      }
    end
    private_class_method :conflict_entry
  end
end
