namespace :simple do
  desc "推送账号资源给简单版（转存副本）。用法：rake simple:push[62,152,529,530,536]"
  task :push, [:account_ids] => :environment do |_, args|
    ids = (args[:account_ids] || '').split(',').map(&:to_i).reject(&:zero?)
    abort "请指定 account_ids，如 rake simple:push[62,152]" if ids.empty?

    puts SimplePushService.push(account_ids: ids).inspect
  end
end
