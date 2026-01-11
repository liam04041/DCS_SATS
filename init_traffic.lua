--[[

██████╗  ██████╗███████╗           ███████╗ █████╗ ████████╗███████╗
██╔══██╗██╔════╝██╔════╝    ██╗    ██╔════╝██╔══██╗╚══██╔══╝██╔════╝
██║  ██║██║     ███████╗    ╚═╝    ███████╗███████║   ██║   ███████╗
██║  ██║██║     ╚════██║    ██╗    ╚════██║██╔══██║   ██║   ╚════██║
██████╔╝╚██████╗███████║    ╚═╝    ███████║██║  ██║   ██║   ███████║
╚═════╝  ╚═════╝╚══════╝           ╚══════╝╚═╝  ╚═╝   ╚═╝   ╚══════╝
================== Simulated Air Traffic System ====================

Author : Liam04041 (Alpha_)
Version : v1.0

Limitations :
 - Unable to make a plane takeoff from parking after shutdown.
   DCS AI Logic believes that AI planes that lands won't takeoff again (mission finished)

Known possible upgrades :
 - Better overall logic for calculated routes.
   (planes could have a better simulated takeoff and end up way too high on destination)

Note :
   I tried using a bit of OO, but it's my first time doing LUA, 
   and i don't even know if OO LUA is a thing, so it might suck.

====================================================================

]]--

--------------------------------------------------
-- CONFIGURATION
--------------------------------------------------

local TRAFFIC_COUNT = 70
local SPAWN_RANDOM_RADIUS = 330000
local SPAWN_ALT_AFTER_RWY = 300       -- meters
local CLIMB_DISTANCE = 8000           -- meters
local GROUND_TIME = 180               -- seconds
local DEBUG_TRAFFIC = false

--------------------------------------------------
-- UTILS
--------------------------------------------------

local function rand(min, max)
    return min + math.random() * (max - min)
end

local function randomFrom(t)
    return t[math.random(#t)]
end

local function ktsToMs(kts)
    return kts * 0.5144
end

local function pointFromHeading(origin, heading, dist)
    return {
        x = origin.x + math.cos(heading) * dist,
        z = origin.z + math.sin(heading) * dist
    }
end

--------------------------------------------------
-- DEBUG (F10 - disabled by default)
--------------------------------------------------

local function debugRoute(route, name)
    if not DEBUG_TRAFFIC then return end
    for i, pt in ipairs(route.route.points) do
        trigger.action.markToAll(
            math.random(100000,999999),
            name .. " WP" .. i,
            { x = pt.x, y = 0, z = pt.y }
        )
    end
end

--------------------------------------------------
-- AIRCRAFT OBJECT DEFINITION
--------------------------------------------------

local Aircraft = {}
Aircraft.__index = Aircraft

function Aircraft:new(o)
    setmetatable(o, self)
    return o
end

function Aircraft:getCruiseSpeed()
    return rand(self.cruiseSpeed[1], self.cruiseSpeed[2])
end

function Aircraft:getCruiseAltitude()
    return randomFrom(self.altitudes)
end

--------------------------------------------------
-- AIRCRAFT POOL (AIR TEMPLATES ONLY - INSERT NEW PLANES HERE)
--------------------------------------------------

local AIRCRAFT_POOL = {
    Aircraft:new{ name="TEMPLATE_C130", cruiseSpeed={250,300}, altitudes={5000,7000,9000}, weight=3 },
    Aircraft:new{ name="TEMPLATE_F16", cruiseSpeed={330,360}, altitudes={7000,9000,11000}, weight=5 },
    Aircraft:new{ name="TEMPLATE_RAF", cruiseSpeed={330,360}, altitudes={7000,9000,11000}, weight=5 },
    Aircraft:new{ name="TEMPLATE_M2000C", cruiseSpeed={330,360}, altitudes={7000,9000,11000}, weight=5 },
    Aircraft:new{ name="TEMPLATE_E2", cruiseSpeed={280,310}, altitudes={6000,8000,10000}, weight=4 },
    Aircraft:new{ name="TEMPLATE_F16_BINOME", cruiseSpeed={330,360}, altitudes={7000,9000,11000}, weight=2 },
    Aircraft:new{ name="TEMPLATE_RAF_BINOME", cruiseSpeed={330,360}, altitudes={7000,9000,11000}, weight=2 }
}

--------------------------------------------------
-- WEIGHTED PICK
--------------------------------------------------

local function pickAircraft()
    local total, acc = 0, 0
    for _, a in ipairs(AIRCRAFT_POOL) do total = total + a.weight end
    local r = math.random() * total
    for _, a in ipairs(AIRCRAFT_POOL) do
        acc = acc + a.weight
        if r <= acc then return a end
    end
end

--------------------------------------------------
-- AIRBASE FILTER (FIXED WING ONLY)
--------------------------------------------------

local function isValidAirbase(ab)
    if not ab then return false end
    local d = ab:getDesc()
    if not d or d.category ~= Airbase.Category.AIRDROME then return false end
    if ab:getCoalition() == coalition.side.RED then return false end
    if string.sub(ab:getName(),1,1) == "H" then return false end
    for _, rw in ipairs(ab:getRunways() or {}) do
        if rw.length and rw.length >= 1500 then return true end
    end
    return false
end

--------------------------------------------------
-- AIRBASES LIST
--------------------------------------------------

local AIRBASES = {}
for _, ab in ipairs(world.getAirbases()) do
    if isValidAirbase(ab) then
        table.insert(AIRBASES, ab)
    end
end

--------------------------------------------------
-- RUNWAY HEADING DETECTION
--------------------------------------------------

local function getRunwayHeading(rw)
    if rw.heading then return rw.heading end
    if rw.course then return math.rad(rw.course) end
    if rw.start and rw["end"] then
        return math.atan2(
            rw["end"].z - rw.start.z,
            rw["end"].x - rw.start.x
        )
    end
    return nil
end

--------------------------------------------------
-- RUNWAY PICK
--------------------------------------------------

local function getUsableRunway(airbase)
    for _, rw in ipairs(airbase:getRunways() or {}) do
        if rw.length and rw.length >= 1500 then
            local h = getRunwayHeading(rw)
            if h then
                rw._computedHeading = h
                return rw
            end
        end
    end
    return nil
end

--------------------------------------------------
-- RANDOM AIR SPAWN
--------------------------------------------------

local function spawnRandomInAir(alt)
    return {
        x = rand(-SPAWN_RANDOM_RADIUS, SPAWN_RANDOM_RADIUS),
        z = rand(-SPAWN_RANDOM_RADIUS, SPAWN_RANDOM_RADIUS),
        y = alt
    }
end

--------------------------------------------------
-- TAKEOFF-LIKE ROUTE LOGIC TOWARDS NEXT AIRPORT
--------------------------------------------------

function Aircraft:buildDepartureRoute(spawn, runway, destAirbase)
    local h = runway._computedHeading
    local climbPoint = pointFromHeading(runway.position, h, CLIMB_DISTANCE)
    local dest = destAirbase:getPoint()
    local alt = self:getCruiseAltitude()

    return {
        route = {
            points = {
                {
                    x = spawn.x,
                    y = spawn.z,
                    alt = spawn.y,
                    speed = ktsToMs(self:getCruiseSpeed()),
                    type = "Turning Point",
                    action = "Turning Point"
                },
                {
                    x = climbPoint.x,
                    y = climbPoint.z,
                    alt = alt,
                    speed = ktsToMs(self:getCruiseSpeed()),
                    type = "Turning Point",
                    action = "Turning Point"
                },
                {
                    x = dest.x,
                    y = dest.z,
                    alt = alt,
                    speed = ktsToMs(self:getCruiseSpeed()),
                    type = "Turning Point",
                    action = "Turning Point"
                }
            }
        }
    }
end

--------------------------------------------------
-- ASSIGN MISSION WHEN IA READY (CRITICAL FIX)
--------------------------------------------------

local function assignMissionWhenReady(groupName, route, retries)
    retries = retries or 10

    local g = Group.getByName(groupName)
    if not g or not g:isExist() then return end

    local ctrl = g:getController()
    if ctrl then
        ctrl:setTask({
            id = "Mission",
            params = route
        })
        return
    end

    if retries > 0 then
        mist.scheduleFunction(function()
            assignMissionWhenReady(groupName, route, retries - 1)
        end, {}, timer.getTime() + 1)
    end
end

--------------------------------------------------
-- TRAFFIC TABLE
--------------------------------------------------

local Traffic = {}

--------------------------------------------------
-- FIND CLONED GROUP AFTER RESPAWN
--------------------------------------------------

local function findGroupNearPoint(point, radius)
    radius = radius or 800

    for _, g in ipairs(coalition.getGroups(coalition.side.BLUE, Group.Category.AIRPLANE)) do
        if g:isExist() then
            local u = g:getUnit(1) -- DCS is 1-based
            if u then
                local p = u:getPoint()
                local dx = p.x - point.x
                local dz = p.z - point.z

                if (dx*dx + dz*dz) <= radius*radius then
                    return g
                end
            end
        end
    end

    return nil
end

--------------------------------------------------
-- SEND AIRCRAFT TO ITS NEW DESTINATION
--------------------------------------------------

local function sendAircraft(id, fromAirbase)
    local t = Traffic[id]
    if not t then return end

    local spawn, route, heading

    -- ==============================
    -- RESPAWN AFTER LANDING
    -- ==============================
    if fromAirbase then
        local rw = getUsableRunway(fromAirbase)
        if not rw then return end

        local h = rw._computedHeading
        local p2d = pointFromHeading(rw.position, h, 300)

        spawn = { x = p2d.x, z = p2d.z, y = SPAWN_ALT_AFTER_RWY }
        heading = h

        local dest
        repeat
            dest = randomFrom(AIRBASES)
        until dest ~= fromAirbase

        route = t.aircraft:buildDepartureRoute(spawn, rw, dest)

    -- ==============================
    -- INITIAL SPAWN + INITIAL ROUTE LOGIC
    -- ==============================
    else
        spawn = spawnRandomInAir(t.aircraft:getCruiseAltitude())

        local dest = randomFrom(AIRBASES)
        local dp = dest:getPoint()
        heading = math.atan2(dp.z - spawn.z, dp.x - spawn.x)

        route = {
            route = {
                points = {
                    {
                        x = spawn.x,
                        y = spawn.z,
                        alt = spawn.y,
                        speed = ktsToMs(t.aircraft:getCruiseSpeed()),
                        type = "Turning Point",
                        action = "Turning Point"
                    },
                    {
                        x = dp.x,
                        y = dp.z,
                        alt = spawn.y,
                        speed = ktsToMs(t.aircraft:getCruiseSpeed()),
                        type = "Turning Point",
                        action = "Turning Point"
                    }
                }
            }
        }
    end

    --------------------------------------------------
    -- SPAWN THE ACTUAL PLANE
    --------------------------------------------------
    mist.teleportToPoint{
        groupName = t.aircraft.name,
        action = "clone",
        newGroupName = t.groupName,
        point = spawn,
        heading = heading
    }

    -- assign mission only when IA is ready
    mist.scheduleFunction(function()
        local g = findGroupNearPoint(spawn)
        if not g then return end

        local realName = g:getName()

        -- update Traffic mapping to register new name
        Traffic[realName] = id
        Traffic[id].groupName = realName

        assignMissionWhenReady(realName, route)
        debugRoute(route, realName)
    end, {}, timer.getTime() + 2)
end

--------------------------------------------------
-- LAND EVENT (COMPATIBLE WITH GROUPS COMPOSED OF MULTIPLE UNITS)
--------------------------------------------------

mist.addEventHandler(function(e)
    if e.id ~= world.event.S_EVENT_LAND then return end
    if not e.initiator or not e.place then return end

    local g = e.initiator:getGroup()
    if not g then return end

    local units = g:getUnits()
    if not units or units[1] ~= e.initiator then return end

    local id = Traffic[g:getName()]
    if not id then return end

    mist.scheduleFunction(function()
        local gg = Group.getByName(g:getName())
        if gg and gg:isExist() then gg:destroy() end

        mist.scheduleFunction(function()
            sendAircraft(id, e.place)
        end, {}, timer.getTime() + 2)

    end, {}, timer.getTime() + GROUND_TIME)
end)

--------------------------------------------------
-- INITIAL SPAWN
--------------------------------------------------

for i = 1, TRAFFIC_COUNT do
    local ac = pickAircraft()
    local name = "TRAFFIC_" .. i

    Traffic[i] = { groupName = name, aircraft = ac }
    Traffic[name] = i

    mist.scheduleFunction(function()
        sendAircraft(i, nil)
    end, {}, timer.getTime() + rand(1,30))
end
