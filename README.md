# 岚截图 · LanShot

给这台 Mac 用的独立离线截图工具。Swift + AppKit，没有第三方依赖，不读取微信的数据，也不加载微信的二进制文件。不登录、不上传，截图默认只在内存里；选「另存」才会写入 PNG。

## 安装和使用

1. 打开 `dist/LanShot-1.0.0-macOS-arm64.dmg`，把「岚截图」拖到 `Applications`，从应用程序文件夹打开。本机包是 Apple Silicon（arm64），最低 macOS 14。
2. 在菜单栏点取景框图标，选「开始截图」，或按 **⌃⇧A**。快捷键被占用时会尝试 **⌃⌘A**、**⌃⌥A**，实际快捷键显示在菜单里，也可手动切换。
3. 首次截图时，到「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许「岚截图」。如果系统要求重开，先退出再打开。应用为本机临时签名，重新构建的版本可能需要再次授权。
4. 拖动框选区域，或把鼠标放在窗口上点击吸附；`F` 选当前屏幕。用移动工具拖动选区或拉动边角。每次截图的选区限在一块屏幕内。
5. 工具条从左到右：移动、矩形、椭圆、箭头、画笔、马赛克、文字、颜色、线宽、撤销/重做、文字识别、贴图、保存、取消、完成。`1`–`7` 切换前七项，`⌘Z` / `⇧⌘Z` 撤销 / 重做。`Enter` / `⌘C` 复制 PNG（另有 TIFF 剪贴板表示），`⌘S` 另存 PNG，`Esc` 退出，右键清空选区。文字识别使用 Vision，本机识别简体中文、繁体中文和英文（取系统支持的语言）。

本版没有实现滚动长截图、微信内发送、收藏和 AI 功能。点击窗口是按其屏幕矩形裁剪，不会单独提取被其他窗口挡住的内容。

## 本机微信的截图模块

检查对象：`/Applications/WeChat.app`，`com.tencent.xinWeChat`，`4.2.1 (270601)`，ARM64 切片。下面的十六进制值是 `strings -arch arm64 -a -t x` 报告的偏移。只读取了应用包的副本，没有修改微信或读取会话数据。

| 看到的静态证据（`Contents/Resources/wechat.dylib`） | 可以判断什么 |
| --- | --- |
| 弱链接 `ScreenCaptureKit`，导入 `SCScreenshotManager`、`SCStream`、`SCShareableContent` 以及 CoreGraphics 的 `CGDisplayCreateImage`、`CGWindowListCreateImage*`。`captureImageWithFilter:configuration:completionHandler:` 在 `0x7238971`。 | 二进制同时具备新旧取屏能力。不能仅凭共同导入断定每种截图都走哪条路径、何时回退。 |
| `com.tencent.wechat.sckgrabber.sample`（`0x6ed5da0`）、`WxSckCaptureSession`（`0x6ed723e`）、`WxSckStreamDelegate`（`0x6ed7252`）。 | 截图相关代码包含 ScreenCaptureKit 取帧会话。 |
| `_RegisterEventHotKey`、`gScreenshotShortcutKey`（`0x707b767`）、`gScreenShotHideWindow`（`0x707b7c5`）。 | 导入了系统全局快捷键 API，且有截图快捷键、截图时隐藏窗口的配置。 |
| `mmui::ScreenshotView`（`0x87a4bc0`）、`weshot::WeShotEditormenu`（`0x87a5558`）、`weshot::ScreenShoter`（`0x87a5fe0`），同一二进制中也有 `QApplication` 元数据。工具资源包含矩形、椭圆、马赛克、贴图、保存等标签。 | 截图不是一个系统截图命令的简单外壳：应用包内有独立的选区、工具条/编辑模块。 |
| `weshot::OpenCVWorker` / `GrabWorker` / `SpliceWorker`（`0x87a4db8`、`0x87a4f60`、`0x87a50c0`），以及 `LongScreenShoter`（`0x87a5158`）。 | 长截图代码划分了取帧、OpenCV 处理和拼接；逐帧匹配的具体算法未验证。 |

复刻采用相同的功能分层，不复用微信实现：Carbon 注册快捷键 → ScreenCaptureKit 取每块屏幕原始像素 → AppKit 覆盖层框选 → CoreGraphics / CoreText 合成标注 → ImageIO 导出 PNG；文字识别交给 Vision。

## 构建与验证

```sh
./Scripts/build.sh
(cd dist && shasum -a 256 -c *.dmg.sha256)
```

构建用本机 Xcode Command Line Tools。脚本会编译、生成应用图标、临时签名、自检、创建并校验 DMG。`--self-test` 覆盖 Retina 裁剪与方向、标注、文字、马赛克、PNG、窗口吸附、拖拽、工具条、撤销/重做、导出触发。`--screen-probe` 仅测试取屏权限和像素尺寸，不保存屏幕内容；用 `open` 启动时按应用身份获取权限，从终端直接执行则可能使用终端已有的权限。

在本机 macOS 15.6.1 上挂载 DMG、复制出签名应用并验证，成功捕获 `3024 × 1964` 的 Retina 屏幕。随后对应用进程禁用网络访问，用本地测试窗口跑通全局热键、框选、箭头和回车复制；确认剪贴板 PNG 为 `660 × 320`，且包含预期标注。首次从 Finder 启动仍需给应用自身授权。
