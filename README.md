# Refillable Night Sword and Night Armor

饥荒联机版暗夜剑和暗夜甲充能模组。两种装备均可使用噩梦燃料恢复耐久，并提供耐久倍率、无限耐久和耗尽保留选项。

## 使用方法

1. 拿起噩梦燃料，右键需要修复的暗夜剑或暗夜甲，操作与原版橙色护符（懒人护符 / Lazy Forager）相同。
2. 使用原版“修复”动作及短动作动画；背包、装备栏和地面物品沿用原版的目标判定。
3. 每次消耗一份噩梦燃料，默认恢复最大耐久的 20%，最多恢复到 100%。满耐久时不提供修复动作，也不会消耗燃料。
4. 默认保留耐久耗尽的装备。耗尽至 0% 时，装备会自动卸下回背包，显示破损状态并暂停穿戴。背包满时按原版规则放到鼠标格或掉落脚下。破损期间，暗夜剑不再造成伤害，暗夜甲不再吸收伤害或因受击扣除理智，两者的理智效果和暗影等级也会停用。补充耐久后恢复穿戴和原有属性。

本模组只修改暗夜剑和暗夜甲，不扩展到其他暗夜装备。需要服务端和所有客户端安装。

## 配置

| 配置 | 可选值 | 默认值 |
| --- | --- | --- |
| Language / 语言 | 不播报、中文、English；控制修复和耗尽提示 | 不播报 |
| Night Sword Refill Rate / 暗夜剑充能值 | 10%、20%、25%、33.3%、50%、100% | 20% |
| Night Armor Refill Rate / 暗夜甲充能值 | 10%、20%、25%、33.3%、50%、100% | 20% |
| Equipment Retention / 装备保留 | 耗尽时保留或销毁 | 保留 |
| Maximum Durability / 最大耐久度 | 原版、200%、500%、无限 | 原版 |

默认不显示角色的修复和耐久耗尽台词，修复音效仍正常播放。选择中文或 English 可启用对应语言的播报。已有存档若保存了中文或 English 配置，会继续使用原有选择；需手动改为“不播报”。

剑和甲的充能比例独立设置，最大耐久倍率和耗尽保留选项仍共用。旧版 `refill_rate` 配置继续用于暗夜剑：10%、20%、50% 保留，已移除的 30% 和禁用充能回退为默认 20%；暗夜甲新增 `armor_refill_rate` 配置，默认 20%。33.3% 按 `1/3` 计算，从 0% 起消耗 3 份燃料即可修至满耐久；100% 档消耗一份燃料即可修至满耐久。

安装 Insight（显示详细信息）时，手持噩梦燃料查看暗夜剑或暗夜甲，修复提示会按当前充能比例和装备最大耐久计算，并四舍五入至最多两位小数。接近满耐久时显示实际还能恢复的量；满耐久或材料不符时不显示修复量。“不播报”只控制角色台词，详情提示使用 Insight 的语言设置。

充能比例按各自配置后的最大耐久计算，例如暗夜剑 200 次耐久、20% 充能时，每份恢复 40 次；暗夜甲原版 525 点耐久、25% 充能时，每份恢复 131.25 点。无限耐久下，暗夜剑使用原版“不消耗战斗耐久”设置，暗夜甲跳过战斗耐久扣除但保留原版受击扣理智机制；旧存档中受损的装备仍可修复。

## 实现与存档

- 采用原版橙色护符的 `repairable`、`MATERIALS.NIGHTMARE`、`repairshortaction` 和 `ACTIONS.REPAIR` 流程。噩梦燃料本身已有 `repairer` 组件，无需添加交易组件或修改燃料。
- 暗夜剑保留原版 `finiteuses` 作为唯一耐久数据源，仅在通过 `repairable:Repair` 使用噩梦燃料修复时适配恢复量，直接调用 `finiteuses:Repair(val)` 时保留原参数。
- 暗夜甲保留原版 `armor.condition` 作为耐久数据源。原版 `repairable` 不直接处理护甲耐久，因此用 `justrunonrepaired` 在原版材料校验和单份燃料消耗后调用护甲修复；满耐久时移除修复动作并拒绝消耗。
- 保留原版 `usesdepleted` 标签和 `SetUses` 行为；不修改全局组件方法或 `TUNING`，不注册额外动作，不使用定时燃烧机制。
- 正常卸下后临时移除 `equippable`，避免误触发自动换装或反复触发 `armorbroke`。如果装备被锁定或展示架无法卸装，则保留组件和装备槽，暂停理智效果，修复后恢复。旧存档中已穿戴的零耐久装备会等背包加载完成后再尝试卸下，期间已修复的装备会继续穿戴。
- 破损前保存剑的实际伤害、甲的实际吸收率与受击回调，以及两者的默认暗影等级和自定义等级函数。无限耐久暗夜甲沿用已有受击逻辑和耐久损耗倍率，仅跳过战斗耐久扣除。
- 开启中文或 English 播报时，暗夜剑和暗夜甲在穿戴状态下耗尽耐久都会触发一次耗尽台词，读档或重复设为 0 耐久不会误播报。
- 音效按原版护符区分地面、装备及容器，并通过网络事件通知查看容器的客户端。
- Insight 适配使用其公开的描述后处理接口，仅修正这两种装备的修复提示；噩梦燃料的原版修复值保持不变，橙色护符等其他装备不受影响。未安装 Insight 时无需额外依赖。
- 继续读取原有 `finiteuses` 和 `armor` 存档，包括零耐久装备，无需转换存档。修改耐久倍率后，已有受损装备沿用原版保存的剩余耐久值。

同时修改这两种装备的组件、伤害或修复行为的其他模组可能受加载顺序影响，不能保证全部兼容。

## 上传创意工坊

上传工具的 **Update Data** 选择仓库下的 `nightsword_refill_publish/`，其中仅包含 `modinfo.lua`、`modmain.lua`、`mod.manifest` 和 `scripts/` 下的 `nightsword_refill.lua`、`nightarmor_refill.lua`、`nightsword_refill_common.lua`、`refill_insight.lua`。源码更新后需重新同步这些文件再上传。

当前模组未启用自定义图标，不需要上传 `modicon.xml`。创意工坊封面在仓库根目录：`preview.jpg` 为上传版本，`preview.png` 为生成原图。勾选 **Update Preview Image** 并选择 `preview.jpg` 即可更新封面；封面由工具单独上传，不放入 `nightsword_refill_publish/`。不更换封面时取消该选项。生成提示词见 `preview.prompt.md`。

## 验证

自动测试需要 Lua 5.1 和本机饥荒联机版的 `data/databundles/scripts.zip`，从仓库根目录运行：

```powershell
.\tests\run.ps1 -GameScripts 'D:\Programs\Steam\steamapps\common\Don''t Starve Together\data\databundles\scripts.zip' -Lua 'lua'
```

也可将 `-Lua` 指定为 Lua 5.1 可执行文件的完整路径，并按实际安装位置修改 `-GameScripts`。测试从本机游戏临时提取 `class.lua`、`util/sourcemodifierlist.lua`、`armor`、`equippable`、`finiteuses`、`inventory`、`repairable`、`repairer`、`shadowlevel`、`weapon` 组件以及 `prefabs/player_common.lua`、`actions.lua`、`componentactions.lua`，运行原版修复、卸装、战斗损耗和护甲破损逻辑。测试不修改游戏文件，也不分发游戏源码。

可额外传入 `-InsightScripts 'D:\Programs\Steam\steamapps\workshop\content\322330\2189004162'`，测试会读取本机 Insight 的真实修复描述器，验证提示与实际修复量一致；不传入时仍验证适配逻辑，无需安装 Insight。

覆盖两种装备的六档充能比例与耐久倍率、独立配置、旧配置回退、100% 封顶、满耐久拒绝、错误材料、堆叠消耗、耗尽与恢复、旧存档加载、无限耐久、保留选项、播报语言、Insight 修复提示、其他装备隔离、客户端初始化和音效分支。引擎实体与网络使用替身，实际联机交互仍需进游戏验收：

- 房主和远程客户端分别修复背包、装备栏、地面及容器中的暗夜剑和暗夜甲，检查动作、动画、耐久显示与音效。
- 连续修复至满耐久，确认每次只少一份燃料，满耐久无法继续消耗。
- 将两种装备用至耗尽，保存重进后修复，确认剑的伤害及甲的吸收率与理智属性恢复。
- 分别检查关闭保留、剑和甲的独立充能比例及无限耐久配置，并确认原版橙色护符不受影响。
- 检查“不播报”、中文、English 选项，并在 Insight 下确认两种装备的修复提示随配置和剩余耐久变化。

## English

Night Sword and Night Armor can also be repaired with Nightmare Fuel using the same native repair interaction as the Lazy Forager. Each fuel restores an independently configurable percentage of each item's maximum durability: 10%, 20%, 25%, 33.3%, 50%, or 100% (both default to 20%). The 33.3% rate uses exact 1/3 so 3 Nightmare Fuel fully repair an item from 0%; 100% fully repairs the item with one fuel. Legacy refill settings apply to Night Sword; removed 30% and disabled settings fall back to 20%, and Night Armor defaults to 20%. A fully repaired Night Sword or Night Armor does not consume fuel. With retention enabled, exhausted equipment normally returns to the inventory and cannot be equipped until repaired. If a slot is locked or a display cannot unequip the item, the item stays attached with its effects disabled. Durability multipliers and infinite combat durability (preserving Night Armor's on-hit sanity drain) remain configurable. Character announcements are disabled by default; Chinese and English remain selectable, and repair sounds still play. With Insight, repair tooltips are rounded cleanly and reflect each item's refill setting and remaining durability. All clients require the mod.

## 版本历史

- **1.4.3**：耗尽后自动卸装并显示破损状态，兼容锁定装备和旧存档。修复暗夜剑额外修复量被覆盖、暗夜甲重复触发破损与无限耐久跳过受击逻辑的问题，统一充能计算和 Insight 提示的舍入规则。
- **1.4.1**：剑和甲的充能比例独立设置，均提供 10%、20%、25%、33.3%、50%、100% 六档，默认 20%；Insight 提示跟随各自配置；移除 30% 和禁用充能档位。
- **1.4.0**：新增默认的“不播报”选项；保留中文和 English 播报，修复音效照常播放；修正 Insight 修复提示，使其反映当前配置和实际可恢复量。
- **1.3.0**：新增暗夜甲充能，沿用原版护甲耐久、修复动作及共享配置；耗尽保留时暂时禁用护甲效果。
- **1.2.0**：改用原版橙色护符修复流程；移除全局组件补丁；修正属性恢复、低耐久及零耐久读档处理；加入原版组件回归测试。
- **1.1.0**：原有噩梦燃料交易充能、耐久配置与耗尽保留实现。
