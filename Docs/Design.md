# ChargeCare 的控制与证据

## 系统负责什么

[Apple 电池健康管理](https://support.apple.com/zh-cn/102589)会考虑温度历史和充电模式。[优化电池充电及充电上限](https://support.apple.com/zh-cn/102338)区分学习习惯、延迟充电与手动上限。Apple 芯片 Mac 在 macOS 26.4 及以上可设 80–100%，接电后电量下降超过 5% 时系统会恢复补电。原生上限存在几个百分点的浮动，系统也可能偶尔充满。Apple 没有在该文章承诺「立即充满电」一定在拔电时恢复。

ChargeCare 沿用系统设定，按用户选择发出请求，跟踪自己的任务，不学习作息，不周期性重写上限。恢复完成只意味着系统设定与活动策略已核对。应用不要求强制放电，不保证电量停在某个精确数字，不根据电量超出上限推断系统正在校准。

## 快捷指令

[Apple 26.4 更新说明](https://support.apple.com/zh-cn/125148)确认了「设定电池充电上限」动作。这是下一步优先验证的公开路径。系统有 `/usr/bin/shortcuts` 只说明运行器存在，无法证明某个动作、取值、权限和回执可用。

- [运行说明](https://support.apple.com/zh-cn/guide/shortcuts-mac/apd455c82f02/mac)记载成功与错误的退出状态，以及从动作取得输出的方法。进程退出成功只表明捷径完成。不能拿退出码、固定文本或用户命名当成限值读回。
- [隐私设置](https://support.apple.com/zh-cn/guide/shortcuts-mac/apd961a4fc65/mac)中的权限会随动作与数据变化，可能出现一次性、长期允许或拒绝。不能保证首次授权后在锁屏、唤醒或后台一定可用。
- [XBT Battery 的版本记录](https://github.com/XBTDMT/xbt-battery/blob/main/docs/MACOS-27.md)报告了「获取」动作随版本变化，以及通过读取确认设置的案例。其他配置需重新验证。一个同名快捷指令可以执行任意用户动作。当前版本不列举、创建、安装或运行用户快捷指令。
- 后续在获准设备上先人工核对动作内容、档位与输出。先测试拒绝和取消，然后才允许受控的临时改档、取回数值、检查系统活动策略并恢复。即便日常上限可写，也须另外确认「临时」语义。如果只能永久设为 100% 或只能次日重置，就不开放一次充满。读回缺失、输出异常、权限未知或存在外部控制器时仅监测。

## 能力探测与权限

[MacProfile](../Sources/NativePower/Host.swift) 分开记录系统版本、构建号、原生架构、机型标识、芯片和启动固件。可执行文件含 arm64、x86_64 两个架构。部署目标 macOS 14，不能据此推断硬件能力。

1. [IOPowerSources](https://developer.apple.com/documentation/iokit/iopowersources_h) 读取内置电池电量、供电、充电与充满状态。本机充电时只见 `Is Charging = true` 和 `Is Finishing Charge`，此时允许缺少 `Is Charged`，保留快照且不标记为已满。只读核对 `AppleSmartBattery.ExternalConnected`。连接字段缺失或同供电来源矛盾时显示「接线未知」，不以电池供电推断物理拔线。
2. 在 Apple 芯片与系统版本符合原生上限条件时，仅读 `pmset -g battlimit`，过滤已终止策略，合并重复的相同值。互相矛盾、禁止充满、非手动上限或格式未知都不推断为可控。这一子命令与输出格式可能随版本变化。
3. [NativePower](../Sources/NativePower/NativePower.swift) 和 [PowerBridge](../Sources/PowerBridge/PowerBridge.m) 双重限制专用后端。本机组合为原生 arm64、Mac15,6、Apple M3 Pro、27.3.1 (26C91)、mBoot-20457.61.4。初次控制需阅读说明并主动同意。0.1 的授权失效。0.3 没有拓宽可写范围，沿用 0.2 的控制授权标识，须匹配同一机型、芯片、系统构建和固件。记录保存在用户本地，关联后端版本和硬件配置。应用开关无法授予系统权限。
4. 私有框架 PowerUI 从固定系统路径加载。检查类、方法类型、支持标志、实际可选档位和两次系统状态。已观察到 `getMCLLimitWithError:` 返回 80、85，日常状态值为 1，与活动手动策略吻合。方法存在不代表会获准写入。
5. 只有合格的正常设定和一致的手动策略才能申请一次充满。调用 `temporarilyDisableMCL:`，不发永久 100% 设定。原始状态 3 与 100 的组合仅为临时覆盖候选，来自[其他系统版本的观察](https://github.com/lingyired/status-trio/blob/main/docs/charge-to-full-now-poc.md)，仍需本机实证。恢复和日常设置使用 `setMCLLimit:error:`，只能传入原生可选的 80、85、90、95。
6. 接口返回肯定结果只代表请求被接受。观察到 100 和临时状态、但活动策略仍为原值时继续等待。活动手动记录消失时只显示临时设定已读回。读不到活动策略与明确没有手动上限是不同状态。系统拒绝时不提权。

## 日常上限与充电显示

本机的「系统设置 → 电池」会先于 IOPowerSources 更新。只在上述已适配配置上，额外核对 PowerUI 的 `smartChargingUIState:chargeLimit:chargingOverrideAllowed:withError:` 签名并读取界面状态。实测状态 13 对应「正在充电至上限」，14 对应「已充至上限」。该方法的 `chargeLimit` 输出在两档都是 100，显示百分比只取与活动手动策略一致的日常设定。

仅在接线明确、外部供电、没有待确认的改档或临时任务时显示该状态。13 还要求电量低于上限且未满，14 要求电量等于上限。查询失败、状态陌生或条件不符时，面板按供电读数显示。接电未充电且电量恰好等于无冲突的生效上限时，可提示已达上限。电量低于上限本身不能证明正在充电。

首页、分析页和 `--inspect` 分开显示充电进度和供电读数。接线由 `ExternalConnected` 核对，供电来源和充电标志分别取自 IOPowerSources 的 `Power Source State`、`Is Charging`。例如「已接电 · 外部供电 · 未充电」表示系统报告使用外部电源且电池未在充电，无法据此确认具体硬件供电路径。已接线时也可能显示「电池供电」。接线不明时标注「接线未知」，电池供电和充电标志冲突时标注「充电待确认」。

PowerUI 先显示正在充至上限时，若底层仍未报充电，第二行注明「尚未报告充电」。调回上限时若底层仍报充电，则注明「仍报告充电中」。界面状态不参与写入、恢复、充满判定或温度采样。改档后立即读回，面板可见时即使电量、供电与充电标志都没变，也会响应电源通知重读完整状态。

## 健康信息与档位

[HealthReader](../Sources/NativePower/HealthReader.swift) 先核对唯一在位的内置电池，忽略外接 UPS。读取固定路径的 `/usr/sbin/system_profiler SPPowerDataType -json -detailLevel mini -timeout 4`，另设 6 秒进程终止保护。只解析 `spbattery_information` 的 `sppower_battery_health_info`。这些 JSON 键和文字值可能随机型、系统和本地化变化。进程失败或字段无法确认时，按项显示缺失原因。应用不保留原始响应。

| 指标 | 接受的读数 | 拒绝推断 |
| --- | --- | --- |
| 健康 | `sppower_battery_health`，缺失时查看 IOPS 的 BatteryHealthCondition 和 BatteryHealth。若正常与异常信息冲突，提示核对 | 未识别枚举、缺失值或循环次数不用于判健康 |
| 最大容量 | `sppower_battery_health_maximum_capacity`，只接受带百分号的 1–100 整数 | IOPS 的 Max Capacity 是当前电量的分母。原始 mAh、标称容量或二者比值不能替代系统最大容量 |
| 循环 | `sppower_battery_cycle_count`，同 `AppleSmartBattery.CycleCount` 交叉检查，系统报告缺项时可单用后者 | 设计循环数、布尔值、小数、负值和 65535 等异常值不采用。两处有效值不同先提示刷新 |

[分析逻辑](../Sources/ChargeCore/Health.swift) 根据当前可用信息显示一条说明。优先提示非正常健康报告、来源矛盾、偏热或整机热压力，再考虑策略冲突和本次任务。只有接线明确、接电未充电且电量等于有效手动上限，才说与该上限相符。读数可以解释当前现象，无法排除其他原因。参考 [Apple 的健康信息](https://support.apple.com/zh-cn/102589)、[循环次数](https://support.apple.com/zh-cn/102888)及[接电未充电说明](https://support.apple.com/zh-cn/guide/mac-help/mh20876/mac)。分析结果不送入充电控制器，不更改偏好。

[日常档位按钮](../Sources/PanelUI/PanelButtons.swift)只遍历 `Policy.daily` 的 80、85、90、95 四个值。桥接层保留 `availableChargeLimitsWithError:` 返回的完整整数集合。写入前重新核对档位、授权和当前策略，设备额外报告的数值不会自动变成可写档。没有精确匹配就拒绝请求。当前档位、隔离只读、未返回、忙碌或冲突状态下均不会产生改档事件。首次授权与选档分开，100% 仅走临时充满流程。

关键信息按来源独立处理。即使供电字段不完整，只要 [HealthReader](../Sources/NativePower/HealthReader.swift) 仍能确认唯一的内置电池，就可以展示可验证的健康项。缺少完整供电数据仍会锁定控制。右上角「兼容与使用」显示设备和系统条件。隔离只读使用带圆圈的叶片，提示与常规模式有别。

文字操作使用原生按钮，整行包含图标、文字和快捷键。每项独立监听 `onHover`，禁用项不给出可操作的反馈。高亮只绘制在原有边界内，避免布局跳动。增强对比度使用较深边框，减弱动态效果取消过渡。没有新增轮询或全局鼠标监听。

## 恢复状态机

[Controller](../Sources/ChargeCore/Controller.swift) 串行处理用户意图与电源事件。演示与模拟测试走同一套状态转换。`Journal` 使用本地 JSON 原子替换。只保存开关、配置标识和任务恢复所需字段，不留温度或电量时间序列。0.1 的有效记录可读，迁移后旧版不应继续操作同一状态目录。

| 输入 | 处理 |
| --- | --- |
| 启动单次充满 | 先落盘原值、开始时间与待确认阶段，再发一次请求。未发送时可安全撤销任务，结果不明保留证据 |
| 读回延迟 | 不重复调用。日常改档等待 60 秒，超时提示核对。单次充满一直看不到覆盖时，60 秒后保留原值并提示，不把旧值当成成功恢复 |
| 达到 100%、经过 12 小时、回拨时钟 | 不触发恢复。若已读到系统自行恢复原值，会核对后告知，不强行覆盖系统 |
| 提前拔电、快速拔插或取消 | 先持久化恢复意图，发生明确拔电事件后即使读取时已重连也会处理。只在状态与策略允许时尝试恢复原值 |
| 离线读到原值 | 暂留记录。再次接电确认原值与活动手动策略一致后结束。已恢复的值不重复写 |
| 恢复失败、磁盘或权限异常 | 失败保留记录。每种供电状态至多自动尝试一次，跨进程保留尝试标记，另可手动重试。存储异常锁定写入，提供系统设置入口 |
| 睡眠、重启或应用退出 | 没有守护程序。退出不取消任务。恢复运行后仍接电会提示可能漏过拔插，提供继续与取消。若已拔电或已有恢复意图继续核对。不会重新发起充满 |
| 外部改档、冲突 | 暂停自动控制，保留原值与对方新值，提供保留当前值并停止跟踪的二次确认。未知来源的 100% 不主动接管 |

**剩余风险**　无法识别两次采样间完全漏掉的拔插，也无法可靠区分其他控制器写入完全相同的临时值。预检与系统调用之间仍有竞态。崩溃发生在发出请求与记录确认之间时，重开后不会假定请求已成功，需要人工核对。系统更新、不可用的私有方法或权限变化可能导致无法自动恢复。系统设置是最后的恢复入口。

## 温度与养护策略

[传感器解析](../Sources/NativePower/Sensors.swift) 只读内置电池。优先使用公开 IOPS 的摄氏度字段。本机该字段缺失，`AppleSmartBattery` 顶层也没有温度，子节点 `AppleSmartBatteryPack.BatteryData.Temperature` 为可用候选。实测原始 2039 对应约 20.39°C，同期标识为 gas gauge battery 的温度传感器约 20.0–20.4°C。两个接口可能共享底层来源。生产程序不访问这些额外的 HID 设备。

- 单位经本机交叉检查后采用百分之一摄氏度。其他机型必须有公开温度佐证才能沿用这一解析，避免把老设备的其他单位误读。参考 [Apple 驱动历史实现](https://github.com/apple-oss-distributions/PowerManagement/blob/main/AppleSmartBatteryManager/AppleSmartBattery.cpp#L1523-L1536)、[Stats](https://github.com/exelban/stats/blob/master/Modules/Battery/readers.swift#L231-L254) 和 [XBT Battery](https://github.com/XBTDMT/xbt-battery/blob/main/app/Monitoring/BatterySnapshot.swift#L251-L266)。
- 私有读数需要电池更新时间。过期超过 180 秒、明显来自未来、多个电池包、类型错误、非有限值、读数不可信时降级。1–75°C 仅是当前解析器的有效数据范围。没有推断单个电芯最高温度。
- [HeatWatch](../Sources/ChargeCore/Temperature.swift) 在至少 30 秒间隔的两个高读数后显示菜单栏提醒。低于 37°C 后解除，读不到不宣告降温。42°C/37°C 参考 [XBT Battery 的提醒](https://github.com/XBTDMT/xbt-battery/blob/main/app/Monitoring/BatteryHeatAlert.swift)，是降低误报和反复提示的产品参数。[Apple 的 35°C 建议](https://www.apple.com/batteries/maximizing-performance/)用于周围环境。整机 [thermalState](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum) 单独显示。
- [AlDente Pro](https://apphousekitchen.com/aldente-overview/features/) 提供拔电结束 Top Up、热保护与 Sailing。ChargeCare 采用拔电结束的交互。热保护仅提供提醒和可选的新请求拦截。若电量为 50%，设为最低 80% 并不能保证立刻停充。自定区间还需要独立控制回充起点。目前不具备经过验证的暂停、解除、崩溃保护和冲突仲裁能力。
- [batt 兼容记录](https://charlie0129.github.io/batt/compatibility/)说明系统和固件需要分开验证。[batt 单次充满](https://charlie0129.github.io/batt/usage/#charge-once)在满电后恢复。[ChargeSurf](https://github.com/mirakoz/ChargeSurf) 和 [OpenDente](https://github.com/killerk3emstar/OpenDente) 展示了不同的温度控制与特权服务设计。作者的单机结果不能外推。未使用它们的 GPL 代码，也不采用绕过系统限制或改写系统服务偏好的方式。

## 运行开销

[Runtime](../Sources/ChargeCare/Runtime.swift) 监听电源、唤醒和整机热状态。正常关面板时，启用提醒且接电未充电每 120 秒补一次温度，充电中约 60 秒，偏热约 45 秒。温度专用刷新不请求完整策略、不写恢复记录。电池供电时若未常显且无告警，主要依赖系统事件。关闭提醒和常显、没有任务且电源监听正常时不设循环定时器。

健康读取单独使用低优先级任务，不占用事件队列。打开面板或展开分析时按缓存年龄取数，完整报告 30 分钟，缺项报告 60 秒。唤醒时失效，面板可见才重新请求。`⌘R` 可强制刷新，已有读取进行中时合并。不会为健康分析增加后台定时器。

面板打开时约 20 秒刷新，日常设置未确认时约 6 秒。单次充满开始阶段约 4 秒，稳定后约 60 秒，断电且等待确认时约 180 秒。系统通知优先，定时器允许最多 15% 的调度余量。监听创建失败时约 120 秒补查。没有续航或零开销承诺。
