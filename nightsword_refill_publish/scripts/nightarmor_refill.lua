local Refill = require("nightsword_refill_common")

local function ConfigureDurability(inst, armor, options)
    local loading = false
    local infinite = options.maximum_use == 999
    local ignore_loss = false
    local function FinishDamage(previous, ok, ...)
        ignore_loss = previous
        if not ok then
            error((...), 0)
        end
        return ...
    end

    local takedamage = armor.TakeDamage
    armor.TakeDamage = function(self, ...)
        if self.condition <= 0 then
            return
        end
        if not infinite then
            return takedamage(self, ...)
        end
        -- Keep native modifiers, sanity drain, events and any earlier TakeDamage hooks.
        local previous = ignore_loss
        ignore_loss = true
        return FinishDamage(previous, pcall(takedamage, self, ...))
    end

    local setcondition = armor.SetCondition
    armor.SetCondition = function(self, amount, ...)
        if ignore_loss and amount <= self.condition then
            return
        end
        if not options.wont_break then
            return setcondition(self, amount, ...)
        end
        if self.condition <= 0 and amount <= 0 then
            return
        end
        -- The native armorbroke event may equip a spare before SetCondition returns.
        local owner = not loading and self.condition > 0 and amount <= 0 and Refill.EquippedOwner(inst) or nil
        setcondition(self, amount, ...)
        if owner ~= nil and inst:IsValid() and self.condition <= 0 then
            Refill.Say(owner, options.language, "Night Armor durability exhausted.", "暗夜甲耐久度耗尽。")
        end
    end

    if not options.wont_break then
        return
    end
    armor:SetKeepOnFinished(true)
    local saved_attributes

    local canresist = armor.CanResist
    armor.CanResist = function(self, ...)
        if self.condition <= 0 then
            return false
        end
        return canresist(self, ...)
    end

    local function UpdateDurability()
        if armor.condition <= 0 then
            if saved_attributes == nil then
                saved_attributes = {
                    absorption = armor.absorb_percent,
                    ontakedamage = armor.ontakedamage,
                }
                armor:SetAbsorption(0)
                armor.ontakedamage = nil
                inst:AddTag("broken")
            end
            Refill.DisableEquipment(inst, saved_attributes, loading)
        elseif saved_attributes ~= nil then
            armor:SetAbsorption(saved_attributes.absorption)
            armor.ontakedamage = saved_attributes.ontakedamage
            Refill.RestoreEquipment(inst, saved_attributes)
            inst:RemoveTag("broken")
            saved_attributes = nil
        end
    end

    local onload = armor.OnLoad
    armor.OnLoad = function(self, data, ...)
        loading = true
        local ok, err = pcall(onload, self, data, ...)
        loading = false
        if not ok then
            error(err, 0)
        end
    end

    inst:ListenForEvent("percentusedchange", UpdateDurability)
    -- Run after Inventory:OnLoad finishes so legacy equipped zero-condition saves unequip cleanly.
    inst:DoTaskInTime(0, UpdateDurability)
end

local function ConfigureRepair(inst, armor, options)
    if inst.components.repairable == nil then
        inst:AddComponent("repairable")
    end
    local repairable = inst.components.repairable
    repairable.repairmaterial = MATERIALS.NIGHTMARE
    repairable.noannounce = true
    repairable.justrunonrepaired = true
    repairable.testvalidrepairfn = function(_, item)
        return item ~= nil and item.prefab == "nightmarefuel" and armor:IsDamaged()
    end

    local function UpdateRepairAction()
        -- Nightmare fuel advertises a finiteuses repair. This tag makes the
        -- native right-click action available only while this armor is damaged.
        repairable:SetFiniteUsesRepairable(armor:IsDamaged())
    end
    inst:ListenForEvent("percentusedchange", UpdateRepairAction)
    UpdateRepairAction()

    -- Native Repair checks material and consumes one fuel before this callback.
    repairable.onrepaired = function(item, doer)
        armor:Repair(Refill.CalcRepairAmount(armor.maxcondition, armor.condition, options.refill_rate))
        Refill.PlayFuelSound(item)
        if not armor:IsDamaged() then
            Refill.Say(doer, options.language, "Night Armor fully repaired.", "暗夜甲完全修复。")
        else
            local percent = string.format("%g", options.refill_rate * 100)
            Refill.Say(doer, options.language,
                "Night Armor durability restored: "..percent.."%.",
                "暗夜甲耐久度恢复："..percent.."%。")
        end
    end
end

return function(inst, options)
    Refill.Setup(inst, options, "nightarmor_refill.playfuelsound")
    if not TheWorld.ismastersim then
        return
    end

    local armor = inst.components.armor
    if armor == nil then
        return
    end

    if options.maximum_use ~= 999 and options.maximum_use ~= 1 then
        local percent = armor:GetPercent()
        armor.maxcondition = armor.maxcondition * options.maximum_use
        armor:SetPercent(percent)
    end

    if options.wont_break or options.maximum_use == 999 then
        ConfigureDurability(inst, armor, options)
    end
    if options.refill_rate > 0 then
        ConfigureRepair(inst, armor, options)
    end
end
