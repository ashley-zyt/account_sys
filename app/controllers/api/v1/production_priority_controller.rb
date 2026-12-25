module Api
  module V1
    # 剪映生产优先级接口：告知生产方当前优先制作哪个工作模式、哪个主题。
    class ProductionPriorityController < BaseController
      # GET /api/v1/production_priority
      def show
        payload = ProductionPriority.latest
        if payload
          render_success(data: payload)
        else
          render_error(msg: '生产优先级数据不可用')
        end
      end
    end
  end
end
