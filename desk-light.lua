-- DeskLight: Elgato Key Light automation for Hammerspoon 1.x.
-- Save as ~/.hammerspoon/desk-light.lua; then add
-- dofile(hs.configdir .. "/desk-light.lua") to init.lua and reload.
-- Remove any other automation that controls the same light to avoid conflicts.
-- Edit the settings below before loading. Use only on your trusted local network.

-- REQUIRED: IP address shown in Elgato Control Center device settings.
local IP = ""
-- OPTIONAL: private IPv4 address of Nanoleaf Shapes (leave blank to disable).
local NANOLEAF_IP = ""
local NANOLEAF_SYNC_TEMPERATURE = true -- false to preserve Nanoleaf scenes
-- OPTIONAL: exact device serial from the same settings. Enables identity guard.
local EXPECTED_SERIAL = ""
-- Default is fixed brightness in every on-state. Adjust here to suit your setup.
local BRIGHTNESS = 100
local MEETING_K = 6000
local FOCUS_K = 6000
local MORNING_K = 5000
local WORK_K = 5500
local EVENING_K = 4500
local NIGHT_K = 3500
local WEEKEND_K = 4800
local CLOUDY_K = 6000

-- Optional hardware and inactivity rules, enabled through the Desk menu.
local DISPLAY_MATCH = "Studio Display" -- case-insensitive substring of screen name
local IDLE_SECONDS = 10 * 60
local POLL = NANOLEAF_IP ~= "" and 1 or 2 -- faster camera fallback when Shapes is configured
local HOTKEYS = true -- disable if Ctrl+Alt shortcuts conflict with your setup

-- Optional Open-Meteo integration: enter approximate city coordinates;
-- leave nil to use only the local-clock schedule. No precise address required.
-- Users must enable weather in the Desk menu before any external API request.
local WEATHER_LAT = nil
local WEATHER_LON = nil
-- Set to your local IANA time zone (e.g. "America/New_York") or leave "auto".
local WEATHER_TIMEZONE = "auto"

if IP == "" or IP == "YOUR_KEY_LIGHT_IP" then
    hs.alert.show("DeskLight: set the light IP address in desk-light.lua")
    print("[Desk Light] Setup required: set IP in desk-light.lua.")
    return
end
-- Restrict the endpoint to an IPv4 literal. No public port forwarding needed.
local a,b,c,d = IP:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
if not a or tonumber(a)>255 or tonumber(b)>255 or tonumber(c)>255 or tonumber(d)>255 then
    hs.alert.show("DeskLight: enter a valid local IPv4 address")
    return
end
if not (tonumber(a)==10 or (tonumber(a)==172 and tonumber(b)>=16 and tonumber(b)<=31)
    or (tonumber(a)==192 and tonumber(b)==168)) then
    hs.alert.show("DeskLight: only private LAN IP addresses are supported")
    return
end
BRIGHTNESS = math.max(1, math.min(100, math.floor(tonumber(BRIGHTNESS) or 100)))
local function temperature(k)
    return math.max(2900, math.min(7000, math.floor(tonumber(k) or 6000)))
end
MEETING_K, FOCUS_K = temperature(MEETING_K), temperature(FOCUS_K)
MORNING_K, WORK_K, EVENING_K = temperature(MORNING_K), temperature(WORK_K), temperature(EVENING_K)
NIGHT_K, WEEKEND_K, CLOUDY_K = temperature(NIGHT_K), temperature(WEEKEND_K), temperature(CLOUDY_K)
local BASE = "http://" .. IP .. ":9123/elgato/"
local URL = BASE .. "lights"
local WEATHER_URL = nil
if type(WEATHER_LAT) == "number" and type(WEATHER_LON) == "number"
    and math.abs(WEATHER_LAT)<=90 and math.abs(WEATHER_LON)<=180 then
    WEATHER_URL = string.format(
        "https://api.open-meteo.com/v1/forecast?latitude=%.5f&longitude=%.5f&current=cloud_cover&daily=sunset&timezone=%s&forecast_days=1",
        WEATHER_LAT, WEATHER_LON, (WEATHER_TIMEZONE:gsub("/", "%%2F")))
end
local KEY = "deskLight.public."
local watcher = hs.caffeinate.watcher

local function pref(k, default)
    local v = hs.settings.get(KEY .. k)
    if v == nil then return default end
    return v
end
if pref("deviceGuard", false) and EXPECTED_SERIAL == "" then
    hs.alert.show("DeskLight: restore EXPECTED_SERIAL before enabling automation")
    print("[Desk Light] Previously enabled identity verification requires a serial.")
    return
end
local options = {
    appMode = pref("appMode", true),
    idleOff = pref("idleOff", false),
    displayOnly = pref("displayOnly", false),
    acOnly = pref("acOnly", false),
    homeSSID = pref("homeSSID", ""),
    weather = WEATHER_URL ~= nil and pref("weather", false),
    deviceGuard = EXPECTED_SERIAL ~= "" and pref("deviceGuard", false),
    verifyState = pref("verifyState", true),
}
local function save(k, v)
    options[k] = v
    hs.settings.set(KEY .. k, v)
end
local function safe(fn, default)
    local ok, v = pcall(fn)
    if ok and v ~= nil then return v end
    return default
end
local function clamp(n, low, high)
    return math.max(low, math.min(high, n))
end
local function mired(k)
    return clamp(math.floor(1000000 / clamp(k, 2900, 7000) + 0.5), 143, 344)
end
local function sessionLocked()
    local p = hs.caffeinate.sessionProperties()
    if not p then return nil end
    return p.CGSSessionScreenIsLocked == true or p.CGSSessionScreenIsLocked == 1
end
local sleeping, displayAsleep, inactive = false, false, false
local locked = safe(sessionLocked, false)
local manual = nil               -- {name, k}; temperature override clears on unlock
local elgatoOffKey = KEY .. "elgatoManualOff." .. IP
local elgatoManualOff = hs.settings.get(elgatoOffKey) == true
local cameraOn, meetingApp = false, false
local cameraGraceUntil = 0
local weather = {cloud=nil, sunset=nil, updated=0}
local weatherBusy = false
local verificationBusy = false
local pomodoroEnd = nil
local focusFlash = nil -- confirmed off/on phases; never changes the normal lighting profile
local reminderEnd = nil
local lastMode, lastK, lastOn = "Starting", MEETING_K, false
local lastKey, confirmedKey = nil, nil
local pendingTimer, activeTask = nil, nil
local generation, retryAt = 0, 0
local menu = hs.menubar.new()
local refresh

local function log(msg)
    print("[Desk Light] " .. msg)
end
-- Nanoleaf follows the common desk power policy, not Elgato manual OFF or focus flashes.
-- Pair only through an explicit menu action. The credential is scoped to the
-- configured address and stored in local Hammerspoon settings, never in source.
local shapes = {status="Not configured", target=nil, applied=nil, retryAt=0,
                task=nil, pairing=false, authFailed=false}
local function privateIPv4(ip)
    local a,b,c,d=ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return false end
    a,b,c,d=tonumber(a),tonumber(b),tonumber(c),tonumber(d)
    if a>255 or b>255 or c>255 or d>255 then return false end
    return a==10 or (a==172 and b>=16 and b<=31) or (a==192 and b==168)
end
local shapesBase = privateIPv4(NANOLEAF_IP) and ("http://" .. NANOLEAF_IP .. ":16021/api/v1/") or nil
local shapesKey = KEY .. "nanoleafToken." .. NANOLEAF_IP
local shapesOffKey = KEY .. "nanoleafManualOff." .. NANOLEAF_IP
-- A separate, persistent manual-off override. Never changes Elgato policy.
shapes.manualOff = shapesBase ~= nil and hs.settings.get(shapesOffKey) == true
local function validToken(t)
    return type(t)=="string" and #t>0 and #t<=256 and t:match("^[%w_%-]+$") ~= nil
end
if shapesBase then
    local saved = hs.settings.get(shapesKey)
    if validToken(saved) then shapes.token=saved end
    shapes.status = shapes.token and "Waiting" or "Pairing required"
elseif NANOLEAF_IP ~= "" then
    shapes.status = "Invalid private IPv4 address"
end
-- Pass the URL on curl stdin, not in argv; never print URL, token or body.
-- Disable proxy and curlrc for this trusted-LAN-only HTTP endpoint.
local function shapesTask(path, method, body, done)
    local args={"-q","--silent","--noproxy","*","--connect-timeout","2","--max-time","3",
                "--config","-","--request",method,"--write-out","\n%{http_code}"}
    if body then
        args[#args+1]="--header"; args[#args+1]="Content-Type: application/json"
        args[#args+1]="--data"; args[#args+1]=body
    end
    local task = hs.task.new("/usr/bin/curl", function(code,out)
        local response, status = (out or ""):match("^(.*)\n(%d%d%d)$")
        done(code, tonumber(status) or 0, response or "")
    end,args)
    if not task then return false end
    shapes.task=task
    task:setInput('url = "' .. shapesBase .. path .. '"\n')
    if not task:start() then shapes.task=nil; return false end
    return true
end
local function requestShapes(on, kelvin, force)
    if not shapesBase then return end
    if on == nil then
        -- Network restriction: don't send even an off command on the wrong LAN.
        shapes.target, shapes.applied = nil, nil
        shapes.status = "Network restricted"
        return
    end
    -- Include the temperature in the desired state, so color-only changes
    -- are sent promptly even while both lights are already powered on.
    local ct = on and NANOLEAF_SYNC_TEMPERATURE and math.floor(kelvin + 0.5) or nil
    local key = on and (ct and ("on:" .. ct) or "on") or "off"
    local changed = shapes.target ~= key
    shapes.target = key
    if changed or force then shapes.retryAt=0 end
    if shapes.pairing then shapes.status="Pairing…"; return end
    if not shapes.token or shapes.authFailed then shapes.status="Pairing required"; return end
    if shapes.task then return end -- serialize commands; newest desired state wins
    -- Reassert periodically in case an external app changed the panels.
    if not force and shapes.applied==key and os.time() < shapes.recheckAt then return end
    if os.time() < shapes.retryAt then return end
    shapes.status = on and "Turning on…" or "Turning off…"
    -- A single state request sets power and white temperature together.
    -- Do not include ct in OFF requests: camera suppression always wins.
    -- Brightness is intentionally untouched; preserve the panel brightness.
    local body = on and '{"on":{"value":true}}' or '{"on":{"value":false}}'
    if ct then body = string.format('{"on":{"value":true},"ct":{"value":%d}}',ct) end
    local started = shapesTask(shapes.token .. "/state", "PUT", body, function(code,status)
        shapes.task=nil
        if code==0 and status==204 then
            shapes.applied=key
            shapes.recheckAt=os.time()+30
            shapes.retryAt=0
            shapes.status=on and (ct and ("On • " .. ct .. "K") or "On") or "Off"
        elseif status==401 or status==403 then
            shapes.applied=nil
            shapes.authFailed=true
            shapes.status="Pairing required"
            log("Nanoleaf authorization rejected; pair again from Desk")
        else
            shapes.applied=nil
            -- Don't delay a newer desired state (especially a camera OFF)
            -- because an earlier temperature or power request failed.
            shapes.retryAt=shapes.target==key and (os.time()+(on and 5 or 2)) or 0
            shapes.status="Network error; retrying"
            log("Nanoleaf request failed (HTTP " .. status .. ")")
        end
        -- If the camera started during an in-flight ON, send OFF immediately.
        if refresh then refresh() end
    end)
    if not started then
        shapes.applied=nil; shapes.retryAt=os.time()+5
        shapes.status="Unable to start request; retrying"
    end
end
local function pairShapes()
    if not shapesBase or shapes.task or shapes.pairing then
        hs.alert.show("Nanoleaf unavailable or busy; try again",4); return
    end
    if lastMode == "Away from home Wi-Fi" then
        hs.alert.show("Connect to your trusted home network first",4); return
    end
    local button=hs.dialog.blockAlert("Pair Nanoleaf Shapes",
        "Hold the Shapes controller power button for 5–7 seconds until its LED flashes. Then click Pair within 30 seconds.",
        "Pair","Cancel")
    if button~="Pair" then return end
    shapes.pairing=true
    shapes.status="Pairing…"
    local started=shapesTask("new","POST",nil,function(code,status,body)
        shapes.task=nil; shapes.pairing=false
        local parsed=safe(function() return hs.json.decode(body) end,nil)
        if code==0 and status>=200 and status<300 and type(parsed)=="table" and validToken(parsed.auth_token) then
            shapes.token=parsed.auth_token
            hs.settings.set(shapesKey,shapes.token)
            shapes.authFailed=false; shapes.applied=nil; shapes.retryAt=0
            shapes.status="Paired"
            hs.alert.show("Nanoleaf paired successfully",4)
            refresh()
        else
            shapes.status="Pairing failed"
            hs.alert.show("Nanoleaf pairing failed. Hold power until LED flashes and retry.",5)
        end
    end)
    if not started then
        shapes.pairing=false; shapes.status="Pairing failed"
        hs.alert.show("Unable to start Nanoleaf pairing",4)
    end
end
local function focusRemaining()
    if not pomodoroEnd then return nil end
    local seconds = math.max(0, pomodoroEnd - os.time())
    return string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60)
end
local function updateMenu()
    if not menu then return end
    local shapesOn = shapes.token and not shapes.authFailed and shapes.target
                     and shapes.target:sub(1,2)=="on"
    local symbol = (lastOn or shapesOn) and (cameraOn and "◉" or "☀") or "☾"
    local remaining = focusRemaining()
    menu:setTitle(symbol .. " Desk" .. (remaining and (" · " .. remaining) or ""))
    menu:setTooltip(lastMode .. (lastOn and (" • " .. BRIGHTNESS .. "% • " .. lastK .. "K") or " • OFF") .. (remaining and (" • Focus: " .. remaining) or ""))
end
local function send(on, kelvin, id, attempt)
    if id ~= generation then return end
    local key = on and ("on:" .. mired(kelvin)) or "off"
    local body = on and string.format(
        '{"numberOfLights":1,"lights":[{"on":1,"brightness":%d,"temperature":%d}]}',
        BRIGHTNESS, mired(kelvin)) or '{"numberOfLights":1,"lights":[{"on":0}]}'
    local function done(code, out, err)
        if id ~= generation then return end
        activeTask = nil
        if code == 0 then
            confirmedKey = key
            retryAt = 0
            log(on and ("ON " .. BRIGHTNESS .. "% / " .. kelvin .. "K") or "OFF")
        else
            confirmedKey = nil
            log("Attempt " .. attempt .. " failed: " .. tostring(err))
            if attempt < (on and 10 or 2) then
                pendingTimer = hs.timer.doAfter(2, function()
                    pendingTimer = nil
                    send(on, kelvin, id, attempt + 1)
                end)
            else
                retryAt = os.time() + 30
            end
        end
    end
    local function put()
        if id ~= generation then return end
        activeTask = hs.task.new("/usr/bin/curl", done, {
            "--silent", "--show-error", "--fail", "--connect-timeout", "2",
            "--max-time", "3", "--request", "PUT", URL,
            "--header", "Content-Type: application/json", "--data", body,
        })
        if not activeTask or not activeTask:start() then done(-1, "", "Unable to start curl") end
    end
    -- Check that the responding device reports the configured serial before sending commands.
    -- This is an identity check, not authentication or encryption.
    -- No reliance on Wi-Fi SSID, so this also works over Ethernet.
    if options.deviceGuard then
        activeTask = hs.task.new("/usr/bin/curl", function(code, out, err)
            if id ~= generation then return end
            activeTask = nil
            if code ~= 0 then done(code, out, "Device unavailable: " .. tostring(err)); return end
            local info = safe(function() return hs.json.decode(out) end, nil)
            if type(info) ~= "table" or info.serialNumber ~= EXPECTED_SERIAL then
                done(-1, "", "Device identity mismatch: no lighting command sent")
                return
            end
            put()
        end, {"--silent", "--show-error", "--fail", "--connect-timeout", "2",
            "--max-time", "3", BASE .. "accessory-info"})
        if not activeTask or not activeTask:start() then done(-1, "", "Unable to verify device") end
    else
        put()
    end
end
local function request(on, kelvin, force, delay)
    local key = on and ("on:" .. mired(kelvin)) or "off"
    if not force and key == lastKey then
        if confirmedKey == key or pendingTimer or activeTask or os.time() < retryAt then return end
    end
    generation = generation + 1
    local id = generation
    lastKey, confirmedKey, retryAt = key, nil, 0
    if pendingTimer then pendingTimer:stop(); pendingTimer = nil end
    if activeTask then
        if activeTask:isRunning() then activeTask:terminate() end
        activeTask = nil
    end
    if delay and delay > 0 then
        pendingTimer = hs.timer.doAfter(delay, function()
            pendingTimer = nil
            send(on, kelvin, id, 1)
        end)
    else
        send(on, kelvin, id, 1)
    end
end

local function frontApp()
    local app = hs.application.frontmostApplication()
    if not app then return "" end
    return (app:name() or ""):lower()
end
local function isMeetingApp(name)
    return name:find("microsoft teams", 1, true) or name:find("zoom", 1, true)
        or name:find("webex", 1, true) or name == "facetime"
end
local function cameraInUse()
    local ok, result = pcall(function()
        local unknown=false
        for _, cam in ipairs(hs.camera.allCameras()) do
            local read, inUse = pcall(function() return cam:isInUse() end)
            if read and inUse == true then return true end
            if not read or type(inUse) ~= "boolean" then unknown=true end
        end
        if unknown then return nil end
        return false
    end)
    if ok then return result end
    return nil
end
local function matchingDisplay()
    return safe(function()
        for _, screen in ipairs(hs.screen.allScreens()) do
            if (screen:name() or ""):lower():find(DISPLAY_MATCH:lower(), 1, true) then return true end
        end
        return false
    end, false)
end
local function ssid()
    return safe(function() return hs.wifi.currentNetwork() end, "")
end
local function schedule()
    local t = os.date("*t")
    local minute = t.hour * 60 + t.min
    local weekend = t.wday == 1 or t.wday == 7
    local k, mode
    if minute < 6*60 or minute >= 20*60 then k, mode = NIGHT_K, "Night"
    elseif minute < 9*60 then k, mode = MORNING_K, "Morning"
    elseif minute < 17*60 then k, mode = WORK_K, "Work"
    else k, mode = EVENING_K, "Evening" end
    if weekend and minute >= 9*60 and minute < 17*60 then
        k, mode = WEEKEND_K, "Weekend"
    end
    if options.weather and os.time() - weather.updated < 2*3600 then
        if weather.sunset and minute >= weather.sunset and minute < 20*60 and minute >= 15*60 then
            k, mode = EVENING_K, "After sunset"
        elseif weather.cloud and weather.cloud >= 80 and minute >= 9*60 and minute < 17*60 then
            k, mode = CLOUDY_K, "Cloudy daylight"
        end
    end
    return mode, k
end
local function desired()
    if not options.deviceGuard and options.homeSSID ~= "" and ssid() ~= options.homeSSID then return false, MEETING_K, "Away from home Wi-Fi" end
    if locked or sleeping or displayAsleep or inactive then return false, MEETING_K, "Locked / asleep" end
    if options.displayOnly and not matchingDisplay() then return false, MEETING_K, "Required display disconnected" end
    if options.acOnly and safe(function() return hs.battery.powerSource() end,"AC Power") == "Battery Power" then
        return false, MEETING_K, "On battery"
    end
    if cameraOn or os.time() < cameraGraceUntil then return true, MEETING_K, "Camera / meeting" end
    if meetingApp then return true, MEETING_K, "Meeting app ready" end
    if manual then return true, manual.k, manual.name end
    if options.idleOff and safe(function() return hs.host.idleTime() end,0) >= IDLE_SECONDS then
        return false, MEETING_K, "Idle"
    end
    local app = frontApp()
    if app:find("visual studio code",1,true) or app == "code" or app == "cursor" then
        return true, FOCUS_K, "Coding / focus"
    end
    local mode, k = schedule()
    return true, k, mode
end
refresh = function(force, delay)
    local previousCamera = cameraOn
    local detected = cameraInUse()
    cameraOn = detected == true
    if previousCamera and not cameraOn then cameraGraceUntil = os.time() + 5 end
    meetingApp = options.appMode and not not isMeetingApp(frontApp()) or false
    local deskOn, k, mode = desired() -- shared automation before per-device overrides
    local on = deskOn and not elgatoManualOff
    -- Shapes supports up to 6500K. Limit both to the shared range when
    -- temperature sync is active; otherwise Elgato retains its full range.
    if NANOLEAF_SYNC_TEMPERATURE and shapesBase and shapes.token and not shapes.authFailed then
        k = math.min(k, 6500)
    end
    lastOn, lastK, lastMode = on, k, mode
    if mode == "Away from home Wi-Fi" then
        requestShapes(nil, nil, force)
    else
        -- Actual camera use (not just a foreground meeting app) wins.
        -- Keep panels off for the existing five-second camera release grace.
        requestShapes(deskOn and not shapes.manualOff and detected == false
                      and os.time() >= cameraGraceUntil, k, force)
    end
    -- A break signal must never override an off rule or interrupt a meeting.
    if focusFlash and (not on or mode == "Camera / meeting" or mode == "Meeting app ready") then
        focusFlash = nil
    end
    updateMenu()
    -- Never try to connect to a same-numbered device on a different network.
    if mode == "Away from home Wi-Fi" then
        generation = generation + 1
        if pendingTimer then pendingTimer:stop(); pendingTimer = nil end
        if activeTask then
            if activeTask:isRunning() then activeTask:terminate() end
            activeTask = nil
        end
        lastKey, confirmedKey = nil, nil
        return
    end
    if focusFlash then
        request(focusFlash.phase == "on", k, force, 0)
    else
        request(on, k, force, on and delay or 0)
    end
end

local function fetchWeather()
    if not options.weather or not WEATHER_URL or weatherBusy then return end
    weatherBusy = true
    hs.http.asyncGet(WEATHER_URL, nil, function(code, body)
        weatherBusy = false
        if not options.weather then return end
        if code ~= 200 then log("Weather unavailable; using local schedule"); return end
        local d = safe(function() return hs.json.decode(body) end, nil)
        if not d or type(d) ~= "table" then return end
        weather.cloud = d.current and tonumber(d.current.cloud_cover) or nil
        local sunset = d.daily and d.daily.sunset and d.daily.sunset[1]
        local h, m
        if type(sunset) == "string" then h, m = sunset:match("T(%d%d):(%d%d)") end
        weather.sunset = h and m and (tonumber(h)*60+tonumber(m)) or nil
        weather.updated = os.time()
        refresh()
    end)
end

-- Optional periodic reconciliation: if Control Center changes the light
-- outside Hammerspoon, restore configured brightness and temperature.
local function verifyState()
    if focusFlash or not options.verifyState or verificationBusy or locked or sleeping or displayAsleep or inactive
        or pendingTimer or activeTask or not confirmedKey or confirmedKey ~= lastKey
        or lastMode == "Away from home Wi-Fi" then return end
    verificationBusy = true
    local id = generation
    local function verifyRead()
        if id ~= generation then verificationBusy = false; return end
        hs.http.asyncGet(URL, nil, function(code, body)
            verificationBusy = false
            if focusFlash or id ~= generation or not options.verifyState or code ~= 200 then return end
            local info = safe(function() return hs.json.decode(body) end, nil)
            local l = type(info) == "table" and info.lights and info.lights[1]
            if type(l) ~= "table" then return end
            local on = l.on == 1 or l.on == true
            if on ~= lastOn or (lastOn and (l.brightness ~= BRIGHTNESS
                or math.abs((tonumber(l.temperature) or -1000) - mired(lastK)) > 1)) then
                log("Restoring automatic light profile")
                refresh(true)
            end
        end)
    end
    if options.deviceGuard then
        hs.http.asyncGet(BASE .. "accessory-info", nil, function(code, body)
            if id ~= generation or code ~= 200 then verificationBusy = false; return end
            local info = safe(function() return hs.json.decode(body) end,nil)
            if type(info) ~= "table" or info.serialNumber ~= EXPECTED_SERIAL then
                verificationBusy = false
                return
            end
            verifyRead()
        end)
    else
        verifyRead()
    end
end

local function systemEvent(event)
    if event == watcher.screensDidLock then
        locked = true
    elseif event == watcher.systemWillSleep then
        sleeping = true
    elseif event == watcher.screensDidSleep then
        displayAsleep = true
    elseif event == watcher.systemWillPowerOff then
        inactive = true
    elseif event == watcher.sessionDidResignActive then
        inactive = true
    elseif event == watcher.systemDidWake then
        sleeping, displayAsleep = false, false
        local known = safe(sessionLocked, nil)
        if known ~= nil then locked = known end
    elseif event == watcher.screensDidWake then
        displayAsleep = false
    elseif event == watcher.screensDidUnlock then
        locked, sleeping, displayAsleep, inactive = false, false, false, false
        manual = nil
    elseif event == watcher.sessionDidBecomeActive then
        inactive = false
    else return end
    refresh(false, 2)
end

local function preset(name, k)
    manual = {name=name, k=k}
    refresh()
end
local function toggle()
    elgatoManualOff = not elgatoManualOff
    hs.settings.set(elgatoOffKey, elgatoManualOff)
    refresh()
    hs.alert.show(elgatoManualOff and "Elgato manually off" or "Elgato automatic control restored")
end
local function auto()
    manual = nil
    refresh()
end
local function adjust(delta)
    if cameraOn or meetingApp or os.time() < cameraGraceUntil then
        hs.alert.show("Meeting lighting locked at " .. MEETING_K .. "K")
        return
    end
    preset("Manual temperature", clamp(lastK + delta, 2900, 7000))
end
local function toggleOption(k)
    if k == "weather" and not WEATHER_URL then
        hs.alert.show("Set WEATHER_LAT and WEATHER_LON in desk-light.lua, then reload")
        return
    end
    if k == "deviceGuard" and EXPECTED_SERIAL == "" then
        hs.alert.show("Set EXPECTED_SERIAL in desk-light.lua, then reload")
        return
    end
    save(k, not options[k])
    if k == "weather" and options.weather then fetchWeather() end
    if k == "deviceGuard" then
        if options.deviceGuard then save("homeSSID", "") end
        refresh(true); return
    end
    refresh()
end
-- Each phase starts with the usual guarded request. Count only acknowledged
-- off/on pairs, hold each phase for at least one second, and restore automatic
-- lighting if the connection fails or the session becomes ineligible.
local function stopFocusFlash()
    if not focusFlash then return end
    focusFlash = nil
    refresh()
end
local function startFocusFlash()
    focusFlash = {phase="off", completed=0, heldSince=nil, deadline=os.time()+90}
    refresh()
end
local function tickFocusFlash(now)
    local f = focusFlash
    if not f then return end
    if now >= f.deadline then
        log("Focus flashes timed out; restoring normal lighting")
        stopFocusFlash()
        return
    end
    local expected = f.phase == "on" and ("on:" .. mired(lastK)) or "off"
    if confirmedKey ~= expected or lastKey ~= expected then
        f.heldSince = nil
        return
    end
    if not f.heldSince then f.heldSince = now; return end
    if now - f.heldSince < 1 then return end
    f.heldSince = nil
    if f.phase == "off" then
        f.phase = "on"
    else
        f.completed = f.completed + 1
        if f.completed >= 5 then
            stopFocusFlash()
            return
        end
        f.phase = "off"
    end
    refresh()
end
local function startPomodoro(minutes)
    stopFocusFlash()
    pomodoroEnd = os.time() + minutes*60
    updateMenu()
    hs.alert.show("Focus timer: " .. minutes .. " minutes")
end
local function customPomodoro()
    local button, input = hs.dialog.textPrompt(
        "Custom focus timer", "Enter a duration in whole minutes (1–10080):",
        "25", "Start", "Cancel")
    if button ~= "Start" then return end
    local minutes = tonumber((input or ""):match("^%s*(%d+)%s*$"))
    if not minutes or minutes < 1 or minutes > 10080 then
        hs.alert.show("Enter a whole number from 1 to 10080 minutes", 4)
        return
    end
    startPomodoro(minutes)
end
local function cancelPomodoro()
    pomodoroEnd = nil
    stopFocusFlash()
    updateMenu()
end
local function reminder(minutes)
    reminderEnd = os.time() + minutes*60
    hs.alert.show("Meeting reminder set for " .. minutes .. " minutes")
end
local function timerCheck()
    local now = os.time()
    if not locked and not sleeping and not displayAsleep and not inactive then
        if pomodoroEnd and now >= pomodoroEnd then
            pomodoroEnd = nil
            updateMenu()
            hs.alert.show("Time for a short break", 4)
            startFocusFlash()
        end
        if reminderEnd and now >= reminderEnd then
            reminderEnd = nil
            hs.alert.show("Meeting reminder", 4)
        end
    end
    tickFocusFlash(now)
end
local function toggleShapes()
    if not shapesBase or not shapes.token or shapes.authFailed then return end
    shapes.manualOff = not shapes.manualOff
    hs.settings.set(shapesOffKey, shapes.manualOff)
    refresh() -- normal Elgato state remains unchanged
    if shapes.manualOff then
        hs.alert.show("Nanoleaf manually off")
    else
        hs.alert.show("Nanoleaf automatic control restored")
    end
end
-- Label only hotkeys that Hammerspoon successfully registered. These
-- are the existing global Ctrl+Option shortcuts, not Command-key equivalents.
local boundShortcuts = {}
local shortcutGlyphs = {left="←", right="→"}
local function shortcutLabel(title, key)
    if not boundShortcuts[key] then return title end
    return title .. "    ⌃⌥" .. (shortcutGlyphs[key] or key)
end
local function menuItem(title, fn, checked)
    return {title=title, fn=fn, checked=checked}
end
local function buildMenu()
    local status = confirmedKey and confirmedKey == lastKey and "Applied" or "Pending / retrying"
    if lastMode == "Away from home Wi-Fi" then status = "Network restriction active" end
    local items = {
        {title=lastMode .. (lastOn and (" • " .. BRIGHTNESS .. "% • " .. lastK .. "K") or " • OFF"), disabled=true},
        {title="Elgato: " .. status .. (elgatoManualOff and " • Manual off" or "") .. " • " .. IP, disabled=true},
        menuItem(shortcutLabel(elgatoManualOff and "Turn Elgato Key Light on (automatic)" or "Turn Elgato Key Light off", "L"), toggle),
        {title="Nanoleaf Shapes: " .. shapes.status .. (shapes.manualOff and " • Manual off" or ""), disabled=true},
        {title=shortcutLabel(shapes.manualOff and "Turn Nanoleaf Shapes on (automatic)" or "Turn Nanoleaf Shapes off", "S"),
         fn=toggleShapes, disabled=not shapesBase or not shapes.token or shapes.authFailed},
        menuItem("Pair Nanoleaf Shapes…", pairShapes),
        {title="-"},
        menuItem(shortcutLabel("Automatic schedule", "A"), auto, manual == nil),
        menuItem(shortcutLabel("Meeting / daylight · " .. MEETING_K .. "K", "M"), function() preset("Manual meeting", MEETING_K) end),
        menuItem(shortcutLabel("Focus · " .. FOCUS_K .. "K", "F"), function() preset("Manual focus", FOCUS_K) end),
        menuItem("Relax · " .. EVENING_K .. "K", function() preset("Manual relax", EVENING_K) end),
        menuItem(shortcutLabel("Night · " .. NIGHT_K .. "K", "N"), function() preset("Manual night", NIGHT_K) end),
        {title="Temperature", menu={
            menuItem(shortcutLabel("Cooler (+250K)", "right"), function() adjust(250) end),
            menuItem(shortcutLabel("Warmer (−250K)", "left"), function() adjust(-250) end),
            menuItem("5600K daylight", function() preset("Manual daylight", 5600) end),
            menuItem("6000K cool daylight", function() preset("Manual cool", 6000) end),
        }},
        {title="-"},
        {title="Automation", menu={
            menuItem("Meeting app foreground detection", function() toggleOption("appMode") end, options.appMode),
            menuItem("Turn off after " .. math.floor(IDLE_SECONDS/60) .. " minutes idle", function() toggleOption("idleOff") end, options.idleOff),
            menuItem("Require matching display", function() toggleOption("displayOnly") end, options.displayOnly),
            menuItem("Require AC power", function() toggleOption("acOnly") end, options.acOnly),
            menuItem("Verify my Key Light identity (Ethernet / Wi-Fi)", function() toggleOption("deviceGuard") end, options.deviceGuard),
            menuItem("Restore configured brightness / profile", function() toggleOption("verifyState") end, options.verifyState),
            menuItem("Restrict to current Wi-Fi (optional)", function()
                local network=ssid()
                if network=="" then hs.alert.show("No Wi-Fi SSID; leave unrestricted for Ethernet")
                else save("deviceGuard", false); save("homeSSID", network); refresh(true) end
            end, options.homeSSID ~= ""),
            menuItem("Clear Wi-Fi restriction", function() save("homeSSID",""); refresh(true) end),
            menuItem("Weather & sunset (Open-Meteo)", function() toggleOption("weather") end, options.weather),
        }},
        {title="Focus timer" .. (focusRemaining() and (" · " .. focusRemaining()) or ""), menu={
            menuItem("25 minutes", function() startPomodoro(25) end),
            menuItem("50 minutes", function() startPomodoro(50) end),
            menuItem("Custom duration…", customPomodoro),
            menuItem("Cancel focus timer", cancelPomodoro),
        }},
        {title="Meeting reminders", menu={
            menuItem("In 5 minutes", function() reminder(5) end),
            menuItem("In 10 minutes", function() reminder(10) end),
            menuItem("Cancel reminder", function() reminderEnd=nil end),
        }},
        menuItem("Retry / reapply settings", function() refresh(true) end),
        menuItem("Reload Hammerspoon", function() hs.reload() end),
    }
    return items
end
if menu then menu:setMenu(buildMenu) end

local mods = {"ctrl","alt"}
local function bind(key, action)
    if not HOTKEYS then return end
    local ok, hotkey = pcall(function() return hs.hotkey.bind(mods,key,action) end)
    if ok and hotkey then
        boundShortcuts[key] = hotkey -- keep a reference and show the binding
    else
        log("Hotkey " .. key .. " could not be registered")
    end
end
bind("L", toggle)
if shapesBase then bind("S", toggleShapes) end
bind("M", function() preset("Manual meeting", MEETING_K) end)
bind("F", function() preset("Manual focus",FOCUS_K) end)
bind("N", function() preset("Manual night",NIGHT_K) end)
bind("A", auto)
bind("right", function() adjust(250) end)
bind("left", function() adjust(-250) end)
-- Brightness remains fixed at the value in the settings block.

-- Device property events reduce camera-to-light latency; polling remains the
-- fallback if a camera/driver does not expose a property watcher.
local shapesCameraWatchers = {}
local function syncShapesCameraWatchers()
    if not shapesBase then return end
    local cameras=safe(function() return hs.camera.allCameras() end,{})
    local seen={}
    for _,cam in ipairs(cameras) do
        local uid=safe(function() return cam:uid() end,nil)
        if uid then
            seen[uid]=true
            if not shapesCameraWatchers[uid] then
                local ok=pcall(function()
                    cam:setPropertyWatcherCallback(function() refresh() end)
                    cam:startPropertyWatcher()
                end)
                if ok then shapesCameraWatchers[uid]=cam end
            end
        end
    end
    for uid,cam in pairs(shapesCameraWatchers) do
        if not seen[uid] then
            pcall(function() cam:stopPropertyWatcher() end)
            shapesCameraWatchers[uid]=nil
        end
    end
end
syncShapesCameraWatchers()
deskLightShapesCameraTimer = hs.timer.doEvery(10, syncShapesCameraWatchers)

-- Keep persistent references to watchers/timers.
deskLightWatcher = watcher.new(systemEvent)
deskLightWatcher:start()
deskLightTimer = hs.timer.doEvery(POLL, function()
    -- Fallback for missed unlock events, but never bypass explicit sleep flags.
    local known = safe(sessionLocked, nil)
    if known ~= nil and not sleeping and not displayAsleep and not inactive then
        if locked and not known then manual = nil end
        locked = known
    end
    refresh()
end)
-- Update the countdown and advance confirmed flash phases once per second.
deskLightFocusTimer = hs.timer.doEvery(1, function()
    timerCheck()
    if pomodoroEnd then updateMenu() end
end)
deskLightWeatherTimer = hs.timer.doEvery(30*60, fetchWeather)
deskLightVerifyTimer = hs.timer.doEvery(60, verifyState)
deskLightMenu = menu
if options.weather then fetchWeather() end
refresh(true, 2)
hs.alert.show("Desk Light active • " .. BRIGHTNESS .. "% brightness")
