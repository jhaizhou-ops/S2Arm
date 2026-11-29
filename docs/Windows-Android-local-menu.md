# Windows ARM64：Android 本地主菜单

## 入口

在本地 S2Arm 根目录双击 `S2Arm-Android.cmd`。标准库 Tk 界面不需要安装 PySide6。
外层 nx2android **源码版**主窗口菜单增加了 `S2Arm → Android 本地打包 / 设备管理`；已下载的旧 exe 不会随源码修改自动更新。

菜单设置与登记只存放在当前 Windows 用户的 `%LOCALAPPDATA%\S2Arm\android-local`，不提交到 Git。
游戏输入、交付、日志和 key 均留在本机；不上传。key 延续已有本机配置，不在界面或登记表里保存内容。

## 一键打包

输入类型有四种，不能混用：

| 类型 | 输入 | 调用路径 |
|---|---|---|
| 原始游戏目录 | 本人授权的原始文件目录 | `pack.orch.oneclick_win --target android` |
| 已解包目录 | 含 exefs、ctl 等的解包目录 | 同上，使用 `--from-extract` |
| 刷新产物根 | 已完成刷新且带 Android 直连库的 product 根 | `pack.targets.android.package` |
| 已生成单游戏工程复编 | 已生成的工程根（含 android/gradlew.bat 和 build/android-game/input/game.properties） | 本机 Windows Gradle 增量编译，再生成完整配套 resources |

工程复编还要提供该工程对应的原始 `direct-pack`；它不是手机安装用的 `resources`。
复编使用选中的工程源码快照，不会自动把当前仓库的新引擎代码合进去。要升级引擎版本，应走前三种重新生成工程，并重新准备对应 NativeAOT 运行时。

选择独立输出目录、准备完整的 Android 运行时目录、选择本机 Git Bash 后点击“一键打包”。
不启动 WSL / Linux / Docker，不自动安装或下载整套工具链，不自动卸载设备应用。
默认 Release；内部调试可勾 Debug。构建完成与手机可玩是两个独立状态。

“允许未提交修改”仅用于开发，仍然只快照 tracked 文件，不会把未跟踪文件、游戏或 key 带进源码快照。
新增构建源码尚未纳入版本管理时，交付前需人工审查并跟踪；本菜单不擅自执行 git add / commit / push。

## 打包类别：通用与 D2

类别与输入类型分开选择，保存设置后会记住。`通用` 保留原有流程；`D2` 请求游戏内默认离线适配，不会关闭电脑网络，也不会以关闭 Android 网络权限冒充游戏内离线。

D2 通过本机版本化资料给共用改写器提供修改。资料不进入通用源码，必须匹配输入身份、完整模块构建号、源文件 SHA-256 以及原字节；正式改写还要取得每项补丁的成功回执。缺少资料或版本不匹配时明确失败，不能给其他输入强行套用。资料默认在本机设置目录的 `category-profiles/D2.json`，也可用 `S2A_ANDROID_CATEGORY_PROFILE` 指定已核验资料；不要凭类别名手工改构建号或地址。

菜单会把类别交给正式 CLI；类别记录写入工程输入、APK assets 和构建账本。已生成工程复编只能保持工程原类别；旧工程没有类别记录时视为通用。要把通用工程改成 D2，必须重新走原始输入、已解包目录或合格刷新产物根，不能只重编宿主 APK 或修改标签。

输入优先复用本项目共用手柄状态机、触屏布局与路由。目前共用 Java 输入模型测试已通过；没有默认移植参考工程的背包扩容、自动整理、存档写入或逐帧内存扫描。模型测试不等于真实手柄、游戏内背包操作或存档安全已经验收。

当前 D2 候选包已完成真实改写和 APK/完整资源生成，但两项修改只涉及既有离线路径，**尚未实现并验收启动自动进入 Offline**；用户测试仍需手动选择。不能把类别记录中的 `defaultMode` 当作运行时行为已经完成。创建人物阶段另有退出及前台内存回收迹象，尚未定位分配源。游戏内初始模式、输入与长期性能须绑定具体 APK 和设备分别验收，不能把打包成功说成默认离线已经实机通过。

## 着色器抽取与原件解包

Windows Android 一键流程在八个轻阶段后，先执行“抽取着色器（Android）”，再构建直连库。它与开头的原始文件解包不同：解包目录中有 `exefs/main`，不能替代着色器抽取的成功产物。

抽取使用项目共享脚本，在本任务的独立输出中生成结果，再交给直连库；不会为补这个阶段而修改已发布的刷新根、伪造标记或重新解包原始文件。失败记录在 `android_extract.log`，没有完整成功产物就停止，不能登记为成功交付。原先“产物根里没有抽取阶段的 extract/”是阶段接线缺失，不应直接解释成游戏资源损坏或要求重装依赖。

后台已有续跑任务时不要再次点击打包。着色器抽取通过、直连库通过、APK 与完整资源生成、设备出帧是分别验收的步骤。

## 运行时与修复落点

Windows 原生路径复用已准备的 NativeAOT / codec 运行时。目录应含：

- `static/libs2a_cs.a`、`static/link.txt` 及其引用的真实静态库；
- `jniLibs/arm64-v8a/libssl.so`、`libcrypto.so`；
- `assets/licenses/openssl-LICENSE.txt` 和其他依赖许可。

`S2A_ANDROID_RUNTIME_DIR` 可以选择独立运行时目录，缺省仍用本树 `build/android-cs`。
构建前检查 OpenSSL 输入；构建后再次检查实际 APK 里的两份 ARM64 ELF 和许可证，要求 LOAD 段至少 16 KiB 对齐。
缺失库不能继续发布为可运行 APK。提供目录不能替代 NativeAOT 的源码一致性重建；引擎更新后必须更新运行时。
本菜单没有声称实现一台全新 Windows 上的零依赖自动编译器安装。

## 交付与校验

一款游戏一个 ARM64 APK，不按手机型号重复编译。
输出一并保留 `game.apk`、完整 `resources` 和构建记录；工程复编记录格式为 `s2a-local-project-build-v1`，不是完整原始输入流水线的 artifact 账本。

登记交付会校验 APK 内的运行时、APK 与 game-build-artifact 的 SHA-256、index 哈希、contentRoot、逐项文件大小 / SHA-256、数量及总字节数。
只有几份元数据的 refresh-only 目录不能登记为完整安装包。大资源校验需要时间。

重新编译 APK 后，原 resources 的 APK 哈希不再匹配，必须重新生成配套记录；不能跳过手机 admission 校验。
工程复编保留 Gradle 缓存；官方完整出包仍默认 clean。资源复用只接受正式 game_apk 工具的身份校验和只读硬链接规则，不硬链接可写原件。

## 设备与验收

设备页通过指定 ADB 读取型号、ABI、SoC、Android/API，以及 SurfaceFlinger 报告的 GLES/GPU/驱动字符串。
读不到的属性显示 unknown，不按型号查表臆造 Vulkan 能力，不自动套用 Turnip 或型号专用编译参数。

- “已打包 / 未实测”：文件与身份校验通过，不代表真机运行。
- “仅启动”：日志有新 startup accepted，但没有出帧证据。
- “已出帧 / 未验收完整游玩”：同一进程日志有上屏窗口。
- “有崩溃”：所关联进程日志中有 Fatal signal / 未处理异常。

记录同时保存 APK 哈希、所选设备信息、原日志副本与日志 SHA-256。排除 `prev|` 回放内容。
这是局部日志证据，不是游戏通关、声音、输入、存档或长期稳定性的承诺，也不能外推到同 GPU 的所有设备。
“记录验收日志”由操作者选取本 APK / 本设备的 threadtime 日志，必须保持这种对应关系；工具不替代现场核对。

安装动作单独选定交付与已授权设备，并确认后才调用正式部署工具；不因为点“一键打包”就改手机。

## 本轮验证与限制

新增宿主回归覆盖缺 OpenSSL、错 ABI / 对齐、完整资源判定、APK 身份不符、设备日志分级，以及 Android 原始一键入口使用含直连库的 product 根。
已实际验证 stdlib Tk 主菜单启动、Windows Gradle assembleDebug / lintDebug、APK 验证与签名校验。
外层 PySide6 主窗口依赖未在当前 Python 安装，菜单链接未在其成品 exe 中验收；独立 cmd/Tk 入口不受影响。
原始文件到 APK 的全流程没有在本轮重新全跑；不得将工程复编的成功外推为所有原始输入已回归。
当前原始输入环境通过本机 `%LOCALAPPDATA%\S2Arm\android-local\tool-environment.json` 加载固定工具/缓存及所需 VS/SDK 环境，GUI 自检与构建 CLI 使用同一配置；修改代码后需重开已运行的旧菜单。该文件只接受工具变量白名单，不保存 key、凭据或任意 Python 注入设置。修复启动环境并补充 Python 原生包检查后，完整原始输入自检已实际达到 14/14、退出 0；其中按固定版本表实测 capstone 与 lz4.block 的扩展加载和最小功能。GUI 与后台构建共用独立依赖 Python，避免只给 GUI 的解释器或另一个 Python 装包。合成 PATH 按优先顺序去重，防止超过 CMD 的环境长度限制后出现“Python 能找到工具、CMD 子进程却找不到”的差异；这仍不能代替新游戏 APK 的构建和真机验收。Windows ARM64 Python 使用已验证可加载并导出所需 API 的 ARM64 libzstd，CLI 则复用官方 x64 1.5.7；二者分别实测。已解包成功的任务可改选“已解包目录”，指向本次输出目录内的 extract，避免重复原件解包。
