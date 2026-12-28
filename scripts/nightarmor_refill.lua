local FUEL_SOUND = "dontstarve/common/nightmareAddFuel"
local FUEL_EVENT = "nightarmor_refill.playfuelsound"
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

local function ConfigureRetention(inst, armor, options)
    armor:SetKeepOnFinished(true)
    local shadowlevel = inst.components.shadowlevel
    local saved_attributes
    local loading = false

    local canresist = armor.CanResist
    armor.CanResist = function(self, ...)
        if self.condition <= 0 then
            return false
        end
        return canresist(self, ...)
    end

    local takedamage = armor.TakeDamage
    armor.TakeDamage = function(self, ...)
        if self.condition <= 0 then
            return
        end
        return takedamage(self, ...)
    end

    local function UpdateDurability()
        if armor.condition <= 0 then
            if saved_attributes == nil then
                saved_attributes = {
                    absorption = armor.absorb_percent,
                    ontakedamage = armor.ontakedamage,
                    shadowlevel = shadowlevel ~= nil and shadowlevel.level or nil,
                }
                armor:SetAbsorption(0)
                armor.ontakedamage = nil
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
            armor:SetAbsorption(saved_attributes.absorption)
            armor.ontakedamage = saved_attributes.ontakedamage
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

    local setcondition = armor.SetCondition
    armor.SetCondition = function(self, amount, ...)
        local was_positive = self.condition > 0
        if not was_positive and amount <= 0 then
            return
        end
        local equippable = inst.components.equippable
        local inventoryitem = inst.components.inventoryitem
        local equipped_owner = equippable ~= nil and equippable:IsEquipped()
            and inventoryitem ~= nil and inventoryitem.owner or nil
        setcondition(self, amount, ...)
        if not loading and was_positive and self.condition <= 0 and equipped_owner ~= nil then
            Say(equipped_owner, options.language, "Night Armor durability exhausted.", "暗夜甲耐久度耗尽。")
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
        armor:Repair(CalcRepairAmount(armor.maxcondition, armor.condition, options.refill_rate))
        PlayFuelSound(item)
        if not armor:IsDamaged() then
            Say(doer, options.language, "Night Armor fully repaired.", "暗夜甲完全修复。")
        else
            local percent = string.format("%g", options.refill_rate * 100)
            Say(doer, options.language,
                "Night Armor durability restored: "..percent.."%.",
                "暗夜甲耐久度恢复："..percent.."%。")
        end
    end
end

return function(inst, options)
    if options.wont_break then
        inst:AddTag("show_broken_ui")
    end
    if options.refill_rate > 0 then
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

    local armor = inst.components.armor
    if armor == nil then
        return
    end

    if options.maximum_use == 999 then
        -- Preserve sanity drain on hit while preventing combat durability loss.
        armor.TakeDamage = function(self, damage_amount)
            if self.condition <= 0 then
                return
            end
            damage_amount = damage_amount * self.conditionlossmultipliers:Get()
            if self.ontakedamage ~= nil then
                self.ontakedamage(self.inst, damage_amount)
            end
            self.inst:PushEvent("armordamaged", damage_amount)
        end
    elseif options.maximum_use ~= 1 then
        local percent = armor:GetPercent()
        armor.maxcondition = armor.maxcondition * options.maximum_use
        armor:SetPercent(percent)
    end

    if options.wont_break then
        ConfigureRetention(inst, armor, options)
    end
    if options.refill_rate > 0 then
        ConfigureRepair(inst, armor, options)
    end
end
