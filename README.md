# 微信 iPad 模式插件（巨魔 + TrollFools）v0.1 原型

## 需求（已确认）

1. iPhone 上模拟 iPad 扫码登录：用 iPad 模式扫码登录微信。
2. 接听微信语音 / 视频通话时，不出现麦克风无法打开的问题。
3. iPad 模式登录后，看视频（视频号 / 视频播放）界面显示完整，不被裁切。
4. 环境：iOS 15.5，巨魔（TrollStore）2.1.1。
5. 兼容微信 8.0.33 到 8.0.81。
6. 用 TrollFools 注入，不改包、不重签 IPA。

## 设计思路：选择性伪装，而不是全程伪装

全程把设备伪装成 iPad 正是后面两个问题的根源：UIKit 按 iPad 布局，
通话和视频界面按大屏排版，放到 iPhone 屏幕上就显示不全，通话也可能
走 iPad 的音频路径。

所以本插件按阶段伪装：

- **登录阶段**：`UIDevice` 报告 iPad（`userInterfaceIdiom = Pad`、
  `model = iPad`），让微信出现 iPad 扫码登录。
- **进入主界面后**：`userInterfaceIdiom` 和 trait collection 切回
  iPhone / compact 宽度，界面按真实屏幕布局；`model` 继续报告 iPad，
  避免重连时服务器看到设备类型翻转。
- **通话音频**：拦截 `AVAudioSession` 的 category/mode 设置，通话时
  保证 `PlayAndRecord` + 蓝牙麦克风可用，并全程记录麦克风权限、音频
  路由、中断和报错到日志，方便定位“麦克风无法打开”到底卡在哪一步。
- **视频界面**：对视频 / 视频号 / 通话类页面做尺寸兜底，超出真实
  屏幕的 view 和子 view 会被钳制回屏幕范围内。

## 版本兼容策略（8.0.33 - 8.0.81）

- 只 hook 系统公开 API（`UIDevice`、`UITraitCollection`、
  `AVAudioSession`、`UIViewController`），不依赖微信私有类名和偏移，
  微信小版本更新一般不会直接让插件失效。
- 页面识别用类名关键词（login / mainframe / tabbar / video / finder /
  voip 等），新版本类名变化时只需补关键词。
- 启动时记录微信版本号，超出 8.0.33-8.0.81 会在日志里警告，但仍
  安装通用 hook。

**注意**：跨 8.0.33 到 8.0.81 这么大的范围，没有逐个版本真机测试
之前不能保证每个版本都完美。微信服务端策略、登录校验也可能变化。
先用小号测试，不要直接上主号；设备伪装类插件有封号风险。

## 编译

没有 Mac 也可以：本仓库配了 GitHub Actions，每次推送到 `main`
都会在云端 Mac 上自动编译。打开仓库的 **Actions** 页，点开最新一次
`Build WIPad.dylib` 运行，在页面底部 **Artifacts** 里下载
`WIPad-dylib`，解压得到 `WIPad.dylib`，传到 iPhone 上用 TrollFools
注入即可。

有 Mac 的话也可以本地编译：

```bash
./build.sh
# 产物：WIPad.dylib（arm64，最低 iOS 14）
```

不需要 Theos / Substrate，插件是纯 Objective-C runtime swizzling 的
裸 dylib，适合 TrollFools 注入。

## 注入（TrollFools）

1. 先在 iPhone 设置里确认微信的**麦克风、相机权限已打开**
   （设置 > 微信 > 麦克风 / 相机）。权限没开的话，插件也救不了。
2. 打开 TrollFools，选择微信，Inject，选择 `WIPad.dylib`，
   高级设置先保持默认。
3. 完全杀掉微信后重新打开，应进入 iPad 扫码登录界面，
   用另一台已登录微信的手机扫码确认。
4. 登录后测试：语音通话（呼入 + 呼出）、视频通话、视频号和聊天里
   的视频播放，界面是否完整、对方能否听到声音。
5. 出问题时在 TrollFools 里对微信 Manage > Eject 移除插件，
   即可恢复原版，不用删微信、不用丢聊天记录。

如果 TrollFools 提示 “No eligible framework found”，说明当前这个
App Store 版微信没有可挂载的裸 dylib/framework，需要改用巨魔安装的
脱壳版微信再注入，把提示截图发回来再处理。

## 日志

插件日志写在微信沙盒 `Documents/WIPad.log`，包含微信版本、伪装
决策、页面切换、音频 category/路由/权限和界面钳制记录。
反馈问题时请附上：

- 微信确切版本号、iPhone 型号
- 麦克风问题的确切提示文字或截图（呼入还是呼出、语音还是视频）
- 视频界面不完整的是视频号、聊天视频还是公众号视频，附截图
- `WIPad.log`（能取到的话）

## 开关

在微信的 `NSUserDefaults` 里设置 `WIPadEnabled = NO` 可停用伪装
（默认开启）。v0.1 还没有做设置界面，后续版本再加。

## 已知限制

- v0.1 是带诊断日志的原型，不是成品。登录后切回 iPhone 身份后，
  个别微信版本在重连同步时如果再次校验设备类型，可能需要根据
  日志调整策略（例如对同步类调用继续报告 iPad，已预留关键词判断）。
- 麦克风问题如果根源是权限被拒、蓝牙设备抢占路由或微信服务端
  策略，插件只能定位、不能强行绕过系统权限。
