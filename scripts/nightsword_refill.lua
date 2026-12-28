local Refill = require("nightsword_refill_common")

local function ConfigureRetention(inst, finiteuses, options)
    -- Disable the prefab's removal callback. The event still runs if a later mod
    -- installs its own onfinished handler, and before the equipment slot changes.
    finiteuses:SetOnFinished(nil)
    local saved_attributes
    local loading = false

    local function UpdateDurability()
        local weapon = inst.components.weapon
        if finiteuses:GetUses() <= 0 then
            local owner
            if saved_attributes == nil then
                if not loading then
                    owner = Refill.EquippedOwner(inst)
                end
                saved_attributes = { damage = weapon ~= nil and weapon.damage or nil }
                if weapon ~= nil then
                    weapon:SetDamage(0)
                end
                inst:AddTag("broken")
            end
            Refill.DisableEquipment(inst, saved_attributes, loading)
            if owner ~= nil and inst:IsValid() and saved_attributes ~= nil then
                Refill.Say(owner, options.language, "Night Sword durability exhausted.", "暗夜剑耐久度耗尽。")
                if inst.components.equippable == nil and not owner:HasTag("busy") then
                    owner:PushEvent("toolbroke", { tool = inst })
                end
            end
        elseif saved_attributes ~= nil then
            if weapon ~= nil and saved_attributes.damage ~= nil then
                weapon:SetDamage(saved_attributes.damage)
            end
            Refill.RestoreEquipment(inst, saved_attributes)
            inst:RemoveTag("broken")
            saved_attributes = nil
        end
    end

    local onload = finiteuses.OnLoad
    finiteuses.OnLoad = function(self, data, ...)
        loading = true
        local ok, err = pcall(onload, self, data, ...)
        loading = false
        if not ok then
            error(err, 0)
        end
    end

    inst:ListenForEvent("percentusedchange", UpdateDurability)
    -- Run after Inventory:OnLoad finishes so legacy equipped zero-use saves unequip cleanly.
    inst:DoTaskInTime(0, UpdateDurability)

    local hauntable = inst.components.hauntable
    if hauntable ~= nil and hauntable.onhaunt ~= nil then
        local onhaunt = hauntable.onhaunt
        hauntable:SetOnHauntFn(function(item, haunter)
            if finiteuses:GetUses() <= 0 then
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
    finiteuses.Repair = function(self, repairvalue, ...)
        if repairing_with_fuel then
            -- Consume once, before synchronous percentusedchange and onrepaired bonuses.
            repairing_with_fuel = false
            repairvalue = Refill.CalcRepairAmount(self.total, self:GetUses(), options.refill_rate)
        end
        return repair_uses(self, repairvalue, ...)
    end

    local repair_component = repairable.Repair
    repairable.Repair = function(self, doer, repair_item, ...)
        local previous = repairing_with_fuel
        repairing_with_fuel = repair_item ~= nil and repair_item.prefab == "nightmarefuel"
        local ok, result, reason = pcall(repair_component, self, doer, repair_item, ...)
        repairing_with_fuel = previous
        if not ok then
            error(result, 0)
        end
        return result, reason
    end

    repairable.onrepaired = function(item, doer)
        Refill.PlayFuelSound(item)
        if finiteuses:GetPercent() >= 1 then
            Refill.Say(doer, options.language, "Night Sword fully repaired.", "暗夜剑完全修复。")
        else
            local percent = string.format("%g", options.refill_rate * 100)
            Refill.Say(doer, options.language,
                "Night Sword durability restored: "..percent.."%.",
                "暗夜剑耐久度恢复："..percent.."%。")
        end
    end
end

return function(inst, options)
    Refill.Setup(inst, options, "nightsword_refill.playfuelsound")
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
