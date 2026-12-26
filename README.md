# 小艾陪诊系统

[![MIT License](https://img.shields.io/badge/License-MIT-2563EB)](LICENSE)

## 项目愿景

小艾陪诊陪护系统是一站式就医陪护服务平台，专注为老人、异地患者及行动不便人群提供预约陪诊、全程陪护、取药缴费、报告解读、心理安抚和就医导航，让专业陪护更贴心、就医全程更省心。

## 当前进度

本仓库包含 Rails 管理后台、接口和微信小程序，基于 Starter [1.0.0-dev](VERSION) 初始化。

- 后台支持用户、地区、医院、项目和服务人员管理。预约业务已涵盖服务端下单、派单、履约、售后审核、佣金结算和客服共享待办。积分、会员、优惠券和套餐的使用方式见[服务项目与营销接入](docs/服务项目与营销接入.md)。
- 微信小程序接入接口后可登录、选择地区、浏览服务和查看详情。外观 A 还可查看和新增常用就诊人。预约、支付和订单售后页面仅在离线模式下使用示例数据预览。
- 微信支付、通知和云存储需按实际应用配置。

| 目录 | 用途 |
| --- | --- |
| [backend](backend/) | Rails 后台、接口、异步任务、数据库迁移和测试 |
| [miniapp](miniapp/) | uni-app 微信小程序、页面、请求与测试 |
| [docs](docs/) | 公开运行说明 |

## 开始使用

按[本地运行](docs/setup/本地运行.md)准备环境、创建首位管理员并启动服务。后台默认地址为 [http://127.0.0.1:3000/admins](http://127.0.0.1:3000/admins)。

## 开源协议

本项目采用 [MIT License](LICENSE)。

随附的第三方组件遵循各自的许可证，详见 [Tabler](backend/vendor/licenses/tabler/LICENSE)、[Leaflet](backend/vendor/assets/leaflet/LICENSE) 和 [gcoord](backend/vendor/assets/gcoord/LICENSE)。
