local FUEL_SOUND = "dontstarve/common/nightmareAddFuel"
local FUEL_EVENT = "nightsword_refill.playfuelsound"
local FULL_EPSILON = 1e-6

local function RefillFraction(rate)
    return rate == 0.333 and (1 / 3) or rate
end

local function CalcRepairAmount(maximum, current, rate)
    local remaining = maximum - current
    if remaining <= 0 then
        return 0
    end
    local amount = maximum * RefillFraction(rate)
    if amount >= remaining - maximum * FULL_EPSILON then
        return remaining
    end
    return amount
end

-- Match orangeamulet: inventory sounds are heard by players viewing the container.
local function PlayClientFuelSound(inst)
    local parent = inst.entity:GetParent()
    local container = parent ~= nil and (parent.replica.inventory or parent.replica.container) or nil
    if container ~= nil and container:IsOpenedBy(ThePlayer) then
        TheFocalPoint.SoundEmitter:PlaySound(FUEL_SOUND)
    end
end

local function PlayFuelSound(inst)
    local inventoryitem = inst.components.inventoryitem
    local owner = inventoryitem ~= nil and inventoryitem.owner or nil
    local equippable = inst.components.equippable
    if owner == nil then
        if inst.SoundEmitter ~= nil then
            inst.SoundEmitter:PlaySound(FUEL_SOUND)
        end
    elseif equippable ~= nil and equippable:IsEquipped() and owner.SoundEmitter ~= nil then
        owner.SoundEmitter:PlaySound(FUEL_SOUND)
    else
        inst._refill_sound:push()
        if not TheNet:IsDedicated() then
            PlayClientFuelSound(inst)
        end
    end
end

local function Say(doer, language, en, zh)
    if type(language) == "boolean" and doer ~= nil and doer.components.talker ~= nil then
        doer.components.talker:Say(language and en or zh)
    end
end

local function UnequipToInventory(inst)
    local equippable = inst.components.equippable
    local inventoryitem = inst.components.inventoryitem
    if equippable ~= nil and equippable:IsEquipped() and inventoryitem ~= nil then
        local owner = inventoryitem.owner
        if owner ~= nil and owner.components.inventory ~= nil then
            local item = owner.components.inventory:Unequip(equippable.equipslot)
            if item ~= nil then
                owner.components.inventory:GiveItem(item, nil, owner:GetPosition())
            end
        end
    end
end

local function SaveEquippable(equippable)
    local saved = {}
    for k, v in pairs(equippable) do
        if k ~= "inst" and k ~= "_" and k ~= "isequipped" then
            saved[k] = v
        end
    end
    local props = rawget(equippable, "_")
    if type(props) == "table" then
        for k, entry in pairs(props) do
            saved[k] = entry[1]
        end
    end
    return saved
end

local function RestoreEquippable(inst, saved)
    if saved == nil or inst.components.equippable ~= nil then
        return
    end
    local equippable = inst:AddComponent("equippable")
    for k, v in pairs(saved) do
        if k ~= "preventunequipping" then
            equippable[k] = v
        end
    end
    if saved.preventunequipping then
        equippable:SetPreventUnequipping(true)
    end
end

local function ConfigureRetention(inst, finiteuses, options)
    local shadowlevel = inst.components.shadowlevel
    local saved_attributes
    local loading = false

    local function UpdateDurability()
        local weapon = inst.components.weapon
        if finiteuses:GetUses() <= 0 then
            if saved_attributes == nil then
                saved_attributes = {
                    damage = weapon ~= nil and weapon.damage or nil,
                    shadowlevel = shadowlevel ~= nil and shadowlevel.level or nil,
                }
                if weapon ~= nil then
                    weapon:SetDamage(0)
                end
                if shadowlevel ~= nil then
                    shadowlevel:SetDefaultLevel(0)
                end
                inst:AddTag("broken")
            end
            if not loading and inst.components.equippable ~= nil then
                UnequipToInventory(inst)
                if inst.components.equippable ~= nil then
                    saved_attributes.equippable = SaveEquippable(inst.components.equippable)
                    inst:RemoveComponent("equippable")
                end
            end
        elseif saved_attributes ~= nil then
            if weapon ~= nil and saved_attributes.damage ~= nil then
                weapon:SetDamage(saved_attributes.damage)
            end
            if shadowlevel ~= nil and saved_attributes.shadowlevel ~= nil then
                shadowlevel:SetDefaultLevel(saved_attributes.shadowlevel)
            end
            if saved_attributes.equippable ~= nil then
                RestoreEquippable(inst, saved_attributes.equippable)
            end
            inst:RemoveTag("broken")
            saved_attributes = nil
        end
    end

    finiteuses:SetOnFinished(function()
        if loading then
            UpdateDurability()
            return
        end
        local equippable = inst.components.equippable
        local inventoryitem = inst.components.inventoryitem
        local equipped_owner = equippable ~= nil and equippable:IsEquipped()
            and inventoryitem ~= nil and inventoryitem.owner or nil
        UpdateDurability()
        if equipped_owner ~= nil then
            Say(equipped_owner, options.language, "Night Sword durability exhausted.", "暗夜剑耐久度耗尽。")
            if not equipped_owner:HasTag("busy") then
                equipped_owner:PushEvent("toolbroke", { tool = inst })
            end
        end
    end)

    local onload = finiteuses.OnLoad
    finiteuses.OnLoad = function(self, data, ...)
        loading = true
        local ok, err = pcall(onload, self, data, ...)
        loading = false
        if not ok then
            error(err, 0)
        end
    end

    inst:ListenForEvent("percentusedchange", function()
        -- Breaking while equipped goes through SetOnFinished so it can read
        -- equipped state before UnequipToInventory removes equippable.
        if finiteuses:GetUses() > 0 or loading then
            UpdateDurability()
        end
    end)
    -- Run after Inventory:OnLoad finishes so legacy equipped zero-use saves unequip cleanly.
    inst:DoTaskInTime(0, UpdateDurability)

    local hauntable = inst.components.hauntable
    if hauntable ~= nil and hauntable.onhaunt ~= nil then
        local onhaunt = hauntable.onhaunt
        hauntable:SetOnHauntFn(function(item, haunter)
            if item.components.finiteuses:GetUses() <= 0 then
                return false
            end
            return onhaunt(item, haunter)
        end)
    end
end

local function ConfigureRepair(inst, finiteuses, options)
    if inst.components.repairable == nil then
        inst:AddComponent("repairable")
    end
    local repairable = inst.components.repairable
    repairable.repairmaterial = MATERIALS.NIGHTMARE
    repairable.noannounce = true
    repairable.testvalidrepairfn = function(_, item)
        return item ~= nil and item.prefab == "nightmarefuel"
    end
    repairable:SetFiniteUsesRepairable(finiteuses:GetUses() < finiteuses.total)

    -- Native Repair handles validation, clamping, stack consumption and callbacks.
    -- Replace the repair amount only during nightmare fuel repairable:Repair calls
    -- so direct finiteuses:Repair(val) calls preserve their explicit argument.
    local repairing_with_fuel = false
    local repair_uses = finiteuses.Repair
    finiteuses.Repair = function(self, repairvalue)
        if repairing_with_fuel then
            repairvalue = CalcRepairAmount(self.total, self:GetUses(), options.refill_rate)
        end
        return repair_uses(self, repairvalue)
    end

    local repair_component = repairable.Repair
    repairable.Repair = function(self, doer, repair_item, ...)
        repairing_with_fuel = repair_item ~= nil and repair_item.prefab == "nightmarefuel"
        local ok, result, reason = pcall(repair_component, self, doer, repair_item, ...)
        repairing_with_fuel = false
        if not ok then
            error(result, 0)
        end
        return result, reason
    end

    repairable.onrepaired = function(item, doer)
        PlayFuelSound(item)
        if finiteuses:GetPercent() >= 1 then
            Say(doer, options.language, "Night Sword fully repaired.", "暗夜剑完全修复。")
        else
            local percent = string.format("%g", options.refill_rate * 100)
            Say(doer, options.language,
                "Night Sword durability restored: "..percent.."%.",
                "暗夜剑耐久度恢复："..percent.."%。")
        end
    end
end

return function(inst, options)
    if options.wont_break then
        inst:AddTag("show_broken_ui")
    end
    if options.refill_rate > 0 then
        -- Both peers need the short-action tag and matching sound net variable.
        inst:AddTag("repairshortaction")
        if inst.SoundEmitter == nil then
            inst.entity:AddSoundEmitter()
        end
        inst._refill_sound = net_event(inst.GUID, FUEL_EVENT)
        if not TheWorld.ismastersim then
            inst:DoTaskInTime(0, inst.ListenForEvent, FUEL_EVENT, PlayClientFuelSound)
        end
    end

    if not TheWorld.ismastersim then
        return
    end

    local finiteuses = inst.components.finiteuses
    if finiteuses == nil then
        return
    end

    if options.maximum_use == 999 then
        finiteuses:SetIgnoreCombatDurabilityLoss(true)
    elseif options.maximum_use ~= 1 then
        local percent = finiteuses:GetPercent()
        finiteuses:SetMaxUses(finiteuses.total * options.maximum_use)
        finiteuses:SetPercent(percent)
    end

    if options.wont_break then
        ConfigureRetention(inst, finiteuses, options)
    end
    if options.refill_rate > 0 then
        ConfigureRepair(inst, finiteuses, options)
    end
end
