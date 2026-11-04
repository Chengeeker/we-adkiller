# Windows 广告过滤实验工具

这是一个针对 Windows 桌面客户端特定版本的个人研究项目，提供简单的双击部署和恢复方式。

## 最简单的用法

1. 下载或克隆仓库。
2. 双击 `Deploy.cmd`。
3. 第一次运行时，在文件选择框中确认目标版本的 DLL；窗口会尝试打开本机安装记录对应的最新版本目录。选择后立即记住路径，即使后续定位失败也不会丢失。
4. 需要撤销时双击 `Restore.cmd`。

选择偏好保存在 `.local\selection.json`，部署状态保存在 `.local\state.json`，备份及对应记录保存在 `.local\backups`。该目录已被 Git 忽略；不要删除或公开上传这些本机文件。

### 为什么会弹出选择窗口？

脚本会读取本机安装记录，并优先参考你上次选择的目录，不需要把任何人的盘符或私人安装路径写进仓库。它只检查安装根目录和直接下级的版本目录，不会遍历整块磁盘。

请选择版本目录里的目标 DLL 文件，不要选择 EXE、安装包或其他 DLL。再次部署时，如果发现同一安装目录有更新的版本，会在新目录弹窗供你确认；不会静默修改新版本。恢复默认仍针对上次部署的文件。没有安装记录且没有选择历史时，首次仍需手动定位。请保留下载目录中的 `.local`，重新解压到另一个目录不会自动迁移历史。

### `Restore.cmd` 弹窗时应该选择什么？

正常情况下，部署成功后会自动记录目标 DLL 和原版备份，双击 `Restore.cmd` 不需要选择文件。

如果目标文件处于可识别的补丁状态但缺少备份，脚本可以撤销已知的三个位置并校验完整文件哈希。这个哈希证明仅撤销了本项目的补丁，不等于证明文件来自官方发布；结构识别也不证明广告过滤有效。

如果本机没有 `.local\state.json`，恢复脚本会按顺序处理：

1. “选择要恢复的目标 DLL”：选择安装目录中当前使用的 DLL。
2. “选择原版备份文件”：选择部署成功时生成的 `target.dll.original`，不要选择当前 DLL，也不要选择 `target.dll.previous`。

备份在修改前生成，通常位于 `.local\backups\时间-GUID\target.dll.original`。部署失败也可能已有备份。旧版脚本留下的混合或半写入状态，可以选择对应原版备份恢复：只有目标与备份在三个补丁位置之外完全一致时才会放行。其他位置也已损坏时，脚本拒绝恢复，请重新安装对应版本。

修改先在同目录临时副本完成，验证成功后使用文件系统替换操作发布；不支持替换或文件被占用时会停止，不会退回逐字节修改目标。恢复前另存 `*.before-restore-*` 文件。已有备份不会被覆盖。安装目录和工具目录都需要写入权限，请先正常退出客户端。

## 当前适配范围

### 文章页面过滤（运行时实验）

`ApplyPageFilter.cmd` / `RestorePageFilter.cmd` 用于已经建立调试连接的当前页面。**它们不是独立可用的一键补丁，也不会启动调试桥。** 需要 Node.js 22+，以及本机 `127.0.0.1:62000` 上已连接的 CDP 桥。没有连接时会报错停止，不修改安装文件。

现场已在一篇文章中验证两处文中广告、一处文末广告，以及留言区的两个广告节点：隐藏、恢复、再次隐藏均通过，正文字符数和图片数保持一致。规则同时检查专用容器、广告 iframe 类名和模板地址；不按文字关键词删除内容。CSS 隐藏广告容器并折叠占用空间，不阻止广告网络请求。

连接就绪后，打开需要处理的文章，双击 `ApplyPageFilter.cmd`；撤销时双击 `RestorePageFilter.cmd`。也可以执行 `node tools/FilterPages.mjs status` 查看计数。只处理当前已加载的支持页面；同一文档后续插入的匹配广告也会隐藏。刷新、重新打开文章或进入另一篇文章后，需要重新应用。

恢复不需要备份文件：它只移除本工具的页面样式。调试桥断开后，已加入的样式仍可能保留到页面销毁；此时关闭并重新打开文章即可恢复。它与原来的 DLL 部署、恢复入口相互独立。

运行时桥目前仍是本地研究依赖，需要保持一个小程序会话，未纳入自动安装或普通 `Deploy.cmd`。项目不分发第三方挂钩工具、客户端文件或登录页面数据。订阅列表使用精确广告卡片规则，但本轮列表中没有实际广告节点，不能宣称已通过列表现场验收。

开发检查：安装 Playwright 并提供 Edge，执行 `node tests/PageFilterRegression.cjs`。`TEST_BROWSER=chrome` 可改用 Chrome；`PLAYWRIGHT_MODULE` 可指定本机已安装的 Playwright 模块位置。测试只使用合成页面，不访问真实账号数据。

### 订阅聚合列表实验模块

**该实验未通过现场验收，暂不能用于公众号列表去广告。** 本机测试确认客户端启动后资源包恢复原版；`DeploySubscriptions.cmd` 对带签名组件清单保护的资源已改为拒绝修改。恢复入口 `RestoreSubscriptions.cmd` 保留；正常恢复前必须完全退出客户端。

当前仅接受运行时 `26073` 的已校验资源包。模块在订阅列表页面加入精确样式，只隐藏同时具有广告类型、广告标题及卡片类名的节点；普通文章和其他资源保持不变。它不屏蔽网络请求，也不处理文章正文内广告。

备份与状态记录保存在 `.local\subscription`，不要删除。修改前先备份完整资源包，在临时副本校验后替换；恢复会验证其他资源未变化。运行时更新后如果哈希不匹配会停止，不会猜测适配。

副本测试验证了资源修改与恢复算法，但不能证明客户端接受修改。现场部署后包哈希曾正确，启动登录后却与原版备份完全一致，因此本次“未看到广告”不能归因于补丁。该模块仅保留为研究代码，不并入普通 `Deploy.cmd`，不修改组件签名或完整性校验。

只读检查：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\PatchSubscription.ps1 -Mode Plan`。

磁盘状态检查：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\PatchSubscription.ps1 -Mode Status`；`RevertedToOriginal` 表示有部署记录，但文件已回到原版，不代表补丁仍在生效。

- 精确哈希 profile：`4.1.13.65`
- 自适应结构 profile：历史上已在 `4.1.15.11` 和 `4.1.15.50` 样本上通过只读定位；候选数量允许 10 或 11 个。这不代表后续版本或实际过滤效果已经验证
- `2026-11-04`：本机 `4.2.0.12` 样本只读识别为 11 候选、完整补丁状态；未进行该版本的实际部署或广告效果验证
- 目标架构：Windows x64
- 其他版本会先尝试自适应定位；候选数量、函数间距、共同调用目标、语义锚点或字节状态任一不符合时，默认拒绝修改。10/11 个候选仅表示尾部同结构候选数量变化，不会改变实际选中的三个位置。

脚本不依赖 `Get-FileHash`。如果系统 PowerShell 报“无法将 Get-FileHash 项识别为 cmdlet”，请重新下载最新版；当前脚本使用系统自带的 .NET SHA-256 实现，兼容旧版 Windows PowerShell。

### 自适应定位如何工作？

`tools\PatchProfile.ps1` 会在未知哈希的 DLL 上只读扫描稳定的函数签名，并检查：

- 候选函数数量和相对间距；
- 候选函数是否调用同一个内部转换函数；
- 信息流相关的语义字符串是否存在；
- 三个目标位置是否处于明确的原始或已补丁状态。

只有全部检查通过，`Plan` 才会报告候选位置，`Apply` 才会写入。新版结构变化较大时会停止，而不是猜测偏移。版本升级后建议先运行：

```powershell
.\tools\PatchAds.ps1 -Mode Plan -DllPath '<目标 DLL 的完整路径>'
```

精确哈希 profile `4.1.13.65` 的实验补丁位置（自适应版本以 Plan 输出为准）：

| 用途 | 文件偏移 | 原始字节 | 修改后字节 |
| --- | ---: | --- | --- |
| 信息流开关 A | `0x5619AEA` | `85 F6 0F 95 C0` | `31 C0 90 90 90` |
| 信息流开关 B | `0x561A41A` | `85 F6 0F 95 C0` | `31 C0 90 90 90` |
| 页面能力候选开关 | `0x3C079DA` | `85 F6 0F 95 C0` | `31 C0 90 90 90` |

第三处是实验性候选点，不保证适用于所有内容，也不保证过滤效果。升级客户端后必须重新分析，不能直接沿用偏移。

## 手动方式

如果不使用双击脚本，可以在 PowerShell 中执行：

```powershell
$dll = Read-Host '请输入目标 DLL 的完整路径'
.\tools\PatchAds.ps1 -Mode Plan -DllPath $dll
.\tools\PatchAds.ps1 -Mode Apply -DllPath $dll
.\tools\PatchAds.ps1 -Mode ExtendPage -DllPath $dll
```

脚本会在修改前自动创建备份。完整恢复需要提供原版备份：

```powershell
.\tools\PatchAds.ps1 -Mode Restore -DllPath $dll -BackupPath '.\backups\apply-YYYYMMDD-HHMMSS\target.dll.original'
```

追加页面补丁也可以单独撤销：

```powershell
.\tools\PatchAds.ps1 -Mode RestorePrevious -DllPath $dll -BackupPath '.\backups\before-page-YYYYMMDD-HHMMSS\target.dll.previous'
```

所有修改和恢复操作都要求目标客户端完全退出。未知哈希可以尝试受约束的结构定位；不匹配的结构或备份会被拒绝。损坏状态仅允许通过对应备份走恢复流程。

## 回归检查与维护

运行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\Regression.ps1`。测试会在 `.local` 创建合成样本和隔离的脚本副本，不接触安装目录；覆盖 10/11 候选、备份不覆盖、错误备份拒绝、半写入恢复、版本选择和一键部署/恢复。样本不是实际应用，测试通过不代表实际过滤成功。

维护约束、历史问题与验证记录见 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 构建辅助工具

如需编译 UI Automation 辅助程序：

```powershell
.\tools\Build-Tools.ps1
```

输出位于 `dist`，该目录默认被 Git 忽略。生成的程序用法：

```powershell
.\dist\UiProbe.exe --root '<安装根目录>'
.\dist\UiProbe.exe --root '<安装根目录>' --all
.\dist\AdCleaner.exe --root '<安装根目录>' --apply
.\dist\AdCleaner.exe --root '<安装根目录>' --apply --watch
```

辅助清理器只匹配明确命名的广告关闭按钮，不会调用“不感兴趣”，也不会操作聊天、联系人或消息内容。

## 风险与限制

- 修改 DLL 会使其原有数字签名校验显示为哈希不匹配，这是修改签名文件的必然结果。
- 客户端更新、区域配置、服务端下发策略都可能使补丁失效或导致启动异常。
- 这不是通用广告拦截器，也没有对网络请求做粗粒度屏蔽。
- 使用前请自行备份安装目录，并确认自己有权在本机进行测试。
- 本项目按实验代码发布，不承诺稳定性、兼容性或持续维护。

## 许可证

MIT License，详见 [LICENSE](LICENSE)。
