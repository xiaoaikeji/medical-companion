namespace :wechat do
  namespace :identities do
    desc "Read-only audit of duplicate WeChat users sharing the same UnionID"
    task audit: :environment do
      report = Wechat::FanUserMerger.audit
      summary = report[:summary]
      puts "Multi-user UnionIDs: #{summary[:total_multi_user_unionids]}"
      puts "Mergeable UnionIDs: #{summary[:mergeable_unionid_count]} (pure-fan users: #{summary[:mergeable_fan_user_count]})"
      puts "Conflicts: #{summary[:conflict_count]} (#{summary[:conflict_reasons].inspect})"

      report[:mergeable].each do |entry|
        puts "  [MERGEABLE] target=#{entry[:target_user_id]} (#{entry[:target_user_no]}) <- sources=#{entry[:source_user_ids].inspect} user_apps=#{entry[:reattach_user_app_ids].inspect} group=#{entry[:sharing_group].inspect}"
      end
      report[:conflicts].each do |conflict|
        puts "  [CONFLICT] reason=#{conflict[:reason]} unionid_digest=#{conflict[:unionid_digest]} users=#{conflict[:user_ids].inspect} appids=#{conflict[:appids].inspect}"
      end
    end

    desc "Merge pure-fan duplicate WeChat users into matching mini-program users (set APPLY=1 to execute)"
    task merge: :environment do
      dry_run = ENV["APPLY"] != "1"
      result = Wechat::FanUserMerger.apply!(dry_run: dry_run)
      summary = result[:summary]
      puts "Mode: #{dry_run ? 'DRY RUN (pass APPLY=1 to commit)' : 'APPLIED'}"
      puts "Applied merges: #{result[:applied_merges].size}"
      result[:applied_merges].each do |m|
        puts "  merged user ##{m[:merged_user_id]} -> user ##{m[:target_user_id]} (#{m[:target_user_no]}), user_apps=#{m[:reattached_user_app_ids].inspect}"
      end
      puts "Remaining multi-user UnionIDs: #{summary[:total_multi_user_unionids]} (mergeable=#{summary[:mergeable_unionid_count]}, conflicts=#{summary[:conflict_count]} #{summary[:conflict_reasons].inspect})"
    end
  end
end
