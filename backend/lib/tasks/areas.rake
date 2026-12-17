namespace :areas do
  desc "只读预检完整 JSON 区划快照：FILE=... SOURCE_ZONE=Asia/Shanghai"
  task preview: :environment do
    puts Areas::Import.new(JSON.parse(File.read(ENV.fetch("FILE"))), zone: ENV.fetch("SOURCE_ZONE")).preview.to_json
  end

  desc "按核对过的 SHA256 写入 JSON 区划快照"
  task import: :environment do
    input = File.binread(ENV.fetch("FILE"))
    abort "快照已变更，请重新预检" unless Digest::SHA256.hexdigest(input) == ENV.fetch("SHA256")
    puts Areas::Import.new(JSON.parse(input), zone: ENV.fetch("SOURCE_ZONE")).apply!.to_json
  end
end
