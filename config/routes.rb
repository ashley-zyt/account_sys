Rails.application.routes.draw do
  devise_for :admins

  # X OAuth 授权完成回调：redirect_uri 指向本项目域名 /callback，授权后自动完成认证
  get "/callback", to: "x_auth_callback#callback"

  namespace :admin do
    root to: "dashboard#index"
    resources :data_alerts, only: [:index] do
      collection do
        get :account
      end
    end
    # 运维排查：未采集发文账号 / 浏览器发布失败 Top（原 scripts 临时检查脚本页面化）
    resources :ops_checks, only: [:index] do
      collection do
        post :collect_missing
      end
    end
    resources :accounts, only: [:index, :show, :new, :create, :edit, :update, :destroy] do
      member do
        post :toggle_warmup
        post :refresh_stats
        post :start_postforme_auth
        post :start_manual_postforme_auth
        post :confirm_postforme_auth
        post :start_postpeer_auth
        post :start_manual_postpeer_auth
        post :confirm_postpeer_auth
        post :start_x_auth
        # 手动 X 认证（生成链接/回填 code）已废弃，改用公网 /callback 自动完成
        # post :start_manual_x_auth
        # post :complete_manual_x_auth
        get :edit_form
      end
      collection do
        get :shipinhao_login_qrcode
        get :shipinhao_login_qrcode_data
        get :export
      end
    end
    resources :move_tasks, only: [:index, :show] do
      member do
        post :execute
        post :claim
      end
    end
    resources :hunjian_tasks, only: [:index, :show] do
      member do
        post :execute
        post :claim
      end
    end
    resources :pure_move_tasks, only: [:index, :show] do
      member do
        post :execute
        post :claim
      end
    end
    resources :move_videos, only: [:index, :show]
    resources :jianying_tasks, only: [:index, :show, :destroy] do
      collection do
        delete :batch_destroy
      end
      member do
        post :execute
        post :claim
      end
    end
    resources :huasheng_tasks, only: [:index, :show, :destroy] do
      collection do
        delete :batch_destroy
      end
      member do
        post :execute
        post :claim
        post :republish
        post :publish_now
      end
    end
    resources :muse_tasks, only: [:index, :show, :destroy] do
      collection do
        delete :batch_destroy
      end
      member do
        post :execute
        post :claim
      end
    end
    resources :notebooklm_tasks, only: [:index, :show, :destroy] do
      collection do
        delete :batch_destroy
      end
      member do
        post :execute
        post :claim
      end
    end
    resources :operation_tasks, only: [:index, :show, :new, :create, :destroy] do
      collection do
        get :oss_signature
        get :setup_cors
      end
      member do
        post :execute
        post :claim
      end
    end
    resources :browsers, only: [:index, :show, :new, :create, :edit, :update, :destroy]
    resources :machines, only: [:index, :new, :create, :edit, :update, :destroy]
    resources :task_logs, only: [:index, :show] do
      collection do
        get :publish_status
      end
      member do
        post :republish
      end
    end
    # 任务中心：统一管理/查看（机器端实时 + 本地登记 + 同步/重跑/清除操作 + JSON 监控）
    resources :task_center, only: [:index] do
      collection do
        get  :summary          # JSON 版本（供外部监控 / 钉钉告警）
        get  :machines         # 机器端任务明细列表（机器端 GET /tasks）
        get  :machine_task     # 机器端单个任务详情（机器端 GET /tasks/{id}）
        get  :stuck            # 执行中卡住任务排查（executing 超时未回调）
        post :sync
        post :retry_interrupted
        post :clear
        post :resume           # 人工确认启动：调机器端 /tasks/resume 恢复暂停任务
        post :retry_failed     # 批量重新启动失败的任务
      end
    end
    resources :themes, only: [:index, :create, :edit, :update, :destroy] do
      collection do
        get :new_modal
        get :source_accounts
      end
      member do
        get :edit_modal
        get :edit_source_accounts
        patch :update_source_accounts
      end
    end
    resources :post_stats, only: [:index] do
      collection do
        get :export
        get :trends
      end
    end
    resources :account_stats, only: [:index] do
      collection do
        get :export
      end
    end
    # 发布对账（每日账号发布结果快照，暂不挂侧边栏菜单，直接访问 /admin/account_publish_dailies）
    resources :account_publish_dailies, only: [:index]
    resources :grok_image_resources, only: [:index, :new, :create, :destroy] do
      collection do
        get :oss_signature
        get :setup_cors
      end
    end
    resources :red_note_keywords, only: [:index, :show, :new, :create, :edit, :update, :destroy] do
      member do
        post :create_task
        post :sync_task
      end
      collection do
        post :batch_create_task
        post :sync_status
        get  :settings
        patch :update_settings
      end
    end
    resources :huasheng_keywords, only: [:index, :show, :new, :create, :edit, :update, :destroy]
    resources :notebooklm_keywords, only: [:index, :show, :new, :create, :edit, :update, :destroy]
    resources :grok_tasks, only: [:index, :show, :new, :create, :edit, :update, :destroy] do
      member do
        post :execute
        post :claim
      end
    end
    resources :heygen_tasks, only: [:index, :show, :new, :create, :edit, :update, :destroy] do
      member do
        post :execute
      end
    end
    resources :external_publish_tasks, only: [:index, :show, :destroy] do
      member do
        post :execute
        post :claim
      end
    end
    resources :warmup_tasks, only: [:index, :show, :new, :create, :destroy] do
      collection do
        get :stats
      end
      member do
        post :execute
      end
    end
    resources :warmup_queue, only: [:index, :show] do
      member do
        post :toggle_warmup
      end
    end
    resources :operation_logs, only: [:index]

    # KOL 自动化触达与管理模块
    resources :kols do
      collection do
        get :import
        get :import_template
        post :import_upload
        post :import_confirm
      end
      member do
        post :activate
        post :deactivate
        post :contact_now
        post :mark_contact_obtained
        post :mark_outcome
        post :mark_auto_reply
        post :add_message
        get :conversation
        post :reply_message
        post :quick_status
      end
    end
    resources :message_templates, except: [:show]
    resources :message_variables, except: [:show] do
      collection do
        get :new_modal
      end
    end
    resources :kol_action_logs, only: [:index]
    # 大V评论互动模块
    resources :influencers
    resources :influencer_posts, only: [:index]
    resources :comment_tasks, only: [:index] do
      member do
        post :execute
      end
    end
    resources :comment_theme_configs
    # 客户托管模块（独立于自有账号体系）
    resources :clients do
      collection do
        get :new_modal
      end
      member do
        get :edit_modal
      end
    end
    resources :hosting_accounts do
      collection do
        get :new_modal
      end
      member do
        get :edit_modal
        get :channel_modal
        post :update_channel
        post :start_postpeer_auth
        post :confirm_postpeer_auth
        post :start_postforme_auth
        post :confirm_postforme_auth
        post :start_x_auth
        post :complete_x_auth
        post :create_task
      end
    end
    resources :hosting_publish_tasks, only: [:index] do
      member do
        post :publish
      end
    end
    # Reddit 养号模块（一个浏览器对应一个 Reddit 账号）
    resources :reddit_nurture_states, only: [:index, :show] do
      member do
        post :nurture
        post :update_status
      end
    end
    # KOL 限制统一管理：账号休眠、联系方式停用、每日尝试上限
    resources :restrictions, only: [:index] do
      collection do
        post :unsleep_account
        post :sleep_account
        post :restore_contact
        post :disable_contact
        post :update_settings
      end
    end
  end

  namespace :api do
    namespace :v1 do
      # 搬运视频资源接口（录入 / 下载转存 / 剪映处理）
      post "move_videos/import",             to: "move_videos#import"
      get  "move_videos/fetch_for_download", to: "move_videos#fetch_for_download"
      post "move_videos/report_download",    to: "move_videos#report_download"
      get  "move_videos/fetch_for_processing", to: "move_videos#fetch_for_processing"
      get  "move_videos/fetch_pending_process_batch", to: "move_videos#fetch_pending_process_batch"
      post "move_videos/report_processing",  to: "move_videos#report_processing"
      post "move_videos/report_result",      to: "move_videos#report_result"
      post "move_videos/report_merge_result", to: "move_videos#report_merge_result"

      # 搬运混剪接口（认领待混剪源视频 / 回传混剪成品）
      get  "hunjian/fetch_pending", to: "hunjian#fetch_pending"
      post "hunjian/report_result", to: "hunjian#report_result"

      get "task/fetch_next_executable_task", to: "tasks#fetch_next_executable_task"
      get "task/report", to: "tasks#report"
      get "check/accounts"
      get "check/valid_proxies"
      post "check/update_account_status"
      # 发文数据接口
      post "post_stats", to: "post_stats#create"
      post "post_stats/batch", to: "post_stats#batch_create"
      get "post_stats/browsers_with_active_accounts", to: "post_stats#browsers_with_active_accounts"
      # 账号数据接口
      get "accounts", to: "accounts#index"
      get "accounts/:id", to: "accounts#show"
      get "accounts/by_name", to: "accounts#by_name"
      get "accounts/themes", to: "accounts#themes"
      # 账号统计数据批量更新接口（粉丝量/发帖量/发文聚合数据）
      post "account_stats/batch_update", to: "account_stats#batch_update"
      # 运营任务接口
      get "operation_tasks/fetch", to: "tasks#fetch_operation_task"
      post "operation_tasks/report", to: "tasks#report"
      # Grok接口
      get "grok/images", to: "grok#images"
      get "grok/video_url", to: "grok#video_url"
      post "grok/save_video", to: "grok#save_video"
      # 认证接口
      post "auth/login", to: "auth#login"
      # X 账号 token 下发：外部机器定时获取最新 access_token（需先 auth/login 鉴权）
      get "x_tokens/latest", to: "x_tokens#latest"
      # RedNote接口
      post "red_note/keywords", to: "red_note#keywords"
      post "red_note/batch_add_keywords", to: "red_note#batch_add_keywords"
      # 花生视频储备接口
      get  "huasheng/pending_keywords",    to: "huasheng#pending_keywords"
      get  "huasheng/completed_keywords",  to: "huasheng#completed_keywords"
      post "huasheng/update_status",       to: "huasheng#update_status"
      post "huasheng/report_result",       to: "huasheng#report_result"
      # NotebookLM 视频储备接口
      get  "notebooklm/pending_keywords", to: "notebooklm#pending_keywords"
      post "notebooklm/update_status",    to: "notebooklm#update_status"
      post "notebooklm/report_result",    to: "notebooklm#report_result"
      # 剪映任务批量接收
      post "jianying_tasks/batch", to: "jianying_tasks#batch"
      # 本地视频直传 OSS（返回 PostObject 上传凭证 + 下载签名 URL，客户端直传）
      post "oss/upload_signature", to: "oss#upload_signature"
      # 机器端下载超时后，把视频按需迁移到香港 bucket 并返回香港签名 URL
      post "oss/migrate_to_hk", to: "oss#migrate_to_hk"
      # 删除香港 bucket 里按需迁移的视频对象
      post "oss/remove_from_hk", to: "oss#remove_from_hk"
      # 机器端异步浏览器任务完成回调（养号/发文/采集）
      post "browser_tasks/result", to: "browser_tasks#result"
      # 机器端评论任务状态回传
      post "comment_tasks/result", to: "comment_tasks#result"
      # 机器端进程启动上报：立即触发一次「忽略时间窗口」的丢失任务兜底扫描
      post "browser_tasks/machine_restarted", to: "browser_tasks#machine_restarted"
      # postforme 授权回调：机器端用户点击授权按钮后主动上报「该账号已点击完成授权」
      post "postforme/auth_callback", to: "postforme#auth_callback"
      # postforme 授权接口（供本地 agent 调用，token 鉴权，不依赖 Account，用 external_id 标识账号）
      post "postforme_agent/auth_url", to: "postforme_agent#auth_url"
      get  "postforme_agent/status",   to: "postforme_agent#status"
      post "postforme_agent/confirm",  to: "postforme_agent#confirm"
      post "postforme_agent/publish",  to: "postforme_agent#publish"
      # postpeer 授权回调：机器端用户点击授权按钮后主动上报「该账号已点击完成授权」
      post "postpeer/auth_callback", to: "postpeer#auth_callback"
      # postpeer 授权接口（供本地 agent 调用，token 鉴权，不依赖 Account，用 profile_id 标识账号）
      post "postpeer_agent/auth_url", to: "postpeer_agent#auth_url"
      get  "postpeer_agent/status",   to: "postpeer_agent#status"
      post "postpeer_agent/confirm",  to: "postpeer_agent#confirm"
      post "postpeer_agent/publish",  to: "postpeer_agent#publish"
      # X（Twitter）API 认证回调：机器端截到授权码 code 后主动上报
      post "x_auth/auth_callback", to: "x_auth#auth_callback"
      # X（Twitter）图文/纯文字 发布接口：供外部直接调用，与系统任务独立
      post "x_posts", to: "x_posts#create"
      # 外部资源接入接口：grok_bot 等外部来源推送图文/纯文字/视频资源（按主题存储 + 生成发布任务）
      post "external_resources", to: "external_resources#create"
      get  "external_resources/:id", to: "external_resources#show"
      # 通用资源导入接口：按 mode 动态确定资源队列（muse 等上传型），上传视频储备资源
      post "resources", to: "resource_imports#create"
      post "resources/upload_signature", to: "resource_imports#upload_signature"
      # 外部直发接口：按本系统 account_id 直接发布（x_api/postforme/postpeer，不限文字/图文/视频）
      post "publish", to: "direct_publish#create"
      post "publish/upload_signature", to: "direct_publish#upload_signature"
      # 搬运视频按ID范围查询
      get "move_video_queries", to: "move_video_queries#index"
      # 剪映生产优先级：告知生产方优先制作哪个工作模式、哪个主题
      get "production_priority", to: "production_priority#show"
    end
  end

  root to: "admin/dashboard#index"
end