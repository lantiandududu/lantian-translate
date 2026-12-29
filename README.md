# 岚天翻译（Lantian Translate）

一个极致轻快、纯原生 Swift 编写的 macOS 菜单栏框选翻译工具（Release 可执行文件仅 **~1.3 MB**），开源免费，开箱即用。

**操作只有四步**：按快捷键冻结屏幕 → 拖框选中区域（松手停住可微调）→ 点「翻译」或按回车 → 流式直译成自然简体中文，按 `Esc` 随时关闭。

---

## 软件设计思路

做「岚天翻译」的出发点很简单：日常在 Mac 上看英文/日文/韩文资料、软件界面或报错信息时，不需要词典、生词本、翻译历史、几十个翻译引擎或悬浮球，只需要**按一下快捷键、框一下、1 秒出准确译文，稳定不抽风**。

整个软件围绕「快、稳、轻、私密」四个原则设计：

1. **原生轻量化，拒绝套壳**
   - 纯 Swift + AppKit / SwiftUI 编写，零第三方依赖，常驻菜单栏几乎不占内存。
   - 使用 macOS 原生 `ScreenCaptureKit` 冻结全屏 Retina 画面，并把静态截图放到独立底层 GPU 图层，拖框微调时只重绘轻量遮罩与选框，多显示器按各自 `NSScreen` 独立坐标裁剪，不偏移、不掉帧。

2. **离线多语种提字（Apple Vision OCR）+ 解决冷启动卡顿**
   - 截图后先由 macOS 原生 `VNRecognizeTextRequest` 在本地离线提取文字，支持中/英/日/韩及常见欧语自动识别与段落阅读顺序重组，不花图片 Token，也不受外网 OCR 限流影响。
   - 实测中发现新版 macOS 上 Vision 引擎在首次冷加载时会依次初始化「文本检测」和「文本识别」两套模型（空白图预热只会触发前者，导致首次真识字仍卡十余秒）。因此在启动后用包含英/中/日/韩真实文字的微型内存图后台一次性预热，并指定稳定的 CPU 计算路径，预热完成后实测提字耗时仅 **50~150 ms**。

3. **直连 DeepSeek Flash，解决“干等抽风”的根因**
   - 默认对接 DeepSeek 官方 `deepseek-flash`（兼容任意 OpenAI `/chat/completions` 接口，可在设置里自由修改 Base URL 与模型名）。
   - `deepseek-flash` 默认启用了 `high` 档深度思考模式，直接用于短文本翻译会导致动辄十余秒无响应甚至超时。本工具在请求 DeepSeek 时显式附带 `"thinking": {"type": "disabled"}` 关闭思考，配合真正的 SSE 流式输出（`stream: true`）与收到 `[DONE]` 立即结束连接，实现秒级吐字。
   - 任意外语、多语混排、繁体中文或生硬中文默认统一输出自然通顺的简体中文；结果窗默认只展示译文，点击底栏可展开 OCR 原文且平滑撑高窗口不遮挡译文，支持直接改错字重翻。

4. **可自定义且支持精准区分左右 Shift 的全局快捷键**
   - 默认快捷键为 **`⌥ Option + 右⇧ Shift + '`**，同时也支持在设置页一键录制任意含 `⌥ / ⌘ / ⌃` 的组合键，实时热生效。
   - 通过 `CGEventTap` 结合 IOKit 设备级修饰键掩码实现，可精准区分左/右 Shift；系统超时禁用事件监听时自动重新启用，防止用着用着快捷键失灵。

5. **本地直连，隐私优先**
   - 不包含任何数据上报、统计或第三方中转服务器。
   - 你的 API 密钥与配置仅保存在本机 `~/Library/Application Support/LantianTranslate/config.json`，文件权限强制设为 `0600`（仅当前用户可读）。

---

## 快速下载安装（推荐）

前往 [GitHub Releases](https://github.com/lantiandududu/lantian-translate/releases) 下载最新版 `LantianTranslate-v1.0.0-macOS-arm64.zip`（适用于 Apple Silicon Mac，macOS 14.0+）：

1. 解压后将 **`岚天翻译.app`** 拖进 **「应用程序」**（`/Applications`）文件夹。
2. 由于免费开源个人作品未做 Apple 付费公证，首次打开前在终端执行一次清除下载隔离属性即可：

```bash
xattr -cr /Applications/岚天翻译.app
open /Applications/岚天翻译.app
```

---

## 系统要求

- **macOS 14.0 (Sonoma) 及以上**（推荐 Apple Silicon Mac）
- 编译源码需要安装 Xcode 或 Xcode Command Line Tools（Swift 6.0+）
- 一个 DeepSeek API Key（或其他 OpenAI 兼容 API Key）

---

## 从源码一键编译与打包

### 1. 克隆项目

```bash
git clone https://github.com/lantiandududu/lantian-translate.git
cd lantian-translate
```

### 2. 运行单元测试（可选）

```bash
swift test
```

测试覆盖快捷键左右 Shift 精确匹配、自定义录制校验、URL 自动规范化、SSE 流解析、禁用思考参数、Retina 坐标裁剪、窗口防越界缩放以及真实 Apple Vision 多语种 OCR。

### 3. 一键打包 `.app` 并安装到「应用程序」

```bash
chmod +x scripts/build_app.sh
./scripts/build_app.sh --install
```

脚本会自动完成以下 4 步：
1. `swift build -c release` 编译原生 Release 二进制；
2. 运行 `scripts/generate_icon.swift` + `iconutil` 生成全尺寸 `AppIcon.icns` 应用图标；
3. 组装标准应用包到 `dist/岚天翻译.app`；
4. 自动检测本机有效的 `Apple Development` 证书进行签名（若无证书则自动使用本地 ad-hoc 签名），传入 `--install` 时自动安装到 `/Applications/岚天翻译.app`。

> **仅打包公开分发包**（例如用于发布 GitHub Releases，使用干净 ad-hoc 签名、不附带任何个人开发证书信息）：运行 `./scripts/build_app.sh --adhoc`，产物位于 `dist/岚天翻译.app`。

### 4. 分发压缩包与首次打开说明（无 Apple 公证时）

如果你把打好的 `dist/岚天翻译.app` 打包成 `.zip` 分享给其他 Mac 用户，由于未经过 Apple 付费开发者公证，其他用户首次从浏览器下载解压后可能会遇到 macOS 提示「已损坏」或「无法验证开发者」。

接收方在终端执行一次清除隔离属性即可正常打开：

```bash
xattr -cr /Applications/岚天翻译.app
open /Applications/岚天翻译.app
```

（若想自己长期使用且后续重编不掉权限，建议本机登录自己的免费 Apple 开发者证书后再跑 `./scripts/build_app.sh --install`。）

---

## 首次使用配置

1. 打开 `/Applications/岚天翻译.app`（常驻屏幕右上角菜单栏取景框图标；已在运行时再次点击应用图标也可直接唤出设置窗）。
2. 在 **「DeepSeek Flash 接口」** 填入你的 API 密钥，点击 **「测试连接」**（测试通过会自动保存）。
   - 也支持任意 OpenAI 兼容服务（如硅基流动、火山方舟、OpenRouter、自建中转等），只需修改 **API 地址** 与 **模型名称** 即可，地址自动兼容是否带 `/v1` 或 `/chat/completions`。
3. 在 **「快捷键与系统权限」** 中依次开启两项 macOS 隐私权限：
   - **辅助功能**：用于全局监听触发快捷键（点击快捷键按钮即可录制自定义组合键）。
   - **录屏与系统录音**：用于冻结屏幕并裁切框选区域（首次勾选后如系统提示重启应用，退出再打开一次即可）。
4. 推荐在底部勾上 **「开机自动启动岚天翻译」**，以后开机无感常驻。

> **小提示**：每次软件刚启动后的前 ~20 秒会在后台静默预热一次系统多语种识字模型，预热完成后全天常驻使用提字均在 ~50–150 ms 内完成。

---

## 常用操作速查

| 场景 | 快捷操作 |
| --- | --- |
| 触发框选翻译 | 默认 `⌥ Option + 右⇧ Shift + '`（可在设置中自定义） |
| 微调选区 | 拉框松手后停住，可拖动 8 个控制点调大小，或按住框内平移 |
| 确认翻译 | 点击选框旁 **「翻译」** / 按 `Return` / `Space` / 双击选框 |
| 取消框选 | 按 `Esc` 或鼠标右键 |
| 复制译文 | 在结果窗直接按 `⌘C`（未划选局部文字时自动复制全文）或点「复制译文」 |
| 修改 OCR 原文重翻 | 点击底栏 **「原文」** 展开（窗口自动增高不挡译文），改字后点「按此原文重翻」 |
| 关闭结果窗 | 按 `Esc` 或点右上角关闭 |

---

## 项目结构

```text
lantian-translate/
├── Package.swift
├── Sources/
│   ├── LantianTranslateCore/           # 核心逻辑库（可独立单元测试）
│   │   ├── AppConfig.swift             # 配置模型、URL 规范化与 0600 本地存储
│   │   ├── DeepSeekClient.swift        # SSE 流式翻译客户端、自动关闭思考模式与连接测试
│   │   ├── GeometryHelpers.swift       # Retina 像素裁剪与窗口/操作条防越界布局
│   │   ├── HotkeyMatcher.swift         # 自定义快捷键模型与左右 Shift 精确状态机
│   │   └── OCRService.swift            # Apple Vision 离线多语种 OCR 与多语种预热
│   └── LantianTranslateApp/            # macOS 原生应用层
│       ├── main.swift                  # 菜单栏应用入口
│       ├── AppDelegate.swift           # 菜单栏、权限热轮询与翻译流水线编排
│       ├── GlobalHotkeyMonitor.swift   # CGEventTap 全局监听与超时自愈
│       ├── PermissionsManager.swift    # 辅助功能、录屏权限与开机自启管理
│       ├── ScreenCaptureService.swift  # ScreenCaptureKit 多屏 Retina 冻结截图
│       ├── SelectionOverlayController.swift # 全屏框选层、8 向微调与悬浮操作条
│       ├── ResultWindowController.swift     # 毛玻璃悬浮结果窗与原文平滑展开
│       └── SettingsWindowController.swift   # 单页设置窗与快捷键录制器
├── Tests/
│   └── LantianTranslateCoreTests/
│       └── CoreTests.swift             # 自动化单元测试
├── scripts/
│   ├── generate_icon.swift             # CoreGraphics 原生矢量图标生成器
│   └── build_app.sh                    # 一键编译、签名、打包与安装脚本
└── LICENSE                             # MIT License
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，欢迎免费使用、二次修改与分享。
