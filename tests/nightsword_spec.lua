-- Lua 5.1 integration tests using real DST components and action handlers.
local game = assert(arg[1], "Pass an extracted game scripts directory")
package.path = "scripts/?.lua;"..game.."/?.lua;"..package.path
require("class")

-- The extracted Armor:SetCondition uses the game's math extension.
function math.clamp(value, min_val, max_val)
    if value < min_val then return min_val end
    if value > max_val then return max_val end
    return value
end

MATERIALS = { NIGHTMARE = "nightmare", WOOD = "wood" }
ACTIONS = { REPAIR = {}, ATTACK = {} }
EQUIPSLOTS = { HANDS = "hands", HEAD = "head", BODY = "body" }
-- Inventory:ApplyDamage iterates the game's registered slots by ID.
EquipSlot = {
    Count = function() return 3 end,
    FromID = function(id)
        return id == 1 and EQUIPSLOTS.HANDS or (id == 2 and EQUIPSLOTS.HEAD or EQUIPSLOTS.BODY)
    end,
}
TUNING = { WET_ITEM_DAPPERNESS = -0.333 }
TheWorld = { ismastersim = true }
local dedicated = true
TheNet = { IsDedicated = function() return dedicated end }
ThePlayer = {}
EntityScript = { is_instance = function() return false end }
ProfileStatsSet = function() end
ProfileStatsAdd = function() end
local client_sounds = 0
TheFocalPoint = { SoundEmitter = { PlaySound = function() client_sounds = client_sounds + 1 end } }
net_event = function()
    return { count = 0, push = function(self) self.count = self.count + 1 end }
end

local function ExtractFunction(file, pattern, prefix)
    local handle = assert(io.open(game.."/"..file, "r"))
    local source = handle:read("*a"):gsub("\r", "")
    handle:close()
    local body = assert(source:match(pattern), "Game function not found: "..file)
    return assert(loadstring("return "..(prefix or "")..body.."\nend", file))()
end

local NativeRepair = ExtractFunction("actions.lua", "ACTIONS%.REPAIR%.fn = (function%(act%).-)\nend")
local CollectRepair = ExtractFunction("componentactions.lua",
    "repairer = (function%(inst, doer, target, actions, right%).-)\n        end,")
local NativeAttack = ExtractFunction("components/weapon.lua",
    "function Weapon:OnAttack%(attacker, target, projectile%)(.-)\nend",
    "function(self, attacker, target, projectile)")
local NativeApplyDamage = ExtractFunction("components/inventory.lua",
    "function Inventory:ApplyDamage%(damage, attacker, weapon, spdamage%)(.-)\nend",
    "function(self, damage, attacker, weapon, spdamage)")
local NativeUnequip = ExtractFunction("components/inventory.lua",
    "function Inventory:Unequip%(equipslot, slip, force%)(.-)\nend",
    "function(self, equipslot, slip, force)")
local NativeArmorBroke = ExtractFunction("prefabs/player_common.lua",
    "function fns%.ArmorBroke%(inst, data%)(.-)\nend",
    "function(inst, data)")
local FiniteUses = require("components/finiteuses")
local Configure = require("nightsword_refill")
local ConfigureArmor = require("nightarmor_refill")
local RegisterInsight = require("refill_insight")
local NativeInsightDescribe
if arg[2] ~= nil then
    Round = function(value, places)
        local scale = 10 ^ places
        return math.floor(value * scale + .5) / scale
    end
    NativeInsightDescribe = assert(loadfile(arg[2].."/scripts/descriptors/repairable.lua"))().Describe
end
local function Equal(actual, expected)
    assert(actual == expected, tostring(actual).." ~= "..tostring(expected))
end
local function Near(actual, expected)
    assert(math.abs(actual - expected) < 0.000001, tostring(actual).." ~= "..tostring(expected))
end
local function EffectiveFraction(rate)
    return rate == .333 and (1 / 3) or rate
end
local function CheckInsightAmount(description, amount, percent)
    local value, rate = description:match("^nightmarefuel restores ([%d%.]+) %(([%d%.]+)%%%)$")
    assert(value and math.abs(tonumber(value) - amount) <= .005001, description)
    assert(rate and math.abs(tonumber(rate) - percent) <= .005001, description)
end

local function EquippableReplica()
    return {
        slot = nil,
        prevent = false,
        SetEquipSlot = function(self, slot) self.slot = slot end,
        SetPreventUnequipping = function(self, prevent) self.prevent = prevent end,
    }
end

local function Entity()
    local inst = { components = {}, replica = {}, tags = {}, events = {}, tasks = {}, sounds = 0, GUID = 1 }
    inst.replica.inventoryitem = {
        walkspeedmult = 1,
        restrictedtag = nil,
        SetWalkSpeedMult = function(self, mult) self.walkspeedmult = mult end,
        SetEquipRestrictedTag = function(self, tag) self.restrictedtag = tag end,
    }
    function inst:AddTag(tag) self.tags[tag] = true end
    function inst:RemoveTag(tag) self.tags[tag] = nil end
    function inst:HasTag(tag) return self.tags[tag] == true end
    function inst:HasAnyTag(...)
        for i = 1, select("#", ...) do
            if self.tags[select(i, ...)] then return true end
        end
        return false
    end
    function inst:GetIsWet() return false end
    function inst:GetPosition() return { x = 0, y = 0, z = 0 } end
    function inst:Remove()
        self:PushEvent("onremove")
        self.removed = true
    end
    function inst:IsValid() return not self.removed end
    function inst:ListenForEvent(event, fn)
        self.events[event] = self.events[event] or {}
        table.insert(self.events[event], fn)
    end
    function inst:RemoveEventCallback(event, fn)
        local list = self.events[event]
        if list == nil then return end
        for i = #list, 1, -1 do
            if list[i] == fn then table.remove(list, i) end
        end
    end
    function inst:PushEvent(event, data)
        for _, fn in ipairs(self.events[event] or {}) do fn(self, data) end
    end
    function inst:DoTaskInTime(_, fn, ...)
        table.insert(self.tasks, { fn = fn, args = { ... } })
    end
    function inst:RunTasks()
        local tasks = self.tasks
        self.tasks = {}
        for _, task in ipairs(tasks) do task.fn(self, unpack(task.args)) end
    end
    function inst:AddComponent(name)
        if name == "equippable" then self.replica.equippable = EquippableReplica() end
        local cmp = require("components/"..name)(self)
        self.components[name] = cmp
        return cmp
    end
    function inst:RemoveComponent(name)
        local cmp = self.components[name]
        if cmp ~= nil then
            self.components[name] = nil
            if cmp.OnRemoveFromEntity ~= nil then
                cmp:OnRemoveFromEntity()
            end
            self.replica[name] = nil
        end
    end
    inst.entity = {
        GetParent = function() return inst.parent end,
        AddSoundEmitter = function()
            inst.SoundEmitter = { PlaySound = function() inst.sounds = inst.sounds + 1 end }
        end,
    }
    return inst
end

local function Player()
    local owner = Entity()
    owner.entity:AddSoundEmitter()
    owner.messages = {}
    owner.events_received = {}
    owner.components.talker = { Say = function(_, message) table.insert(owner.messages, message) end }
    owner.replica.inventory = {
        IsOpenedBy = function(_, player) return player == ThePlayer end,
        IsHeavyLifting = function() return false end,
    }
    local inv = {
        inst = owner,
        equipslots = {},
        items = {},
        ApplyDamage = NativeApplyDamage,
        Unequip = NativeUnequip,
        IsHeavyLifting = function() return false end,
        GetOverflowContainer = function() return nil end,
    }
    function inv:GetEquippedItem(slot)
        return self.equipslots[slot]
    end
    function inv:FindItem(fn)
        for _, item in ipairs(self.items) do
            if fn(item) then return item end
        end
    end
    function inv:RemoveItem(item)
        for i, entry in ipairs(self.items) do
            if entry == item then
                table.remove(self.items, i)
                return item
            end
        end
    end
    function inv:GiveItem(item, slot, src_pos)
        if item == nil or not item:IsValid() then return false end
        if self.full then
            if self.activeitem == nil then
                item.components.inventoryitem.owner = owner
                self.activeitem = item
                return true
            end
            item.components.inventoryitem.owner = nil
            item.dropped_at = src_pos
            return false
        end
        item.components.inventoryitem.owner = owner
        table.insert(self.items, item)
        if item.components.equippable ~= nil then
            item.components.equippable:ToPocket()
        end
        return true
    end
    function inv:Equip(item)
        if item == nil or item.components.equippable == nil or not item:IsValid() then
            return false
        end
        local slot = item.components.equippable.equipslot
        local current = self.equipslots[slot]
        if current ~= nil and current.components.equippable:ShouldPreventUnequipping() then
            return false
        end
        self:RemoveItem(item)
        local old = self:Unequip(slot)
        if old ~= nil then
            self:GiveItem(old)
        end
        item.components.inventoryitem.owner = owner
        self.equipslots[slot] = item
        item.components.equippable:Equip(owner)
        return true
    end
    owner.components.inventory = inv
    owner:ListenForEvent("armorbroke", function(inst, data)
        table.insert(owner.events_received, { event = "armorbroke", data = data })
        NativeArmorBroke(inst, data)
    end)
    owner:ListenForEvent("toolbroke", function(inst, data)
        table.insert(owner.events_received, { event = "toolbroke", data = data })
        local same = inst.components.inventory:FindItem(function(item)
            return item.prefab == data.tool.prefab and item.components.equippable ~= nil
        end)
        if same ~= nil then
            inst.components.inventory:Equip(same)
        end
    end)
    return owner
end

local function Sword(overrides, configure)
    local inst = Entity()
    inst.prefab = "nightsword"
    inst:AddComponent("finiteuses")
    inst.components.finiteuses:SetOnFinished(inst.Remove)
    inst.components.weapon = { inst = inst, damage = 91, SetDamage = function(self, value) self.damage = value end,
        attackwearmultipliers = { Get = function() return 1 end } }
    inst:AddComponent("equippable")
    inst.components.equippable.equipslot = EQUIPSLOTS.HANDS
    inst.components.equippable.dapperness = -7
    inst.components.equippable.is_magic_dapperness = true
    inst.equip_events = 0
    inst.unequip_events = 0
    inst.components.equippable:SetOnEquip(function(self) self.equip_events = self.equip_events + 1 end)
    inst.components.equippable:SetOnUnequip(function(self) self.unequip_events = self.unequip_events + 1 end)
    inst:AddComponent("shadowlevel")
    inst.components.shadowlevel:SetDefaultLevel(2)
    inst.components.inventoryitem = {}
    inst.components.hauntable = { onhaunt = function() return "launched" end,
        SetOnHauntFn = function(self, fn) self.onhaunt = fn end }
    local options = { refill_rate = .2, maximum_use = 1, wont_break = true, language = "none" }
    for key, value in pairs(overrides or {}) do options[key] = value end
    (configure or Configure)(inst, options)
    return inst
end

local function NightArmor(overrides, configure)
    local inst = Entity()
    inst.prefab = "armor_sanity"
    inst:AddComponent("armor")
    inst.components.armor:InitCondition(525, .95)
    inst.sanity_drain = 0
    inst.components.armor.ontakedamage = function(self, damage_amount)
        self.sanity_drain = self.sanity_drain + damage_amount * .1
    end
    inst:AddComponent("equippable")
    inst.components.equippable.equipslot = EQUIPSLOTS.BODY
    inst.components.equippable.dapperness = -3
    inst.components.equippable.is_magic_dapperness = true
    inst.equip_events = 0
    inst.unequip_events = 0
    inst.components.equippable:SetOnEquip(function(self) self.equip_events = self.equip_events + 1 end)
    inst.components.equippable:SetOnUnequip(function(self) self.unequip_events = self.unequip_events + 1 end)
    inst:AddComponent("shadowlevel")
    inst.components.shadowlevel:SetDefaultLevel(2)
    inst.components.inventoryitem = {}
    local options = { refill_rate = .2, maximum_use = 1, wont_break = true, language = "none" }
    for key, value in pairs(overrides or {}) do options[key] = value end
    (configure or ConfigureArmor)(inst, options)
    return inst
end

local function Helmet()
    local inst = Entity()
    inst.prefab = "footballhat"
    inst:AddComponent("armor")
    inst.components.armor:InitCondition(2000, .8)
    inst:AddComponent("equippable")
    inst.components.equippable.equipslot = EQUIPSLOTS.HEAD
    inst.components.inventoryitem = {}
    return inst
end

local function Fuel(count, prefab, material)
    local item = Entity()
    item.prefab = prefab or "nightmarefuel"
    item:AddComponent("repairer")
    item.components.repairer.repairmaterial = material or MATERIALS.NIGHTMARE
    item.components.repairer.finiteusesrepairvalue = 50
    item.count = count or 1
    item.consumed = 0
    item.components.stackable = { Get = function()
        item.count = item.count - 1
        return { Remove = function() item.consumed = item.consumed + 1 end }
    end }
    return item
end

local function Repair(inst, fuel, doer)
    return NativeRepair({ target = inst, invobject = fuel, doer = doer })
end
local function HasRepairAction(inst, fuel, doer)
    local actions = {}
    CollectRepair(fuel, doer or Player(), inst, actions, true)
    return actions[1] == ACTIONS.REPAIR
end

local passed = 0
local function Test(name, fn)
    fn()
    passed = passed + 1
    print("PASS "..name)
end

Test("mod entry registers only night sword and night armor prefabs", function()
    local hooks = {}
    local env = setmetatable({ GetModConfigData = function() end, AddSimPostInit = function() end,
        AddPrefabPostInit = function(name, fn) hooks[name] = fn end }, { __index = _G })
    local main = assert(loadfile("modmain.lua"))
    setfenv(main, env)()
    Equal(type(hooks.nightsword), "function")
    Equal(type(hooks.armor_sanity), "function")
    local count = 0
    for _ in pairs(hooks) do count = count + 1 end
    Equal(count, 2)
    assert(loadfile("modinfo.lua"))
end)

Test("default silence and existing language choices work through mod entry", function()
    local info = {}
    setfenv(assert(loadfile("modinfo.lua")), info)()
    local language
    for _, option in ipairs(info.configuration_options) do
        if option.name == "lang" then language = option end
    end
    Equal(language.default, "none")
    local default_is_selectable = false
    for _, option in ipairs(language.options) do
        if option.data == language.default then default_is_selectable = true end
    end
    Equal(default_is_selectable, true)

    for _, choice in ipairs({ { value = language.default }, { value = false }, { value = true }, {} }) do
        local hooks = {}
        local env = setmetatable({
            AddSimPostInit = function() end,
            GetModConfigData = function(name)
                if name == "lang" then return choice.value end
            end,
            AddPrefabPostInit = function(name, fn) hooks[name] = fn end,
        }, { __index = _G })
        setfenv(assert(loadfile("modmain.lua")), env)()
        local sword = Sword(nil, hooks.nightsword)
        local armor = NightArmor(nil, hooks.armor_sanity)
        local owner = Player()
        owner.components.inventory:Equip(sword)
        owner.components.inventory:Equip(armor)

        sword.components.finiteuses:SetUses(0)
        Equal(Repair(sword, Fuel(), owner), true)
        sword.components.finiteuses:SetUses(90)
        Equal(Repair(sword, Fuel(), owner), true)
        armor.components.armor:SetPercent(0)
        Equal(Repair(armor, Fuel(), owner), true)
        armor.components.armor:SetPercent(.9)
        Equal(Repair(armor, Fuel(), owner), true)
        if type(choice.value) == "boolean" then
            local expected = choice.value and {
                "Night Sword durability exhausted.", "Night Sword durability restored: 20%.",
                "Night Sword fully repaired.", "Night Armor durability exhausted.",
                "Night Armor durability restored: 20%.", "Night Armor fully repaired.",
            } or {
                "暗夜剑耐久度耗尽。", "暗夜剑耐久度恢复：20%。", "暗夜剑完全修复。",
                "暗夜甲耐久度耗尽。", "暗夜甲耐久度恢复：20%。", "暗夜甲完全修复。",
            }
            Equal(#owner.messages, #expected)
            for i, message in ipairs(expected) do Equal(owner.messages[i], message) end
        else
            Equal(#owner.messages, 0)
        end
    end
end)

Test("Insight integration is optional and registers after mods initialize", function()
    Equal(RegisterInsight(nil, "test", { refill_rate = .2, armor_refill_rate = .2 }), false)
    Equal(RegisterInsight({ API = {} }, "test", { refill_rate = .2, armor_refill_rate = .2 }), false)
    local register_calls = 0
    local insight = { API = { AddDescriptorPostDescribe = function(name, descriptor, callback)
        Equal(name, "test")
        Equal(descriptor, "repairable")
        Equal(type(callback), "function")
        register_calls = register_calls + 1
    end } }
    Equal(RegisterInsight(insight, "test", { refill_rate = 0, armor_refill_rate = 0 }), false)
    local initialize
    local globals = {}
    local env = setmetatable({
        GLOBAL = globals, modname = "test", GetModConfigData = function() end,
        AddPrefabPostInit = function() end,
        AddSimPostInit = function(fn) initialize = fn end,
    }, { __index = _G })
    setfenv(assert(loadfile("modmain.lua")), env)()
    initialize()
    Equal(register_calls, 0)
    globals.Insight = insight
    initialize()
    Equal(register_calls, 1)
end)

local function InsightCallback(rate)
    local callback
    RegisterInsight({ API = { AddDescriptorPostDescribe = function(_, _, fn) callback = fn end } },
        "test", { refill_rate = rate, armor_refill_rate = rate })
    return callback
end

local function InsightDescription(inst, fuel, callback)
    local context = {
        player = { components = { inventory = { GetActiveItem = function() return fuel end } } },
        config = { repair_values = 0 },
        lstr = { repairer = { held_repair = "%s restores %s (%s%%)" } },
    }
    local descriptions = {}
    if NativeInsightDescribe ~= nil then
        descriptions[1] = NativeInsightDescribe(inst.components.repairable, context)
    end
    callback(inst.components.repairable, context, descriptions)
    return descriptions[1]
end

Test("equipment refill menus contain exactly six rates and default to twenty percent", function()
    local info = {}
    setfenv(assert(loadfile("modinfo.lua")), info)()
    local found = 0
    for _, option in ipairs(info.configuration_options) do
        if option.name == "refill_rate" or option.name == "armor_refill_rate" then
            found = found + 1
            Equal(option.default, .2)
            Equal(#option.options, 6)
            for i, rate in ipairs({ .1, .2, .25, .333, .5, 1 }) do
                Equal(option.options[i].data, rate)
                Equal(option.options[i].description, string.format("%g%%", rate * 100))
            end
        end
    end
    Equal(found, 2)
end)

local function RefillEntry(config)
    local hooks, initialize, callback
    hooks = {}
    local env = setmetatable({
        GetModConfigData = function(name) return config[name] end,
        AddPrefabPostInit = function(name, fn) hooks[name] = fn end,
        AddSimPostInit = function(fn) initialize = fn end,
        modname = "test",
        GLOBAL = { Insight = { API = { AddDescriptorPostDescribe = function(_, _, fn) callback = fn end } } },
    }, { __index = _G })
    setfenv(assert(loadfile("modmain.lua")), env)()
    initialize()
    return hooks, callback
end

Test("independent rates drive native repairs speech and Insight through mod entry", function()
    for _, sword_rate in ipairs({ .1, .2, .25, .333, .5, 1 }) do
        for _, armor_rate in ipairs({ .1, .2, .25, .333, .5, 1 }) do
            local hooks, callback = RefillEntry({ refill_rate = sword_rate, armor_refill_rate = armor_rate, lang = true })
            local sword, armor = Sword(nil, hooks.nightsword), NightArmor(nil, hooks.armor_sanity)
            local owner, message = Entity()
            owner.components.talker = { Say = function(_, text) message = text end }
            for _, item in ipairs({ { inst = sword, rate = sword_rate, name = "Night Sword" },
                { inst = armor, rate = armor_rate, name = "Night Armor" } }) do
                local durability = item.inst.components.finiteuses or item.inst.components.armor
                durability:SetPercent(0)
                local maximum = durability.total or durability.maxcondition
                local fraction = EffectiveFraction(item.rate)
                CheckInsightAmount(InsightDescription(item.inst, Fuel(), callback).description,
                    maximum * fraction, fraction * 100)
                Equal(Repair(item.inst, Fuel(), owner), true)
                Near(durability:GetPercent(), fraction)
                Equal(message, item.rate == 1 and item.name.." fully repaired."
                    or string.format("%s durability restored: %g%%.", item.name, item.rate * 100))
            end
        end
    end
end)

Test("missing and removed legacy rates use defaults independently", function()
    for _, config in ipairs({ {}, { refill_rate = .3, armor_refill_rate = 0 },
        { refill_rate = 0, armor_refill_rate = .3 }, { refill_rate = .5 },
        { refill_rate = .3, armor_refill_rate = .25 } }) do
        local hooks, callback = RefillEntry(config)
        local rates = { config.refill_rate == .5 and .5 or .2, config.armor_refill_rate == .25 and .25 or .2 }
        for i, inst in ipairs({ Sword(nil, hooks.nightsword), NightArmor(nil, hooks.armor_sanity) }) do
            local durability = inst.components.finiteuses or inst.components.armor
            durability:SetPercent(0)
            local maximum = durability.total or durability.maxcondition
            CheckInsightAmount(InsightDescription(inst, Fuel(), callback).description,
                maximum * rates[i], rates[i] * 100)
            Equal(Repair(inst, Fuel()), true)
            Near(durability:GetPercent(), rates[i])
        end
    end
end)

Test("Insight hints match actual repairs for both equipment types and all configurations", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        for _, rate in ipairs({ .1, .2, .25, .333, .5, 1 }) do
            local callback = InsightCallback(rate)
            local fraction = EffectiveFraction(rate)
            for _, multiplier in ipairs({ 1, 2, 5, 999 }) do
                for _, percent in ipairs({ 0, .1, .95 }) do
                    local inst = factory({ refill_rate = rate, maximum_use = multiplier })
                    local durability = inst.components.finiteuses or inst.components.armor
                    durability:SetPercent(percent)
                    local maximum = durability.total or durability.maxcondition
                    local before = durability:GetPercent() * maximum
                    local amount = math.min(maximum * fraction, maximum - before)
                    local fuel = Fuel(2)
                    local description = InsightDescription(inst, fuel, callback)
                    CheckInsightAmount(description.description, amount, amount / maximum * 100)
                    Equal(fuel.count, 2)
                    Equal(fuel.components.repairer.finiteusesrepairvalue, 50)
                    Equal(Repair(inst, fuel), true)
                    Near(durability:GetPercent() * maximum - before, amount)
                    Equal(fuel.count, 1)
                end
            end
        end
    end
end)

Test("Insight hints round combat damage percentages cleanly without scientific notation", function()
    local callback = InsightCallback(.2)
    local armor = NightArmor()
    armor.components.armor:SetCondition(525 - 19)
    Equal(InsightDescription(armor, Fuel(), callback).description, "nightmarefuel restores 19 (3.62%)")
    armor.components.armor:SetCondition(525 - 1e-7)
    Equal(InsightDescription(armor, Fuel(), callback).description, "nightmarefuel restores 0 (0%)")
    armor.components.armor:SetCondition(525 - 10.125)
    Equal(InsightDescription(armor, Fuel(), callback).description, "nightmarefuel restores 10.13 (1.93%)")
    local sword = Sword()
    sword.components.finiteuses:SetUses(0)
    Equal(InsightDescription(sword, Fuel(), InsightCallback(.333)).description,
        "nightmarefuel restores 33.33 (33.33%)")
end)

Test("33.3 percent rate reaches exact 100 percent in three fuels across multipliers", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        for _, multiplier in ipairs({ 1, 2, 5, 999 }) do
            local inst = factory({ refill_rate = .333, maximum_use = multiplier })
            local durability = inst.components.finiteuses or inst.components.armor
            durability:SetPercent(0)
            local fuel = Fuel(5)
            for _ = 1, 3 do
                Equal(HasRepairAction(inst, fuel), true)
                Equal(Repair(inst, fuel), true)
            end
            Equal(durability:GetPercent(), 1)
            Equal(HasRepairAction(inst, fuel), false)
            Equal(Repair(inst, fuel), false)
            Equal(fuel.count, 2)
        end
    end
end)

Test("Insight hints reject full equipment and invalid fuel and leave other equipment alone", function()
    local callback = InsightCallback(.2)
    for _, factory in ipairs({ Sword, NightArmor }) do
        local inst = factory()
        Equal(InsightDescription(inst, Fuel(), callback), nil)
        local durability = inst.components.finiteuses or inst.components.armor
        durability:SetPercent(.5)
        Equal(InsightDescription(inst, nil, callback), nil)
        Equal(InsightDescription(inst, Fuel(2, "twigs", MATERIALS.WOOD), callback), nil)
        Equal(InsightDescription(inst, Fuel(2, "modded_fuel"), callback), nil)
        inst.components.repairable.checkmaterialfn = function() return false end
        Equal(InsightDescription(inst, Fuel(), callback), nil)
    end
    local inst = Sword()
    inst.prefab = "orangeamulet"
    local original = { description = "unmodified" }
    local descriptions = { original }
    callback(inst.components.repairable, {}, descriptions)
    Equal(descriptions[1], original)
end)

Test("native action availability, single stack consumption and full rejection", function()
    local inst, fuel = Sword(), Fuel(5)
    Equal(HasRepairAction(inst, fuel), false)
    Equal(Repair(inst, fuel), false)
    Equal(fuel.count, 5)
    inst.components.finiteuses:SetPercent(.85)
    Equal(HasRepairAction(inst, fuel), true)
    Equal(Repair(inst, fuel), true)
    Near(inst.components.finiteuses:GetPercent(), 1)
    Equal(fuel.count, 4)
    Equal(fuel.consumed, 1)
    Equal(HasRepairAction(inst, fuel), false)
    Equal(Repair(inst, fuel), false)
    Equal(inst.sounds, 1)
    Equal(inst.components.trader, nil)
end)

Test("direct finiteuses Repair preserves explicit repairvalue argument", function()
    local inst = Sword({ refill_rate = .5 })
    inst.components.finiteuses:SetUses(10)
    inst.components.finiteuses:Repair(15)
    Equal(inst.components.finiteuses:GetUses(), 25)
    Equal(Repair(inst, Fuel()), true)
    Equal(inst.components.finiteuses:GetUses(), 75)
end)

Test("fuel amounts do not replace direct bonus repairs in synchronous callbacks", function()
    local inst = Sword()
    local uses, repairable = inst.components.finiteuses, inst.components.repairable
    uses:SetUses(10)
    local applied = false
    inst:ListenForEvent("percentusedchange", function()
        if not applied then
            applied = true
            uses:Repair(3)
        end
    end)
    local onrepaired = repairable.onrepaired
    repairable.onrepaired = function(...)
        uses:Repair(4)
        return onrepaired(...)
    end
    local fuel = Fuel(2)
    Equal(Repair(inst, fuel), true)
    Equal(uses:GetUses(), 37)
    Equal(fuel.count, 1)
end)

Test("nested fuel repairs restore the outer amount and clean up errors and rejection", function()
    local inst, fuel = Sword(), Fuel(4)
    local uses, repairable = inst.components.finiteuses, inst.components.repairable
    uses:SetUses(1)
    repairable.checkmaterialfn = function()
        repairable.checkmaterialfn = nil
        Equal(Repair(inst, fuel), true)
        return true
    end
    Equal(Repair(inst, fuel), true)
    Equal(uses:GetUses(), 41)
    repairable.checkmaterialfn = function() return false, "denied" end
    local ok, reason = Repair(inst, fuel)
    Equal(ok, false)
    Equal(reason, "denied")
    uses:Repair(2)
    Equal(uses:GetUses(), 43)
    repairable.checkmaterialfn = function() error("repair failed", 0) end
    ok, reason = pcall(Repair, inst, fuel)
    Equal(ok, false)
    Equal(reason, "repair failed")
    uses:Repair(3)
    Equal(uses:GetUses(), 46)
    Equal(fuel.count, 2)
end)

Test("all refill rates and finite durability multipliers", function()
    for _, rate in ipairs({ .1, .2, .25, .333, .5, 1 }) do
        for _, multiplier in ipairs({ 1, 2, 5 }) do
            local inst = Sword({ refill_rate = rate, maximum_use = multiplier })
            Equal(inst.components.finiteuses.total, 100 * multiplier)
            inst.components.finiteuses:SetPercent(.1)
            Equal(Repair(inst, Fuel()), true)
            Near(inst.components.finiteuses:GetPercent(), math.min(1, .1 + EffectiveFraction(rate)))
        end
    end
end)

Test("wrong prefab/material and standalone fuel", function()
    local inst = Sword()
    inst.components.finiteuses:SetPercent(.5)
    for _, fuel in ipairs({ Fuel(2, "twigs", MATERIALS.WOOD), Fuel(2, "modded_fuel") }) do
        Equal(Repair(inst, fuel), false)
        Equal(fuel.count, 2)
    end
    local fuel = Fuel()
    fuel.components.stackable = nil
    Equal(Repair(inst, fuel), true)
    Equal(fuel.removed, true)
end)

Test("zero durability night sword unequips, disables shadowlevel and equippable, and restores repeatedly", function()
    local owner = Player()
    local inst = Sword({ language = true })
    local spare_broken = Sword()
    spare_broken.components.finiteuses:SetUses(0)
    owner.components.inventory:GiveItem(spare_broken)
    Equal(spare_broken.components.equippable, nil)
    Equal(spare_broken:HasTag("broken"), true)
    Equal(spare_broken.components.shadowlevel:GetCurrentLevel(), 0)

    for cycle = 1, 2 do
        Equal(owner.components.inventory:Equip(inst), true)
        Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.HANDS), inst)
        inst.components.finiteuses:Use(1000)
        Equal(inst.removed, nil)
        Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.HANDS), nil)
        Equal(inst.components.equippable, nil)
        Equal(inst.components.weapon.damage, 0)
        Equal(inst.components.shadowlevel:GetCurrentLevel(), 0)
        Equal(inst:HasTag("usesdepleted"), true)
        Equal(inst:HasTag("broken"), true)
        Equal(inst:HasTag("show_broken_ui"), true)
        Equal(inst.components.hauntable.onhaunt(inst), false)
        Equal(owner.messages[#owner.messages], "Night Sword durability exhausted.")
        Equal(owner.components.inventory:Equip(inst), false)

        Equal(Repair(inst, Fuel(), owner), true)
        Equal(inst.components.equippable ~= nil, true)
        Equal(inst.components.equippable.equipslot, EQUIPSLOTS.HANDS)
        Equal(inst.components.equippable.dapperness, -7)
        Equal(inst.components.equippable.is_magic_dapperness, true)
        Equal(inst.components.weapon.damage, 91)
        Equal(inst.components.shadowlevel:GetCurrentLevel(), 2)
        Equal(inst:HasTag("usesdepleted"), false)
        Equal(inst:HasTag("broken"), false)
        Equal(inst.components.hauntable.onhaunt(inst), "launched")
        Equal(inst.equip_events, cycle)
        Equal(inst.unequip_events, cycle)
    end
end)

Test("broken night sword auto-swaps only to working spare, never broken spare", function()
    local owner = Player()
    local broken = Sword()
    broken.components.finiteuses:SetUses(0)
    local fresh = Sword()
    local active = Sword()
    owner.components.inventory:GiveItem(broken)
    owner.components.inventory:GiveItem(fresh)
    owner.components.inventory:Equip(active)
    active.components.finiteuses:Use(1000)
    Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.HANDS), fresh)
    Equal(active.components.equippable, nil)
end)

Test("later onfinished callbacks do not bypass sword breakage or repeat announcements", function()
    local inst, owner = Sword({ language = true }), Player()
    local calls = 0
    inst.components.finiteuses:SetOnFinished(function() calls = calls + 1 end)
    owner.components.inventory:Equip(inst)
    inst.components.finiteuses:SetUses(-1)
    inst.components.finiteuses:SetUses(0)
    Equal(calls, 1)
    Equal(inst.components.equippable, nil)
    Equal(inst.components.weapon.damage, 0)
    Equal(#owner.messages, 1)
    Equal(#owner.events_received, 1)
end)

Test("locked equipment keeps its slot, replica and listener until repair or removal", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        local inst, owner = factory(), Player()
        local inv, eq = owner.components.inventory, inst.components.equippable
        local dapperness = eq.dapperness
        local function custom_dapperness() return -15 end
        eq:SetDappernessFn(custom_dapperness)
        inv:Equip(inst)
        eq:SetPreventUnequipping(true)
        local durability = inst.components.finiteuses or inst.components.armor
        durability:SetPercent(0)
        inst:RunTasks()
        Equal(inv:GetEquippedItem(eq.equipslot), inst)
        Equal(inst.components.equippable, eq)
        Equal(eq:IsEquipped(), true)
        Equal(eq:GetDapperness(owner), 0)
        Equal(inst.replica.equippable.prevent, true)
        Equal(inv:Equip(factory()), false)
        Equal(inst.unequip_events, 0)
        Equal(Repair(inst, Fuel(), owner), true)
        Equal(eq.dapperness, dapperness)
        Equal(eq.dapperfn, custom_dapperness)
        Equal(eq:ShouldPreventUnequipping(), true)
        eq:SetPreventUnequipping(false)
        Equal(inv:Equip(factory()), true)
        Equal(inst.unequip_events, 1)
        eq:SetPreventUnequipping(true)
        durability:SetPercent(0)
        Equal(inst.components.equippable, eq)
        inst:Remove()
        Equal(eq:ShouldPreventUnequipping(), false)
        Equal(#inst.events.onremove, 0)
    end
end)

Test("equipped items without an inventory or inventoryitem stay attached", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        for _, missing in ipairs({ "inventory", "inventoryitem" }) do
            local inst, owner = factory(), Entity()
            local eq = inst.components.equippable
            local dapperness = eq.dapperness
            inst.components.inventoryitem.owner = owner
            if missing == "inventoryitem" then inst.components.inventoryitem = nil end
            eq:Equip(owner)
            local durability = inst.components.finiteuses or inst.components.armor
            durability:SetPercent(0)
            Equal(inst.components.equippable, eq)
            Equal(eq.dapperness, 0)
            Equal(Repair(inst, Fuel()), true)
            Equal(eq.dapperness, dapperness)
        end
    end
end)

Test("unequip callbacks can remove or repair an item during breakage", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        for _, remove in ipairs({ true, false }) do
            local inst, owner = factory(), Player()
            local eq = inst.components.equippable
            owner.components.inventory:Equip(inst)
            local durability = inst.components.finiteuses or inst.components.armor
            eq:SetOnUnequip(function()
                if remove then inst:Remove() else durability:SetPercent(.5) end
            end)
            durability:SetPercent(0)
            Equal(inst.components.equippable, eq)
            Equal(inst:IsValid(), not remove)
            if not remove then
                Equal(inst:HasTag("broken"), false)
                Equal(durability:GetPercent(), .5)
            end
        end
    end
end)

Test("break and repair restore setter properties and pocket callbacks on a new replica", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        local inst, owner = factory(), Player()
        local inv, eq = owner.components.inventory, inst.components.equippable
        local replica = inst.replica.equippable
        local pocketed = 0
        eq.walkspeedmult = 1.25
        eq.restrictedtag = "testtag"
        eq:SetOnPocket(function() pocketed = pocketed + 1 end)
        eq:SetPreventUnequipping(true)
        eq:SetPreventUnequipping(false)
        local durability = inst.components.finiteuses or inst.components.armor
        for cycle = 1, 2 do
            inv:Equip(inst)
            durability:SetPercent(0)
            Equal(pocketed, cycle)
            Equal(inst.replica.equippable, nil)
            Equal(inst.replica.inventoryitem.walkspeedmult, 1)
            Equal(inst.replica.inventoryitem.restrictedtag, nil)
            Equal(Repair(inst, Fuel(), owner), true)
            assert(inst.replica.equippable ~= replica)
            Equal(inst.replica.equippable.slot, eq.equipslot)
            Equal(inst.replica.equippable.prevent, false)
            Equal(inst.replica.inventoryitem.walkspeedmult, 1.25)
            Equal(inst.replica.inventoryitem.restrictedtag, "testtag")
            Equal(#inst.events.onremove, 0)
        end
    end
end)

Test("full inventories can hold broken equipment on cursor or drop it at the owner", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        for _, occupied in ipairs({ false, true }) do
            local inst, owner = factory(), Player()
            local inv, position = owner.components.inventory, { x = 3, y = 0, z = 5 }
            function owner:GetPosition() return position end
            inv:Equip(inst)
            inv.full = true
            local cursor = occupied and Fuel() or nil
            inv.activeitem = cursor
            local durability = inst.components.finiteuses or inst.components.armor
            durability:SetPercent(0)
            Equal(inv.activeitem, cursor or inst)
            Equal(inst.dropped_at, occupied and position or nil)
            Equal(inst.components.equippable, nil)
            Equal(Repair(inst, Fuel(), owner), true)
            assert(inst.components.equippable)
        end
    end
end)

Test("breakage disables and restores late shadow levels including custom level functions", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        local inst = factory()
        inst:RemoveComponent("shadowlevel")
        local shadow = inst:AddComponent("shadowlevel")
        shadow:SetDefaultLevel(5)
        local function custom_level() return 9 end
        shadow:SetLevelFn(custom_level)
        local durability = inst.components.finiteuses or inst.components.armor
        durability:SetPercent(0)
        Equal(shadow:GetCurrentLevel(), 0)
        Equal(Repair(inst, Fuel()), true)
        Equal(shadow.level, 5)
        Equal(shadow.levelfn, custom_level)
        Equal(shadow:GetCurrentLevel(), 9)
    end
end)

Test("repair before the first tick cancels deferred unequip of zero durability saves", function()
    for _, factory in ipairs({ Sword, NightArmor }) do
        local inst, owner = factory({ language = true }), Player()
        local durability = inst.components.finiteuses or inst.components.armor
        durability:OnLoad({ uses = 0, condition = 0 })
        local eq = inst.components.equippable
        owner.components.inventory:Equip(inst)
        Equal(Repair(inst, Fuel(), owner), true)
        inst:RunTasks()
        Equal(owner.components.inventory:GetEquippedItem(eq.equipslot), inst)
        Equal(inst:HasTag("broken"), false)
        Equal(inst.components.shadowlevel:GetCurrentLevel(), 2)
        Equal(#owner.messages, 1)
        Equal(inst.unequip_events, 0)
    end
end)

Test("fractional positive durability remains usable", function()
    local inst = Sword()
    inst.components.finiteuses:SetUses(.5)
    Equal(inst.components.weapon.damage, 91)
    Equal(inst.components.equippable ~= nil, true)
    NativeAttack(inst.components.weapon)
    Equal(inst.components.weapon.damage, 0)
    Equal(inst.components.equippable, nil)
end)

Test("disabled retention uses native removal", function()
    local inst = Sword({ wont_break = false })
    Equal(inst:HasTag("show_broken_ui"), false)
    NativeAttack(inst.components.weapon)
    Equal(inst.components.finiteuses:GetUses(), 99)
    inst.components.finiteuses:Use(99)
    Equal(inst.removed, true)
end)

Test("disabled refill does not add actions or sound networking", function()
    local inst = Sword({ refill_rate = 0 })
    Equal(inst.components.repairable, nil)
    Equal(inst._refill_sound, nil)
    Equal(inst:HasTag("repairshortaction"), false)
    inst.components.finiteuses:Use(100)
    Equal(inst.removed, nil)
    Equal(inst.components.equippable, nil)
end)

Test("infinite durability uses the native combat flag", function()
    local inst = Sword({ maximum_use = 999 })
    for _ = 1, 110 do NativeAttack(inst.components.weapon) end
    Equal(inst.components.finiteuses:GetUses(), 100)
    Equal(inst.components.finiteuses.Use, FiniteUses.Use)
    local normal = Sword()
    NativeAttack(normal.components.weapon)
    Equal(normal.components.finiteuses:GetUses(), 99)
end)

Test("existing finiteuses saves including legacy equipped zero survive load and refill", function()
    for _, uses in ipairs({ 0, 37, 100 }) do
        local inst = Sword({ language = true })
        local owner = Player()
        inst.components.finiteuses:OnLoad({ uses = uses })
        -- Legacy saves may attempt Equip immediately after OnLoad.
        Equal(owner.components.inventory:Equip(inst), true)
        inst:RunTasks()
        Equal(inst.components.finiteuses:GetUses(), uses)
        Equal(#owner.messages, 0)
        Equal(inst.components.weapon.damage, uses == 0 and 0 or 91)
        Equal(inst.components.shadowlevel:GetCurrentLevel(), uses == 0 and 0 or 2)
        if uses == 0 then
            Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.HANDS), nil)
            Equal(inst.components.equippable, nil)
        else
            Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.HANDS), inst)
            Equal(inst.components.equippable ~= nil, true)
        end
        local data = inst.components.finiteuses:OnSave()
        local reloaded = Sword()
        if data then reloaded.components.finiteuses:OnLoad(data) end
        reloaded:RunTasks()
        Equal(reloaded.components.finiteuses:GetUses(), uses)
        if uses < 100 then
            Equal(Repair(reloaded, Fuel()), true)
            Equal(reloaded.components.weapon.damage, 91)
            Equal(reloaded.components.shadowlevel:GetCurrentLevel(), 2)
            Equal(reloaded.components.equippable ~= nil, true)
        end
    end
end)

Test("other finiteuses items and fuel repair values stay vanilla", function()
    local inst = Entity()
    inst:AddComponent("finiteuses")
    inst:AddComponent("repairable")
    inst.components.repairable.repairmaterial = MATERIALS.NIGHTMARE
    inst.components.finiteuses:SetUses(1)
    local fuel = Fuel(3)
    Equal(Repair(inst, fuel), true)
    Equal(inst.components.finiteuses:GetUses(), 51)
    Equal(fuel.components.repairer.finiteusesrepairvalue, 50)
end)

Test("equipped and inventory sound paths plus English speech and nil inventoryitem guard", function()
    local inst = Sword({ language = true })
    local owner = Player()
    owner.components.inventory:Equip(inst)
    inst.components.finiteuses:SetUses(0)
    Equal(owner.messages[#owner.messages], "Night Sword durability exhausted.")
    -- Broken sword is unequipped into inventory, so repair uses inventory sound path.
    Repair(inst, Fuel(), owner)
    Equal(owner.messages[#owner.messages], "Night Sword durability restored: 20%.")
    Equal(inst._refill_sound.count, 1)
    Equal(owner.components.inventory:Equip(inst), true)
    Repair(inst, Fuel(), owner)
    Equal(owner.sounds, 1)
    owner.components.inventory:Unequip(EQUIPSLOTS.HANDS)
    owner.components.inventory:GiveItem(inst)
    dedicated = false
    inst.parent = owner
    local before = client_sounds
    Repair(inst, Fuel(), owner)
    Equal(client_sounds, before + 1)
    dedicated = true

    -- Guard when inventoryitem/equippable are absent.
    local bare = Sword()
    bare.components.finiteuses:SetPercent(.5)
    bare.components.inventoryitem = nil
    bare:RemoveComponent("equippable")
    Equal(Repair(bare, Fuel()), true)
    Equal(bare.sounds, 1)
end)

Test("client initializes action prediction, broken ui tag, and delayed sound listener only", function()
    TheWorld.ismastersim = false
    local inst = Entity()
    Configure(inst, { refill_rate = .2, wont_break = true })
    Equal(next(inst.components), nil)
    Equal(inst:HasTag("repairshortaction"), true)
    Equal(inst:HasTag("show_broken_ui"), true)
    Equal(inst.events["nightsword_refill.playfuelsound"], nil)
    inst:RunTasks()
    local before = client_sounds
    inst:PushEvent("nightsword_refill.playfuelsound")
    Equal(client_sounds, before)
    inst.parent = { replica = { container = { IsOpenedBy = function() return true end } } }
    inst:PushEvent("nightsword_refill.playfuelsound")
    Equal(client_sounds, before + 1)
    TheWorld.ismastersim = true
end)

Test("night armor uses native repair action and one fuel per repair", function()
    local inst, fuel = NightArmor(), Fuel(5)
    local armor = inst.components.armor
    Equal(HasRepairAction(inst, fuel), false)
    Equal(Repair(inst, fuel), false)
    Equal(fuel.count, 5)
    armor:SetPercent(.85)
    Equal(HasRepairAction(inst, fuel), true)
    Equal(Repair(inst, fuel), true)
    Near(armor:GetPercent(), 1)
    Equal(fuel.count, 4)
    Equal(fuel.consumed, 1)
    Equal(HasRepairAction(inst, fuel), false)
    Equal(Repair(inst, fuel), false)
    Equal(inst.sounds, 1)
    Equal(inst.components.finiteuses, nil)
end)

Test("night armor refill rates and durability multipliers", function()
    for _, rate in ipairs({ .1, .2, .25, .333, .5, 1 }) do
        for _, multiplier in ipairs({ 1, 2, 5 }) do
            local inst = NightArmor({ refill_rate = rate, maximum_use = multiplier })
            local armor = inst.components.armor
            Equal(armor.maxcondition, 525 * multiplier)
            armor:SetPercent(.1)
            Equal(Repair(inst, Fuel()), true)
            Near(armor:GetPercent(), math.min(1, .1 + EffectiveFraction(rate)))
        end
    end
end)

Test("night armor rejects wrong material and wrong prefab", function()
    local inst = NightArmor()
    inst.components.armor:SetPercent(.5)
    for _, fuel in ipairs({ Fuel(2, "twigs", MATERIALS.WOOD), Fuel(2, "modded_fuel") }) do
        Equal(Repair(inst, fuel), false)
        Equal(fuel.count, 2)
    end
    local fuel = Fuel()
    fuel.components.stackable = nil
    Equal(Repair(inst, fuel), true)
    Equal(fuel.removed, true)
end)

Test("exhausted night armor unequips, prevents armorbroke spam with helmet, and restores all attributes", function()
    local owner = Player()
    local helmet = Helmet()
    local spare_broken = NightArmor()
    spare_broken.components.armor:TakeDamage(1000)
    owner.components.inventory:GiveItem(spare_broken)
    owner.components.inventory:Equip(helmet)

    local inst = NightArmor({ language = true })
    local armor = inst.components.armor
    for cycle = 1, 2 do
        Equal(owner.components.inventory:Equip(inst), true)
        Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY), inst)
        local leftover = owner.components.inventory:ApplyDamage(1200)
        Near(leftover, 60)
        Equal(inst.removed, nil)
        Equal(armor.condition, 0)
        Equal(armor.absorb_percent, 0)
        Equal(armor:GetAbsorption(), nil)
        Equal(armor.ontakedamage, nil)
        Equal(inst.components.equippable, nil)
        Equal(inst.components.shadowlevel:GetCurrentLevel(), 0)
        Equal(inst:HasTag("broken"), true)
        Equal(inst:HasTag("show_broken_ui"), true)
        Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY), nil)
        Equal(owner.messages[#owner.messages], "Night Armor durability exhausted.")
        Equal(#owner.events_received, cycle)

        -- Subsequent hits while wearing helmet (and even forced slot or direct TakeDamage)
        -- must never re-trigger armorbroke, ontakedamage, or auto-swap broken armor.
        local drain_before = inst.sanity_drain
        owner.components.inventory.equipslots[EQUIPSLOTS.BODY] = inst
        local leftover2 = owner.components.inventory:ApplyDamage(100)
        Near(leftover2, 20)
        armor:TakeDamage(50)
        armor:SetCondition(0)
        Equal(#owner.events_received, cycle)
        Equal(inst.sanity_drain, drain_before)
        Equal(owner.messages[#owner.messages], "Night Armor durability exhausted.")
        owner.components.inventory.equipslots[EQUIPSLOTS.BODY] = nil

        Equal(HasRepairAction(inst, Fuel()), true)
        Equal(Repair(inst, Fuel(), owner), true)
        Near(armor:GetPercent(), .2)
        Equal(armor:GetAbsorption(), .95)
        Equal(armor.ontakedamage ~= nil, true)
        Equal(inst.components.equippable ~= nil, true)
        Equal(inst.components.equippable.equipslot, EQUIPSLOTS.BODY)
        Equal(inst.components.equippable.dapperness, -3)
        Equal(inst.components.equippable.is_magic_dapperness, true)
        Equal(inst.components.shadowlevel:GetCurrentLevel(), 2)
        Equal(inst:HasTag("broken"), false)
        Equal(inst.equip_events, cycle)
        Equal(inst.unequip_events, cycle)
    end
end)

Test("broken night armor auto-swaps only to working spare, never broken spare", function()
    local owner = Player()
    local broken = NightArmor()
    broken.components.armor:TakeDamage(1000)
    local fresh = NightArmor()
    local active = NightArmor()
    owner.components.inventory:GiveItem(broken)
    owner.components.inventory:GiveItem(fresh)
    owner.components.inventory:Equip(active)
    owner.components.inventory:ApplyDamage(1000)
    Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY), fresh)
    Equal(active.components.equippable, nil)
end)

Test("night armor retention and refill can be disabled", function()
    local disposable = NightArmor({ wont_break = false })
    Equal(disposable:HasTag("show_broken_ui"), false)
    disposable.components.armor:TakeDamage(1000)
    Equal(disposable.removed, true)
    local no_refill = NightArmor({ refill_rate = 0 })
    no_refill.components.armor:SetPercent(.5)
    Equal(no_refill.components.repairable, nil)
    Equal(no_refill._refill_sound, nil)
    Equal(HasRepairAction(no_refill, Fuel()), false)
end)

Test("armor breaking in the inventory does not announce exhaustion", function()
    local inst, owner = NightArmor({ language = true }), Player()
    owner.components.inventory:GiveItem(inst)
    inst.components.armor:SetPercent(0)
    Equal(#owner.messages, 0)
end)

Test("infinite armor chains damage hooks and respects inventory absorption and loss modifiers", function()
    for _, retain in ipairs({ true, false }) do
        local calls, damaged, fail = 0, 0, false
        local inst = NightArmor({ maximum_use = 999, wont_break = retain }, function(item, options)
            local armor = item.components.armor
            local take_damage = armor.TakeDamage
            armor.TakeDamage = function(self, ...)
                calls = calls + 1
                if fail then error("modded damage", 0) end
                take_damage(self, ...)
                self:SetCondition(self.condition - 1)
                return "hook", 2
            end
            ConfigureArmor(item, options)
        end)
        local armor, owner = inst.components.armor, Player()
        armor.conditionlossmultipliers:SetModifier("test", .5)
        owner.components.inventory:Equip(inst)
        inst:ListenForEvent("armordamaged", function(_, amount) damaged = damaged + amount end)
        Near(owner.components.inventory:ApplyDamage(200), 10)
        Equal(calls, 1)
        Near(damaged, 95)
        Near(inst.sanity_drain, 9.5)
        Equal(armor.condition, 525)
        local result, count = armor:TakeDamage(10)
        Equal(result, "hook")
        Equal(count, 2)
        Equal(armor.condition, 525)
        fail = true
        local ok, err = pcall(armor.TakeDamage, armor, 10)
        Equal(ok, false)
        Equal(err, "modded damage")
        armor:SetCondition(100)
        Equal(armor.condition, 100)
    end
end)

Test("infinite night armor preserves durability and on-hit sanity drain", function()
    local inst = NightArmor({ maximum_use = 999 })
    local armor = inst.components.armor
    local damaged_events = {}
    inst:ListenForEvent("armordamaged", function(_, amount) table.insert(damaged_events, amount) end)
    armor:TakeDamage(200)
    Equal(armor.condition, 525)
    Near(inst.sanity_drain, 20)
    Equal(#damaged_events, 1)
    Equal(damaged_events[1], 200)
    -- Damaged legacy armor can still be repaired under infinite durability.
    armor:SetPercent(.5)
    Equal(Repair(inst, Fuel()), true)
    Near(armor:GetPercent(), .7)
end)

Test("existing night armor saves including legacy equipped zero survive load and refill", function()
    for _, condition in ipairs({ 0, 123, 525 }) do
        local inst = NightArmor({ language = true })
        local owner = Player()
        inst.components.armor:OnLoad({ condition = condition })
        Equal(owner.components.inventory:Equip(inst), true)
        inst:RunTasks()
        Equal(inst.components.armor.condition, condition)
        Equal(#owner.messages, 0)
        if condition == 0 then
            Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY), nil)
            Equal(inst.components.equippable, nil)
            Equal(inst.components.armor.ontakedamage, nil)
            Equal(inst.components.shadowlevel:GetCurrentLevel(), 0)
        else
            Equal(owner.components.inventory:GetEquippedItem(EQUIPSLOTS.BODY), inst)
            Equal(inst.components.equippable ~= nil, true)
        end
        local data = inst.components.armor:OnSave()
        local reloaded = NightArmor()
        if data then reloaded.components.armor:OnLoad(data) end
        reloaded:RunTasks()
        Equal(reloaded.components.armor.condition, condition)
        if condition < 525 then
            Equal(Repair(reloaded, Fuel()), true)
            Equal(reloaded.components.armor:GetAbsorption(), .95)
            Equal(reloaded.components.armor.ontakedamage ~= nil, true)
            Equal(reloaded.components.equippable ~= nil, true)
            Equal(reloaded.components.shadowlevel:GetCurrentLevel(), 2)
        end
    end
end)

Test("night armor equipped and inventory sounds plus English speech and nil guard", function()
    local inst = NightArmor({ language = true })
    local owner = Player()
    owner.components.inventory:Equip(inst)
    inst.components.armor:SetPercent(.5)
    Equal(Repair(inst, Fuel(), owner), true)
    Equal(owner.messages[#owner.messages], "Night Armor durability restored: 20%.")
    Equal(owner.sounds, 1)
    owner.components.inventory:Unequip(EQUIPSLOTS.BODY)
    owner.components.inventory:GiveItem(inst)
    Equal(Repair(inst, Fuel(), owner), true)
    Equal(inst._refill_sound.count, 1)
    dedicated = false
    inst.parent = owner
    local before = client_sounds
    Equal(Repair(inst, Fuel(), owner), true)
    Equal(client_sounds, before + 1)
    Equal(owner.messages[#owner.messages], "Night Armor fully repaired.")
    dedicated = true

    local bare = NightArmor()
    bare.components.armor:SetPercent(.5)
    bare.components.inventoryitem = nil
    bare:RemoveComponent("equippable")
    Equal(Repair(bare, Fuel()), true)
    Equal(bare.sounds, 1)
end)

Test("night armor client initializes only action, broken ui tag, and sound networking", function()
    TheWorld.ismastersim = false
    local inst = Entity()
    ConfigureArmor(inst, { refill_rate = .2, wont_break = true })
    Equal(next(inst.components), nil)
    Equal(inst:HasTag("repairshortaction"), true)
    Equal(inst:HasTag("show_broken_ui"), true)
    inst:RunTasks()
    local before = client_sounds
    inst.parent = { replica = { container = { IsOpenedBy = function() return true end } } }
    inst:PushEvent("nightarmor_refill.playfuelsound")
    Equal(client_sounds, before + 1)
    TheWorld.ismastersim = true
end)

print(string.format("%d tests passed (native DST components/actions, %s)", passed, _VERSION))
