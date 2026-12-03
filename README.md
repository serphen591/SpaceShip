# SpaceShip

SpaceShip 是一个独立实现的 macOS AI 工作台原型，包含 AI 对话、项目与空间、任务、资料搜索、智能体入口、偏好设置和模型管理界面。它不是 WorkBuddy 官方产品或其完整商业版本。

## 下载与安装

下载主页：<https://serphen591.github.io/SpaceShip/>

打开 `SpaceShip-1.0.2-universal.dmg`，将 SpaceShip 拖入 Applications 文件夹。最低系统版本 macOS 13，支持 Apple silicon 与 Intel。

## 连接组织模型服务

服务端部署文件和操作说明位于 [`server/`](server/)。组织管理员先用 Docker Compose 部署 FastAPI 网关、配置 HTTPS 和访问令牌，再在应用「设置 → 模型」填写服务器 URL 与令牌。管理员随后在「模型管理」添加模型服务与密钥。密钥使用 Fernet 加密后保存在服务端 SQLite；客户端只把服务器访问令牌保存到 macOS 钥匙串。网关不保存对话正文，但真实模型调用会把对话发送给组织服务器并转发到相应模型服务商。使用演示模式时，对话保存在本机。

GitHub Pages 部署的是静态下载主页；服务端需由组织部署在自己的服务器或托管平台，GitHub Pages 不运行 FastAPI。

## 当前范围

客户端提供工作台与设置界面原型，示例项目、任务和资料为本机演示数据；登录、多人协作/同步、云端文件检索、完整智能体执行、账单与配额控制、SSO、审计后台和自动更新尚未实现。模型管理界面使用组织网关 API。

## 本地构建

在 macOS 上运行 `./build.sh`。脚本使用系统 Swift、WebKit 与 Security 框架编译 Apple silicon 与 Intel 通用应用，再生成 DMG。

当前安装包使用本机 ad-hoc 签名，没有 Developer ID 公证；其他 Mac 首次启动时可能需要在系统设置中确认打开。
