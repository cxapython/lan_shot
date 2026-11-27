# 岚截图 · LanShot

一个用 Swift 和 AppKit 编写的 macOS 菜单栏截图工具。支持框选和窗口吸附、标注、马赛克、置顶贴图及离线文字识别。不需要账户、网络或第三方依赖。应用不会自动把截图写入文件；选择「另存」时才会保存 PNG。

## 构建与安装

在 macOS 14 或以上安装 Xcode Command Line Tools 后，在项目目录运行：

```sh
./Scripts/build-lanshot.sh
(cd dist && shasum -a 256 -c *.dmg.sha256)
```

脚本会编译应用、生成图标、签名、自检，再生成并验证 DMG。默认按本机架构构建，产物位于 `dist/`。打开 DMG，把「岚截图」拖入「应用程序」，再从「应用程序」打开。

打开应用即显示操作窗口；关闭窗口后，可点 Dock 图标或菜单栏里的「打开岚截图」重新打开。如果尚未授权，应用会主动请求权限。系统没有显示提示时，点窗口里的「打开系统设置」，在「隐私与安全性 → 屏幕与系统音频录制」开启「岚截图」。如果列表里没有它，用 ＋ 从「应用程序」中添加；如果系统要求重启应用，退出后再打开。本机构建采用临时签名，重新构建后可能需要再次授权。

## 使用

- **开始截图**：点窗口里的「开始截图」、菜单栏取景框图标，或按 `⌃⇧A`。快捷键若被占用，会尝试 `⌃⌘A` 或 `⌃⌥A`；当前快捷键可在菜单里查看或切换。
- **选择区域**：拖动框选，点击吸附窗口，或按 `F` 选中当前屏幕。使用移动工具拖动选区或调整边角。选区限在一块屏幕内；窗口吸附取屏幕上可见的内容，不会恢复被遮挡的部分。
- **标注**：`1`–`7` 切换移动、矩形、椭圆、箭头、画笔、马赛克和文字。进入选区时，光标会提示当前标注工具。工具栏可调整颜色与线宽，`⌘Z` / `⇧⌘Z` 撤销 / 重做。
- **输出**：`回车` / `⌘C` 复制图片，`⌘S` 另存 PNG。工具栏还可以置顶贴图，或识别文字并复制结果。`Esc` 退出，右键清空选区。

目前不支持滚动长截图。

## 项目结构

- `Sources/LanShotMain.swift`：应用入口、自检及取屏诊断入口。
- `Sources/LanShotApplication.swift`：启动与授权流程、菜单栏、全局快捷键、输出与贴图。
- `Sources/LanShotControlWindow.swift`：操作窗口、快捷键提示和授权指引。
- `Sources/LanShotScreenCapture.swift`：使用 ScreenCaptureKit 取屏。
- `Sources/LanShotSelectionOverlay.swift`：AppKit 选区覆盖层和标注工具栏。
- `Sources/LanShotRendering.swift`：Retina 裁剪、CoreGraphics / CoreText 标注与 PNG 导出。
- `Sources/LanShotToolCursors.swift`：标注工具和选区缩放光标。
- `Sources/LanShotSelfTests.swift`：裁剪、标注、PNG、选区交互、撤销重做和导出触发测试。
- `Scripts/GenerateLanShotIcon.swift` / `Scripts/build-lanshot.sh`：图标和 DMG 构建脚本。

文字识别使用本机 Vision，优先识别系统支持的简体中文、繁体中文和英文。应用可用 `--self-test` 运行自检，或用 `--screen-probe` 检查取屏权限与分辨率；诊断不会保存屏幕内容。
