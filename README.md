# 小白 Pocket · iOS 原生外壳（公开编译仓库）

仅包含干净的 iOS 原生 `WKWebView` 壳代码，**不含任何后端源码、访问地址或密钥**，用于通过 GitHub Actions 免费云端编译无签名 `.ipa`：

- 聊天输入使用原生 UITextView，网页表单保留 WebKit 系统键盘工具栏
- 彻底去除顶部状态栏灰雾，全屏贴合灵动岛与底部安全区
- 强制原生暗色外观（支持微信输入法 / 系统键盘跟随变深，且支持跟随网页设置页切换浅/深色）
- 聊天输入栏通过 [UIKeyboardLayoutGuide](https://developer.apple.com/documentation/uikit/adjusting-your-layout-with-keyboard-layout-guide) 跟随键盘，消息列表独立调整高度
- 原生相册/相机/定位权限、分享卡直呼系统分享/存相册、高德/淘宝/京东链接直接拉起本机 App
- 后续修改网页端代码无需重新打包重装，打开 App 实时生效

## 自动打包 `.ipa`

1. 本仓库仅构建**空壳 `.ipa`**，不会向 `Info.plist` 注入任何服务器地址或 Token。
2. 推送到 `main` 分支（或在 **Actions** 页面手动点 **Run workflow**），等待 `Build XiaoBaiPocket iOS IPA` 跑绿。
3. 在底部的 **Artifacts** 下载 `XiaoBaiPocket-iOS-IPA`，解压得到 `XiaoBaiPocket.ipa`。
4. 在 iPhone 上用 **SideStore** 导入安装，首次打开 App 时手动填写一次你的 HTTPS 访问地址即可。
