local config = require 'config.server'
local clientConfig = require 'config.client'
local sharedConfig = require 'config.shared'
--- drops is the counter of packages for which payment is due
local bail, drops, locations, antiAbuse, rentals = {}, {}, {}, {}, {}

---@alias NotificationPosition 'top' | 'top-right' | 'top-left' | 'bottom' | 'bottom-right' | 'bottom-left' | 'center-right' | 'center-left'
---@alias NotificationType 'info' | 'warning' | 'success' | 'error'

---Text box popup for player which dissappears after a set time.
---@param text table|string text of the notification
---@param notifyType? NotificationType informs default styling. Defaults to 'inform'
---@param duration? integer milliseconds notification will remain on screen. Defaults to 5000
---@param subTitle? string extra text under the title
---@param notifyPosition? NotificationPosition
---@param notifyStyle? table Custom styling. Please refer too https://coxdocs.dev/ox_lib/Modules/Interface/Client/notify#libnotify
---@param notifyIcon? string Font Awesome 6 icon name
---@param notifyIconColor? string Custom color for the icon chosen before
local function notify(player, text, notifyType, duration, subTitle, notifyPosition, notifyStyle, notifyIcon, notifyIconColor)
    return exports.qbx_core:Notify(player.PlayerData.source, text, notifyType, duration, subTitle, notifyPosition, notifyStyle, notifyIcon, notifyIconColor)
end

local function getPlayer(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player then return end

    if player.PlayerData.job.name ~= 'trucker' then
        notify(player, locale('error.not_trucker'), 'error')
        return
    end

    return player
end

---@param source number
---@param coords vector3
---@param maxDistance number
local function isNear(source, coords, maxDistance)
    local ped = GetPlayerPed(source)
    return ped ~= 0 and #(GetEntityCoords(ped) - coords) <= maxDistance
end

---@param rental table
---@return integer?
local function getRentalVehicle(rental)
    local vehicle = NetworkGetEntityFromNetworkId(rental.netId)
    -- network ids and handles are both reused, but not as the same pair
    if vehicle == rental.vehicle and DoesEntityExist(vehicle) then return vehicle end
end

---@param vehicle integer
local function isWreck(vehicle)
    local engine, tank = GetVehicleEngineHealth(vehicle), GetVehiclePetrolTankHealth(vehicle)
    -- a dead engine reads 0, but both values also do until a client has reported them
    return engine < 0 or tank < 0 or engine == 0 and tank > 0
end

---@param vehicle integer
local function isAbandoned(vehicle)
    return GetPedInVehicleSeat(vehicle, -1) == 0 and #(GetEntityCoords(vehicle) - sharedConfig.locations.vehicle.coords) > 50.0
end

RegisterNetEvent('qbx_truckerjob:server:returnVehicle', function ()
    local player = getPlayer(source)

    if not player then return end

    local citizenid = player.PlayerData.citizenid
    if not isNear(source, sharedConfig.locations.vehicle.coords, 8.0) then return end

    if bail[citizenid] then
        player.Functions.AddMoney('cash', bail[citizenid], 'trucker-bail-paid')
        bail[citizenid] = nil
        local rental = rentals[citizenid]
        local vehicle = rental and rental.spawned and getRentalVehicle(rental)
        if vehicle then DeleteEntity(vehicle) end
        rentals[citizenid] = nil
        locations[source] = nil

        notify(player, locale('success.refund_to_cash', config.bailPrice), 'success')
    end
end)

RegisterNetEvent('qbx_truckerjob:server:doBail', function(veh)
    local player = getPlayer(source)

    if not player then return end

    local citizenid = player.PlayerData.citizenid
    if not clientConfig.vehicles[veh] then return end
    if not isNear(source, sharedConfig.locations.vehicle.coords, 8.0) then return end

    local rental = rentals[citizenid]
    if rental and not rental.spawned then
        -- the deposit is paid already, only the vehicle is missing
        rental.model = veh
        TriggerClientEvent('qbx_truckerjob:client:spawnVehicle', player.PlayerData.source, veh)
        return
    end
    local lastVehicle = rental and getRentalVehicle(rental)
    if lastVehicle and not isWreck(lastVehicle) and not isAbandoned(lastVehicle) then
        return notify(player, locale('error.already_rented'), 'error')
    end

    local now = GetGameTimer()
    if antiAbuse[citizenid] and now - antiAbuse[citizenid] < config.spawnBreakTime then
        return notify(player, locale('error.too_many_rents', config.bailPrice), 'error')
    end

    local money = player.PlayerData.money

    if money.cash < config.bailPrice then
        if money.bank < config.bailPrice then
            return notify(player, locale('error.no_deposit', config.bailPrice), 'error')
        end

        if not player.Functions.RemoveMoney('bank', config.bailPrice, 'tow-received-bail') then return end
        notify(player, locale('success.paid_with_bank', config.bailPrice), 'success')
    else
        if not player.Functions.RemoveMoney('cash', config.bailPrice, 'tow-received-bail') then return end
        notify(player, locale('success.paid_with_cash', config.bailPrice), 'success')
    end

    if lastVehicle then DeleteEntity(lastVehicle) end
    bail[citizenid] = config.bailPrice
    antiAbuse[citizenid] = now
    rentals[citizenid] = {model = veh}
    locations[source] = nil
    TriggerClientEvent('qbx_truckerjob:client:spawnVehicle', player.PlayerData.source, veh)
end)

RegisterNetEvent('qbx_truckerjob:server:getPaid', function()
    local player = getPlayer(source)

    if not player then return end

    local citizenid = player.PlayerData.citizenid
    if not isNear(source, sharedConfig.locations.main.coords, 8.0) then return end

    local playerDrops = drops[citizenid] or 0

    if playerDrops == 0 then
        return notify(player, locale('error.no_work_done'), 'error')
    end

    local dropPrice, bonus = math.random(100, 120), 0

    if playerDrops >= 20 then
        bonus = math.ceil((dropPrice / 10) * 12) + 500
    elseif playerDrops >= 15 then
        bonus = math.ceil((dropPrice / 10) * 10) + 400
    elseif playerDrops >= 10 then
        bonus = math.ceil((dropPrice / 10) * 7) + 300
    elseif playerDrops >= 5 then
        bonus = math.ceil((dropPrice / 10) * 5) + 100
    end

    local price = (dropPrice * playerDrops) + bonus
    local taxAmount = math.ceil((price / 100) * config.paymentTax)
    local payment = price - taxAmount
    player.Functions.AddJobReputation(playerDrops)
    drops[citizenid] = nil
    if locations[source] and not locations[source].current then locations[source] = nil end

    player.Functions.AddMoney('bank', payment, 'trucker-salary')
    notify(player, locale('success.you_earned', payment), 'success')
end)

lib.callback.register('qbx_truckerjob:server:spawnVehicle', function(source, model)
    local player = getPlayer(source)

    if not player then return end

    local citizenid = player.PlayerData.citizenid
    local rental = rentals[citizenid]
    if not rental or rental.spawned or rental.spawning or model ~= rental.model then return end
    if not isNear(source, sharedConfig.locations.vehicle.coords, 8.0) then return end

    local vehicleLocation = sharedConfig.locations.vehicle

    local plate = 'TRUK' .. lib.string.random('1111')
    rental.spawning = true
    local success, netId, veh = pcall(qbx.spawnVehicle, {
        model = model,
        spawnSource = vec4(vehicleLocation.coords.x, vehicleLocation.coords.y, vehicleLocation.coords.z, vehicleLocation.rotation),
        warp = GetPlayerPed(source),
        props = {
            plate = plate,
            modLivery = 1,
            color1 = 122,
            color2 = 122,
        }
    })

    rental.spawning = nil
    local currentPlayer = exports.qbx_core:GetPlayer(source)
    local isWaiting = rentals[citizenid] == rental and currentPlayer and currentPlayer.PlayerData.citizenid == citizenid
    if not success or not netId or netId == 0 or not veh or veh == 0 then
        if isWaiting then notify(currentPlayer, locale('error.spawn_failed'), 'error') end
        return
    end
    if not isWaiting then
        DeleteEntity(veh)
        return
    end

    rental.spawned = true
    rental.netId = netId
    rental.vehicle = veh

    lib.print.debug('spawn vehicle with plate: ', GetVehicleNumberPlateText(veh))
    TriggerClientEvent('vehiclekeys:client:SetOwner', source, plate)
    return netId, plate
end)

AddEventHandler('playerDropped', function ()
    locations[source] = nil
end)

AddEventHandler('QBCore:Server:OnPlayerUnload', function(source)
    locations[source] = nil
end)

--- Checks if location is in done table
--- @param doneLocations table
--- @param current number
--- @return boolean? `true` when location is not in the table, nil otherwise
local function isNotLocationDone(doneLocations, current)
    for _, location in ipairs(doneLocations) do
        if location == current then return end
    end

    return true
end

--- deprecated in the current version, cryptosticks have no value
--- gives cryptostick
--- param player any `Player`
-- local function giveReward(player)
--     if math.random() < 0.74 then
--         player.Functions.AddItem('cryptostick', 1, false)
--     end
-- end

--- selection of a new delivery destination
--- @param source number player id
--- @param init boolean
--- @return integer? `shop index` if any route to do, 0 otherwise
--- @return integer boxes per location
lib.callback.register('qbx_truckerjob:server:getNewTask', function(source, init)
    local player = getPlayer(source)
    if not player then return nil, 0 end

    local citizenid = player.PlayerData.citizenid

    local rental = rentals[citizenid]
    if not rental or not rental.spawned then return nil, 0 end

    if init == true then
        if locations[source] or not isNear(source, sharedConfig.locations.vehicle.coords, 30.0) then return nil, 0 end

        local randPositionIndex = math.random(#sharedConfig.locations.stores)
        local distance = #(sharedConfig.locations.vehicle.coords - sharedConfig.locations.stores[randPositionIndex].coords.xyz)
        locations[source] = {
            done = {},
            current = randPositionIndex,
            earliestCompletion = GetGameTimer() + math.max(15000, math.floor(distance / 80 * 1000)),
        }

        return randPositionIndex, math.random(config.drops.min, config.drops.max)
    end

    local route = locations[source]
    if not route or not route.current or GetGameTimer() < route.earliestCompletion then return nil, 0 end
    local currentStore = sharedConfig.locations.stores[route.current]
    if not isNear(source, currentStore.coords.xyz, 15.0) then return nil, 0 end

    local rentalVehicle = getRentalVehicle(rental)
    if not rentalVehicle then return nil, 0 end
    if #(GetEntityCoords(GetPlayerPed(source)) - GetEntityCoords(rentalVehicle)) > 60.0 then return nil, 0 end

    drops[citizenid] = (drops[citizenid] or 0) + 1

    local doneLocations = route.done
    route.done[#doneLocations + 1] = route.current
    if #doneLocations == config.maxLocations then
        route.current = nil
        return 0, 0
    end

    -- giveReward(player)

    local index = 0
    local minDist = 0
    local stores = sharedConfig.locations.stores

    local currentCoords = currentStore.coords.xyz

    for i = 1, #stores do
        local store = stores[i]
        if isNotLocationDone(locations[source].done, i) then
            local storeLocation = store.coords.xyz
            local distance = #(currentCoords - storeLocation)
            if minDist == 0 or (distance ~= 0 and distance < minDist) then
                index = i
                minDist = distance
            end
        end
    end

    route.current = index
    route.earliestCompletion = GetGameTimer() + math.max(10000, math.floor(minDist / 80 * 1000))

    return index, math.random(config.drops.min, config.drops.max)
end)
