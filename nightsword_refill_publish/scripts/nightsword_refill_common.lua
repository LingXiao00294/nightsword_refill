local Refill = {}
local FUEL_SOUND = "dontstarve/common/nightmareAddFuel"
local FULL_EPSILON = 1e-6

local function RefillFraction(rate)
    return rate == 0.333 and (1 / 3) or rate
end

function Refill.CalcRepairAmount(maximum, current, rate)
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

function Refill.PlayFuelSound(inst)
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

function Refill.Say(doer, language, en, zh)
    if type(language) == "boolean" and doer ~= nil and doer.components.talker ~= nil then
        doer.components.talker:Say(language and en or zh)
    end
end

function Refill.Setup(inst, options, sound_event)
    if options.wont_break then
        inst:AddTag("show_broken_ui")
    end
    if options.refill_rate > 0 then
        -- Both peers need the short-action tag and matching sound net variable.
        inst:AddTag("repairshortaction")
        if inst.SoundEmitter == nil then
            inst.entity:AddSoundEmitter()
        end
        inst._refill_sound = net_event(inst.GUID, sound_event)
        if not TheWorld.ismastersim then
            inst:DoTaskInTime(0, inst.ListenForEvent, sound_event, PlayClientFuelSound)
        end
    end
end

function Refill.EquippedOwner(inst)
    local equippable = inst.components.equippable
    local inventoryitem = inst.components.inventoryitem
    return equippable ~= nil and equippable:IsEquipped() and inventoryitem ~= nil and inventoryitem.owner or nil
end

local function UnequipToInventory(inst)
    local owner = Refill.EquippedOwner(inst)
    local inventory = owner ~= nil and owner.components.inventory or nil
    if inventory ~= nil then
        local slot = inst.components.equippable.equipslot
        if inventory:GetEquippedItem(slot) == inst then
            local item = inventory:Unequip(slot)
            if item == inst and inst:IsValid() and inventory:GetEquippedItem(slot) ~= inst then
                inventory:GiveItem(item, nil, owner:GetPosition())
            end
        end
    end
end

local function SaveEquippable(equippable)
    local saved = {}
    for k, v in pairs(equippable) do
        if k ~= "inst" and k ~= "_" and k ~= "isequipped" and k ~= "_onremovelistener" then
            saved[k] = v
        end
    end
    -- DST stores properties with replica setters separately from ordinary fields.
    local props = rawget(equippable, "_")
    if type(props) == "table" then
        for k, entry in pairs(props) do
            saved[k] = entry[1]
        end
    end
    return saved
end

function Refill.DisableEquipment(inst, saved, loading)
    local shadow = inst.components.shadowlevel
    if shadow ~= nil and shadow ~= saved.shadow then
        saved.shadow, saved.level, saved.levelfn = shadow, shadow.level, shadow.levelfn
        shadow:SetLevelFn(nil)
        shadow:SetDefaultLevel(0)
    end

    -- Inventory:OnLoad still needs the component to equip legacy zero-durability saves.
    if loading or saved.locked ~= nil or inst.components.equippable == nil then
        return
    end
    UnequipToInventory(inst)
    -- Unequip and GiveItem both run synchronous callbacks that can remove or repair the item.
    if not inst:IsValid() or not inst:HasTag("broken") then
        return
    end
    local eq = inst.components.equippable
    if eq == nil then
        return
    end
    if eq:IsEquipped() or eq:ShouldPreventUnequipping() then
        -- A locked slot or display owner still needs a live component and its callbacks.
        saved.locked, saved.dapperness, saved.dapperfn = eq, eq.dapperness, eq.dapperfn
        eq.dapperness = 0
        eq:SetDappernessFn(nil)
    else
        saved.equippable = SaveEquippable(eq)
        inst:RemoveComponent("equippable")
    end
end

function Refill.RestoreEquipment(inst, saved)
    local shadow = inst.components.shadowlevel
    if shadow ~= nil and shadow == saved.shadow then
        shadow:SetDefaultLevel(saved.level)
        shadow:SetLevelFn(saved.levelfn)
    end
    if saved.locked ~= nil and saved.locked == inst.components.equippable then
        saved.locked.dapperness = saved.dapperness
        saved.locked:SetDappernessFn(saved.dapperfn)
    elseif saved.equippable ~= nil and inst.components.equippable == nil then
        local eq = inst:AddComponent("equippable")
        for k, v in pairs(saved.equippable) do
            eq[k] = v
        end
    end
end

return Refill
