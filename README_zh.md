
<p align="center">
  <img src="assets/app_icon_ios_1024.png" alt="Ollama App Logo" width="150"/>
</p>

<h1 align="center">Ollama App iOS</h1>

<p align="center">
  <a href="README.md"><strong>English</strong></a> /
  <a href="README_zh.md"><strong>中文</strong></a>
</p>
<br/>


## 项目说明

本项目为开源项目，在 [Ollama App](https://github.com/JHubi1/ollama-app) 的基础上进行二次开发

- 仅支持 iOS 平台，其他平台请访问 [Ollama App](https://github.com/JHubi1/ollama-app)。

- 由于 "Ollama" 以及 "羊驼图标" 属于注册商标, 我们使用 "GetOAI" 以及 "GetOAI 图标" 上架 App Store。

- 此项目不是 Ollama 官方项目


## App Store

> App Store 搜索 GetOAI

[![下载应用](https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg)](https://apps.apple.com/cn/app/getoai/id6752573799)


## 连接服务器

1. 在电脑或服务器上启动 Ollama，准备至少一个聊天模型。确认 iPhone 可以访问该服务器。
2. 在首页轻点「连接 Ollama」，填写主机地址，例如 `http://192.168.1.100:11434`。真机上的 `localhost` 指向手机本身。首次连接局域网时，请允许本地网络访问。
3. 如需认证，轻点钥匙图标，填写 JSON 请求头，例如 `{"Authorization":"Bearer YOUR_TOKEN"}`。应用通过 `/api/tags` 验证主机，验证成功后才保存。更换主机需要重新配置请求头。
4. 返回聊天页，从顶部选择模型。支持视觉的模型可添加照片。下载新模型会占用 **Ollama 主机** 的磁盘空间，下载过程中可以取消。取消会断开客户端请求，已下载的文件由 Ollama 主机管理。

建议使用受信任的 HTTPS 地址。应用会校验证书，无法连接时请检查域名、证书链和设备信任设置。HTTP 仅适合受信任的本地测试环境。请求头保存在应用偏好设置中，备份只包含聊天数据。

## 聊天与备份

- 聊天支持流式输出、折叠思考过程和自动标题。生成时可以停止，断流后可重试。重开会话仍可继续重试，重试失败会保留已有的部分回答。消息中的远程图片需要轻点才会加载。
- 在侧栏按标题或模型名搜索。切换会话时，未发送的文字草稿会保存在设备上，重启后恢复上次会话和输入。更换主机或导入备份后清除旧草稿，草稿不包含在导出文件中。轻点「复制」只复制回答正文。长按文本消息可编辑，双击用户消息可移除它及之后的消息，默认会先要求确认。
- 在「设置 → 语音」中启用语音，按提示允许麦克风和语音识别。若之前拒绝过权限，可通过设置页进入 iOS 系统设置。
- 在「设置 → 导出」中保存 JSON 备份。备份包含消息、思考记录和图片，请妥善保管。**导入会覆盖全部现有聊天**，建议先导出。应用校验整份文件后再替换，兼容旧版导出格式。

## 设置与更新

- 系统提示词在停止输入、离开页面或进入后台时保存。加载时长需要轻点确认后才改变，取消会保留原设置。
- iOS「关于」页可打开 GetOAI 的 App Store 页面和手动检查版本。自动检查默认关闭，开启后按地区缓存成功结果 24 小时。
- 语音自动重听会重新确认前台状态与授权。进入后台或撤回权限时，不会继续自动录音。

## 本地开发

使用 macOS、Xcode、iOS 模拟器、CocoaPods 和 Flutter 3.29.0。使用 iOS 27 SDK 构建时，最低部署版本为 iOS 15。旧版 SDK 保留项目原有的 iOS 12 配置。

首次安装依赖需要访问 Pub、GitHub 和 CocoaPods。请在项目根目录执行以下命令。

```sh
flutter doctor
flutter pub get
flutter gen-l10n
flutter analyze --no-pub
flutter test --no-pub
flutter build ios --simulator --debug --no-pub
flutter devices
flutter run -d <device-id>
```

测试使用模拟 HTTP 响应和平台接口，无需启动 Ollama。真机运行前，请在 `ios/Runner.xcworkspace` 配置自己的开发团队和签名。发布前请在真机验证首次联网、麦克风授权、语音播放、相机和文件保存。
