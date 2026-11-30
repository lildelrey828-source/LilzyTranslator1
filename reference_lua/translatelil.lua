
script_name("Groq Translator")
script_author("Lilzy")
script_version("2.0")

require "lib.moonloader"

local imgui = require "mimgui"
local new = imgui.new
local ffi = require "ffi"
local sampev = require "samp.events"
local inicfg = require "inicfg"
local core = require "translatelil_core"

local https = require "ssl.https"
local ltn12 = require "ltn12"
local json = require "cjson"

https.TIMEOUT = 12

-- =========================================
-- CONFIGURATION
-- =========================================

local cfg = inicfg.load({
    settings = {
        apikey = "",
        provider = "free",
        preset = 2,
        enabled = 1,
        mood = 0,
        autocopy = 1,
        incoming = 1
    },
    player_filter = {
        count = 0,
        player_1 = "",
        player_2 = "",
        player_3 = "",
        hud_x = -1,
        hud_y = -1
    }
}, "translator")

if not cfg or not cfg.settings then
    cfg = {
        settings = {
            apikey = "",
            provider = "free",
            preset = 2,
            enabled = 1,
            mood = 0,
            autocopy = 1,
            incoming = 1
        },
        player_filter = {
            count = 0,
            player_1 = "",
            player_2 = "",
            player_3 = "",
            hud_x = -1,
            hud_y = -1
        }
    }
end

-- Keep older CFG files compatible with the new player filter.
if not cfg.player_filter then cfg.player_filter = {} end
cfg.player_filter.count = tonumber(cfg.player_filter.count) or 0
for i = 1, 3 do
    local key = "player_" .. i
    cfg.player_filter[key] = tostring(cfg.player_filter[key] or "")
end
cfg.player_filter.hud_x = tonumber(cfg.player_filter.hud_x) or -1
cfg.player_filter.hud_y = tonumber(cfg.player_filter.hud_y) or -1

local function saveConfig()
    inicfg.save(cfg, "translator")
end

local function getLockedPlayers()
    local result = {}
    for i = 1, 3 do
        local name = tostring(cfg.player_filter["player_" .. i] or "")
        if name ~= "" then
            result[#result + 1] = name
        end
    end
    return result
end

local function saveLockedPlayers(names)
    for i = 1, 3 do
        cfg.player_filter["player_" .. i] = names[i] or ""
    end
    cfg.player_filter.count = #names
    saveConfig()
end

local function isPlayerLocked(name)
    local wanted = tostring(name or ""):lower()
    if wanted == "" then return false end

    for i = 1, 3 do
        local saved = tostring(cfg.player_filter["player_" .. i] or "")
        if saved ~= "" and saved:lower() == wanted then
            return true
        end
    end
    return false
end

-- =========================================
-- GUI STATE
-- =========================================

local showMenu = new.bool(false)

local enabled = new.bool(cfg.settings.enabled == 1)
local autocopy = new.bool(cfg.settings.autocopy == 1)
local incoming = new.bool(cfg.settings.incoming == 1)

local currentPreset = new.int(cfg.settings.preset or 2)

local apiBuffer = new.char[256]()
local translatedText = new.char[2048]()

local ffiCopy = function(buffer, value)
    ffi.fill(buffer, ffi.sizeof(buffer))
    ffi.copy(buffer, tostring(value or ""))
end

ffiCopy(apiBuffer, cfg.settings.apikey)

local currentPage = 0
local apiStatus = "NOT CONFIGURED"
local apiChecking = false
local translationBusy = false

local selectedChat = -1
local chatlog = {}

-- Separate live incoming HUD (starts hidden every login)
local chatLogOpen = new.bool(false)
local incomingLog = {}
local incomingQueue = {}
local incomingWorkerRunning = false
local incomingAutoScroll = false
local incomingLastRequest = {}
local resultStatus = "Ready"

-- =========================================
-- PROVIDER
-- =========================================

local provider = cfg.settings.provider or "free"

local function getProviderName()
    if provider == "groq" then
        return "GROQ AI"
    end

    return "FREE TRANSLATOR"
end

local function getApiStatus()
    if provider == "free" then
        return "FREE MODE"
    end

    if cfg.settings.apikey == "" then
        return "API KEY REQUIRED"
    end

    return apiStatus
end

-- =========================================
-- PRESETS
-- =========================================

local currentMood = new.int(cfg.settings.mood or 0)

local moodItems = {
    "Neutral",
    "Friendly",
    "Aggressive",
    "Sarcastic",
    "Playful",
    "Cold",
    "Professional",
    "Romantic"
}

local moodModes = {
    "neutral",
    "friendly",
    "aggressive",
    "sarcastic",
    "playful",
    "cold",
    "professional",
    "romantic"
}

local function getMood()
    return moodItems[currentMood[0] + 1] or "Neutral"
end

local presetItems = {
    "Formal",
    "Casual",
    "Los Angeles",
    "Latino",
    "Bay Area",
    "Chicago",
    "New York",
    "Atlanta",
    "Houston",
    "Miami",
    "British Urban",
    "Asian-American"
}

local mode = {
    "formal",
    "casual",
    "los_angeles",
    "latino",
    "bay_area",
    "chicago",
    "new_york",
    "atlanta",
    "houston",
    "miami",
    "british_urban",
    "asian_american"
}

local descriptions = {
    "Clean professional English",
    "Everyday casual conversation",
    "West Coast street language",
    "Chicano street expressions",
    "Northern California slang",
    "Chicago street expressions",
    "New York street language",
    "Atlanta urban slang",
    "Houston street expressions",
    "Miami street language",
    "London urban English",
    "Asian-American casual slang"
}

local function getPreset()
    local index = currentPreset[0] + 1
    return presetItems[index] or "Casual"
end

-- =========================================
-- CLIPBOARD
-- =========================================

local clipboardOK, clipboard = pcall(require, "clipboard")

local function copyText(text)
    if clipboardOK then
        pcall(function()
            clipboard.settext(text)
        end)
    elseif copyToClipboard then
        pcall(copyToClipboard, text)
    end
end

-- =========================================
-- FREE TRANSLATOR
-- MyMemory API
-- =========================================

local function urlEncode(str)
    return tostring(str):gsub("([^%w%-_%.~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
end

local function cleanTranslation(str)
    str = tostring(str or "")

    str = str:gsub("&quot;", '"')
    str = str:gsub("&#39;", "'")
    str = str:gsub("&amp;", "&")
    str = str:gsub("&lt;", "<")
    str = str:gsub("&gt;", ">")

    str = str:gsub("%s+", " ")
    str = str:gsub("^%s+", "")
    str = str:gsub("%s+$", "")

    return str
end


local function freeTranslate(text, from, to, callback, silent)
    if translationBusy then
        if not silent then
            sampAddChatMessage("{FFAA00}[Translator] Please wait...", -1)
        elseif callback then
            callback(nil)
        end
        return
    end

    translationBusy = true

    lua_thread.create(function()
        local response = {}

        local url =
            "https://api.mymemory.translated.net/get?q="
            .. urlEncode(text)
            .. "&langpair="
            .. from
            .. "%7C"
            .. to

        local ok, success, code = pcall(function()
            return https.request {
                url = url,
                method = "GET",
                sink = ltn12.sink.table(response)
            }
        end)

        translationBusy = false

        if not ok or not success or tonumber(code) ~= 200 then
            resultStatus = "Translation failed"
            if not silent then
                sampAddChatMessage(
                    "{FF5555}[Translator] Free API unavailable. HTTP: "
                    .. tostring(ok and code or success), -1
                )
                sampAddChatMessage(
                    "{FFAA00}[Free API] " .. table.concat(response):sub(1, 200), -1
                )
            end
            if callback then callback(nil) end
            return
        end

        local decodedOK, data = pcall(function()
            return json.decode(table.concat(response))
        end)

        if not decodedOK
            or not data
            or not data.responseData
            or not data.responseData.translatedText then

            if not silent then
                sampAddChatMessage("{FF5555}[Translator] Invalid response.", -1)
            end
            if callback then callback(nil) end
            return
        end

        local result = cleanTranslation(
            data.responseData.translatedText
        )

        resultStatus = "Translation completed"

        if callback then
            callback(result)
        end
    end)
end


-- =========================================
-- GROQ CONNECTION TEST
-- =========================================


local function testGroq()
    local key = ffi.string(apiBuffer)

    if key == "" then
        apiStatus = "API KEY REQUIRED"
        return
    end

    if apiChecking then return end

    apiChecking = true
    apiStatus = "CONNECTING..."

    lua_thread.create(function()
        local response = {}

        local ok, success, code = pcall(function()
            return https.request {
                url = "https://api.groq.com/openai/v1/models",
                method = "GET",
                headers = {
                    ["Authorization"] = "Bearer " .. key,
                    ["Content-Type"] = "application/json"
                },
                sink = ltn12.sink.table(response)
            }
        end)

        apiChecking = false

        if ok and success and tonumber(code) == 200 then
            apiStatus = "CONNECTED"

            sampAddChatMessage(
                "{66FF99}[Translator] Groq connected!",
                -1
            )
        else
            apiStatus = "CONNECTION FAILED"

            sampAddChatMessage(
                "{FF5555}[Translator] HTTP: "
                .. tostring(ok and code or success),
                -1
            )

            sampAddChatMessage(
                "{FFAA00}[Groq Response] "
                .. table.concat(response):sub(1, 250),
                -1
            )
        end
    end)
end


-- =========================================
-- TRANSLATION COMMAND
-- =========================================

local function translateText(text)

    if not enabled[0] then
        sampAddChatMessage(
            "{FF5555}[Translator] Translator disabled.",
            -1
        )
        return
    end

    if text == "" then return end

    if provider == "groq" then

        if cfg.settings.apikey == "" then
            sampAddChatMessage(
                "{FF5555}[Translator] Set API Key first.",
                -1
            )
            return
        end

        core.translateCommand(
    text,
    mode[currentPreset[0] + 1],
    moodModes[currentMood[0] + 1]
)

        return
    end

    local prefix = ""
    local input = text

    if input:lower():find("^/me%s+") then
        prefix = "/me "
        input = input:gsub("^/me%s+", "")
    elseif input:lower():find("^/do%s+") then
        prefix = "/do "
        input = input:gsub("^/do%s+", "")
    end

    freeTranslate(input, "id", "en", function(result)

    local finalText = prefix .. result

    if autocopy[0] then
        copyText(finalText)
    else
        sampSendChat(finalText)
    end

end)
end

local function translateIncoming(text, callback)

    if provider == "groq" then

        lua_thread.create(function()
            local ok, result = pcall(function()
                return core.translateIncoming(text)
            end)

            if callback then
                callback(ok and result or nil)
            end
        end)

    else

        freeTranslate(text, "en", "id", callback, true)

    end

end

-- =========================================
-- THEME
-- SOLID DARK EMERALD
-- =========================================

local C = {
    background = imgui.ImVec4(0.055, 0.070, 0.065, 1.0),
    sidebar = imgui.ImVec4(0.075, 0.095, 0.085, 1.0),
    panel = imgui.ImVec4(0.105, 0.130, 0.115, 1.0),
    panel2 = imgui.ImVec4(0.135, 0.165, 0.145, 1.0),

    emerald = imgui.ImVec4(0.20, 0.78, 0.48, 1.0),
    emeraldHover = imgui.ImVec4(0.25, 0.88, 0.55, 1.0),
    emeraldActive = imgui.ImVec4(0.12, 0.58, 0.35, 1.0),

    white = imgui.ImVec4(0.91, 0.95, 0.92, 1.0),
    muted = imgui.ImVec4(0.53, 0.61, 0.56, 1.0),
    border = imgui.ImVec4(0.19, 0.25, 0.21, 1.0),

    red = imgui.ImVec4(0.90, 0.30, 0.30, 1.0)
}

local function pushTheme()
    imgui.PushStyleColor(imgui.Col.WindowBg, C.background)
    imgui.PushStyleColor(imgui.Col.Border, C.border)

    imgui.PushStyleColor(imgui.Col.Text, C.white)
    imgui.PushStyleColor(imgui.Col.TextDisabled, C.muted)

    imgui.PushStyleColor(imgui.Col.FrameBg, C.panel)
    imgui.PushStyleColor(imgui.Col.FrameBgHovered, C.panel2)
    imgui.PushStyleColor(imgui.Col.FrameBgActive, C.panel2)

    imgui.PushStyleColor(imgui.Col.Button, C.panel)
    imgui.PushStyleColor(imgui.Col.ButtonHovered, C.emeraldActive)
    imgui.PushStyleColor(imgui.Col.ButtonActive, C.emerald)

    imgui.PushStyleColor(imgui.Col.Header, C.panel)
    imgui.PushStyleColor(imgui.Col.HeaderHovered, C.emeraldActive)
    imgui.PushStyleColor(imgui.Col.HeaderActive, C.emerald)

    imgui.PushStyleColor(imgui.Col.CheckMark, C.emerald)
end

local function popTheme()
    imgui.PopStyleColor(14)
end

-- =========================================
-- UI HELPERS
-- =========================================

local function title(text)
    imgui.Text(text)
    imgui.Separator()
end

local function muted(text)
    imgui.TextDisabled(text)
end

local function card(label, value, description)

    imgui.BeginChild(
        "##card" .. label,
        imgui.ImVec2(0, 91),
        true
    )

    muted(label)
    imgui.Spacing()

    imgui.Text(value)
    muted(description)

    imgui.EndChild()

end

local function navButton(label, page)

    local active = currentPage == page

    if active then
        imgui.PushStyleColor(
            imgui.Col.Button,
            C.emeraldActive
        )
    end

    if imgui.Button(
        label,
        imgui.ImVec2(155, 37)
    ) then
        currentPage = page
    end

    if active then
        imgui.PopStyleColor()
    end

end

-- =========================================
-- DASHBOARD
-- =========================================

local function drawDashboard()

    title("DASHBOARD OVERVIEW")

    muted("Welcome to Lilzy Translator Control Center.")

    imgui.Spacing()

    imgui.Columns(2, "dashboardCards", false)

    card(
        "TRANSLATOR",
        enabled[0] and "ACTIVE" or "DISABLED",
        "Translation engine"
    )

    imgui.NextColumn()

    card(
        "PROVIDER",
        getProviderName(),
        "Current translation provider"
    )

    imgui.NextColumn()

    card(
        "API STATUS",
        getApiStatus(),
        "Connection information"
    )

    imgui.NextColumn()

    card(
        "ACTIVE STYLE",
        getPreset(),
        "Selected language style"
    )

    imgui.Columns(1)

    imgui.Spacing()
    title("QUICK ACTIONS")

    if imgui.Button(
        "LANGUAGE STYLES",
        imgui.ImVec2(160, 35)
    ) then
        currentPage = 2
    end

    imgui.SameLine()

    if imgui.Button(
        "API SETTINGS",
        imgui.ImVec2(145, 35)
    ) then
        currentPage = 1
    end

    imgui.SameLine()

    if imgui.Button(
        "CHATLOG",
        imgui.ImVec2(110, 35)
    ) then
        currentPage = 5
    end

    imgui.Spacing()

    muted("SYSTEM INFORMATION")
    muted("Version: 2.0")
    muted("Developer: Lilzy")
    muted("Framework: MoonLoader + mimgui")

end


-- =========================================
-- API SETTINGS
-- =========================================

local function drawAPI()

    title("API CONFIGURATION")
    muted("Configure your translation provider.")

    imgui.Spacing()

    -- FREE TRANSLATOR
    if imgui.Button(
        provider == "free" and "[ SELECTED ] FREE TRANSLATOR" or "FREE TRANSLATOR",
        imgui.ImVec2(-1, 38)
    ) then
        provider = "free"
        cfg.settings.provider = provider
        saveConfig()
    end

    muted("No Groq API key required.")
    muted("Uses MyMemory online translation service.")

    imgui.Spacing()

    -- GROQ AI
    if imgui.Button(
        provider == "groq" and "[ SELECTED ] GROQ AI" or "GROQ AI",
        imgui.ImVec2(-1, 38)
    ) then
        provider = "groq"
        cfg.settings.provider = provider
        saveConfig()
    end

    muted("Uses your personal Groq API key.")
    muted("Supports AI translation styles.")

    imgui.Spacing()
    title("GROQ API KEY")

    imgui.PushItemWidth(-1)

    imgui.InputText(
        "##apikey",
        apiBuffer,
        ffi.sizeof(apiBuffer),
        imgui.InputTextFlags.Password
    )

    imgui.PopItemWidth()

    imgui.Spacing()

    if imgui.Button("SAVE API KEY", imgui.ImVec2(145, 37)) then
        cfg.settings.apikey = ffi.string(apiBuffer)
        saveConfig()
        core.setKey(cfg.settings.apikey)

        apiStatus = cfg.settings.apikey ~= ""
            and "NOT TESTED"
            or "API KEY REQUIRED"

        sampAddChatMessage(
            "{66FF99}[Translator] API Key saved.",
            -1
        )
    end

    imgui.SameLine()

    if imgui.Button("TEST CONNECTION", imgui.ImVec2(160, 37)) then
        testGroq()
    end

    imgui.SameLine()

    if imgui.Button("CLEAR", imgui.ImVec2(85, 37)) then
        ffiCopy(apiBuffer, "")
        cfg.settings.apikey = ""
        saveConfig()
        core.setKey("")
        apiStatus = "API KEY REQUIRED"
    end

    imgui.Spacing()
    title("CONNECTION STATUS")

    imgui.Text("Provider: " .. getProviderName())
    imgui.Text("Status: " .. getApiStatus())

end


-- =========================================
-- LANGUAGE STYLES
-- =========================================

local function drawStyles()

    title("LANGUAGE STYLE LIBRARY")

    muted("Choose your preferred English style.")
    muted("Current: " .. getPreset())

    imgui.Spacing()

    for i, name in ipairs(presetItems) do

        local active = currentPreset[0] == i - 1

        if active then
            imgui.PushStyleColor(
                imgui.Col.Header,
                C.emeraldActive
            )
        end

        if imgui.Selectable(
            name .. "##style" .. i,
            active,
            0,
            imgui.ImVec2(0, 34)
        ) then

            currentPreset[0] = i - 1
            cfg.settings.preset = i - 1

            saveConfig()

        end

        if active then
            imgui.PopStyleColor()
        end

        muted("    " .. descriptions[i])

        imgui.Spacing()

    end

end

-- =========================================
-- MOOD SETTINGS
-- =========================================

local function drawMood()

    title("TRANSLATION MOOD")

    muted("Choose the emotional tone of your translation.")
    muted("Current Mood: " .. getMood())

    imgui.Spacing()

    for i, name in ipairs(moodItems) do

        local active = currentMood[0] == i - 1

        if imgui.Selectable(
            name .. "##mood" .. i,
            active,
            0,
            imgui.ImVec2(0, 38)
        ) then

            currentMood[0] = i - 1
            cfg.settings.mood = i - 1
            saveConfig()

        end

    end

end

-- =========================================
-- TRANSLATOR SETTINGS
-- =========================================

local function drawSettings()

    title("TRANSLATOR SETTINGS")

    muted("Customize translator behavior.")

    imgui.Spacing()

    if imgui.Checkbox("Enable Translator", enabled) then
        cfg.settings.enabled = enabled[0] and 1 or 0
        saveConfig()
    end

    if imgui.Checkbox("Auto Copy Translation", autocopy) then
        cfg.settings.autocopy = autocopy[0] and 1 or 0
        saveConfig()
    end

    if imgui.Checkbox("Enable Incoming Chat Translation", incoming) then
        cfg.settings.incoming = incoming[0] and 1 or 0
        saveConfig()
    end

    imgui.Spacing()
    title("CURRENT CONFIGURATION")

    imgui.Text("Provider: " .. getProviderName())
    imgui.Text("Style: " .. getPreset())
    imgui.Text("Mood: " .. getMood())
    imgui.Text("Auto Copy: " .. (autocopy[0] and "ON" or "OFF"))

end

-- =========================================
-- COMMANDS
-- =========================================

local function drawCommands()

    title("COMMAND CENTER")

    muted("Available translator commands.")

    imgui.Spacing()

    local commands = {
        {"/menu", "Open Translator Control Center"},
        {"/translator", "Open Translator Control Center"},
        {"/tr [text]", "Translate text"},
        {"/setkey [key]", "Set Groq API Key"},
        {"/chatlog", "Toggle incoming translation HUD"},
        {"/chatlogclear", "Clear incoming chat history"},
        {"/lock [player]", "Allow this player to be translated (max 3)"},
        {"/clearlock", "Remove all allowed players and pause incoming translation"},
        {"/reloadtl", "Reload translator script"}
    }

    for _, item in ipairs(commands) do

        imgui.BeginChild(
            "##command" .. item[1],
            imgui.ImVec2(0, 53),
            true
        )

        imgui.Text(item[1])
        muted(item[2])

        imgui.EndChild()

        imgui.Spacing()

    end

end

-- =========================================
-- CHATLOG
-- =========================================

local function drawChatlog()

    title("INCOMING CHATLOG")

    muted("Select a message to translate.")

    imgui.BeginChild(
        "##chatlist",
        imgui.ImVec2(0, 205),
        true
    )

    for i, msg in ipairs(chatlog) do

        if imgui.Selectable(
            msg .. "##msg" .. i,
            selectedChat == i
        ) then
            selectedChat = i
        end

    end

    imgui.EndChild()

    imgui.Spacing()

    if selectedChat > 0 and chatlog[selectedChat] then

        if imgui.Button(
            "TRANSLATE SELECTED",
            imgui.ImVec2(190, 36)
        ) then

            translateIncoming(
                chatlog[selectedChat],
                function(result)

                    if result then
                        ffiCopy(translatedText, result)
                    end

                end
            )

        end

        imgui.Spacing()

        imgui.InputTextMultiline(
            "##result",
            translatedText,
            ffi.sizeof(translatedText),
            imgui.ImVec2(-1, 100)
        )

        if imgui.Button(
            "COPY RESULT",
            imgui.ImVec2(140, 34)
        ) then
            copyText(ffi.string(translatedText))
        end

    end

end

-- =========================================
-- LIVE INCOMING CHATLOG HUD
-- Transparent, text-only and draggable.
-- =========================================

local incomingHudPositionInitialized = false
local incomingHudWasDragging = false

local function drawIncomingHUD()
    local sw, sh = getScreenResolution()

    if not incomingHudPositionInitialized then
        local savedX = tonumber(cfg.player_filter.hud_x) or -1
        local savedY = tonumber(cfg.player_filter.hud_y) or -1

        if savedX < 0 or savedY < 0 then
            savedX = math.max(8, sw - 390)
            savedY = math.max(28, math.floor((sh - 300) / 2))
        end

        imgui.SetNextWindowPos(imgui.ImVec2(savedX, savedY), imgui.Cond.Always)
        incomingHudPositionInitialized = true
    end

    imgui.SetNextWindowSize(imgui.ImVec2(370, 300), imgui.Cond.FirstUseEver)
    imgui.SetNextWindowBgAlpha(0.18)

    local flags = imgui.WindowFlags.NoTitleBar
        + imgui.WindowFlags.NoResize
        + imgui.WindowFlags.NoCollapse

    imgui.PushStyleColor(
        imgui.Col.WindowBg,
        imgui.ImVec4(0.025, 0.018, 0.040, 0.18)
    )
    imgui.PushStyleColor(
        imgui.Col.Border,
        imgui.ImVec4(0.55, 0.42, 0.75, 0.18)
    )
    imgui.Begin("##LILZY_LIVE_CHATLOG", chatLogOpen, flags)

    imgui.TextDisabled("LIVE TRANSLATOR  /  DRAG TO MOVE")
    imgui.SameLine()
    imgui.TextDisabled(tostring(#incomingLog))

    imgui.Separator()

    if #incomingLog == 0 then
        imgui.TextDisabled("Waiting for locked player chat...")
    else
        local first = math.max(1, #incomingLog - 11)
        for i = first, #incomingLog do
            local item = incomingLog[i]

            imgui.PushTextWrapPos(0)
            imgui.TextColored(
                imgui.ImVec4(0.96, 0.96, 1.00, 1.00),
                tostring(item.player or "PLAYER") .. " says: " .. tostring(item.original or "")
            )
            imgui.PopTextWrapPos()

            local translatedLine
            if item.status == "translating" then
                translatedLine = "[TR] arti : translating..."
            elseif item.status == "failed" then
                translatedLine = "[TR] arti : unavailable"
            else
                translatedLine = "[TR] arti : " .. tostring(item.translated or "")
            end

            imgui.PushTextWrapPos(0)
            imgui.TextColored(
                imgui.ImVec4(0.76, 0.65, 1.00, 1.00),
                translatedLine
            )
            imgui.PopTextWrapPos()

            if i < #incomingLog then
                imgui.Separator()
            end
        end
    end

    -- Save the HUD position only after the user finishes dragging it.
    if imgui.IsMouseDragging(0) then
        incomingHudWasDragging = true
    end

    if incomingHudWasDragging and imgui.IsMouseReleased(0) then
        local pos = imgui.GetWindowPos()
        cfg.player_filter.hud_x = pos.x
        cfg.player_filter.hud_y = pos.y
        saveConfig()
        incomingHudWasDragging = false
    end

    imgui.End()
    imgui.PopStyleColor(2)
end

local incomingHudFrame = imgui.OnFrame(
    function()
        return chatLogOpen[0]
    end,
    function()
        pushTheme()
        drawIncomingHUD()
        popTheme()
    end
)

-- =========================================
-- ABOUT
-- =========================================

local function drawAbout()

    title("ABOUT LILZY TRANSLATOR")

    imgui.Spacing()

    imgui.Text("LILZY TRANSLATOR")
    imgui.Text("Version 2.0")
    imgui.Text("MoonLoader Edition")

    imgui.Separator()

    muted("Translation Control Center")
    muted("Powered by mimgui.")

    imgui.Spacing()

    title("FEATURES")

    imgui.BulletText("Multiple English language styles")
    imgui.BulletText("Free translation provider")
    imgui.BulletText("Optional Groq AI provider")
    imgui.BulletText("Clipboard integration")
    imgui.BulletText("Incoming chat translation")
    imgui.BulletText("Customizable settings")

end

-- =========================================
-- MAIN MENU FRAME
-- =========================================

local menuFrame = imgui.OnFrame(
    function()
        return showMenu[0]
    end,

    function()

        pushTheme()

        imgui.SetNextWindowSize(
            imgui.ImVec2(760, 520),
            imgui.Cond.FirstUseEver
        )

        local flags =
            imgui.WindowFlags.NoCollapse

        imgui.Begin(
            "LILZY TRANSLATOR CONTROL CENTER",
            showMenu,
            flags
        )

        -- HEADER

        imgui.BeginChild(
            "##header",
            imgui.ImVec2(0, 58),
            true
        )

        imgui.Text("LILZY TRANSLATOR")

        muted(
            "CONTROL CENTER  /  VERSION 2.0"
        )

        imgui.SameLine(490)

        imgui.Text(
            enabled[0] and "[ ACTIVE ]" or "[ DISABLED ]"
        )

        imgui.EndChild()

        imgui.Spacing()

        -- SIDEBAR

        imgui.BeginChild(
            "##sidebar",
            imgui.ImVec2(175, 0),
            true
        )

        imgui.Text("NAVIGATION")
        imgui.Separator()
        imgui.Spacing()

        navButton("Dashboard", 0)
        navButton("API Settings", 1)
        navButton("Language Styles", 2)
        navButton("Mood", 7)
        navButton("Settings", 3)
        navButton("Commands", 4)
        navButton("ChatLog", 5)
        navButton("About", 6)

        imgui.Spacing()
        imgui.Separator()

        muted("PROVIDER")
        imgui.Text(getProviderName())

        muted("ACTIVE STYLE")
        imgui.Text(getPreset())

        imgui.EndChild()

        imgui.SameLine()

        -- CONTENT

        imgui.BeginChild(
            "##content",
            imgui.ImVec2(0, 0),
            true
        )

        if currentPage == 0 then
            drawDashboard()

        elseif currentPage == 1 then
            drawAPI()

        elseif currentPage == 2 then
            drawStyles()

        elseif currentPage == 3 then
            drawSettings()

        elseif currentPage == 4 then
            drawCommands()

        elseif currentPage == 5 then
            drawChatlog()

        elseif currentPage == 6 then
            drawAbout()
        
         
         elseif currentPage == 7 then
    drawMood()
         end
         
        imgui.EndChild()

        imgui.End()

        popTheme()

    end
)

menuFrame.LockPlayer = true
menuFrame.HideCursor = false

-- =========================================
-- INCOMING PLAYER CHAT FILTER + TRANSLATION QUEUE
-- Only messages containing the literal "says:" are processed.
-- =========================================

local function stripChatColors(value)
    return tostring(value or "")
        :gsub("{%x%x%x%x%x%x}", "")
        :gsub("%[%x%x%x%x%x%x%]", "")
        :gsub("^%s+", "")
        :gsub("%s+$", "")
end

local function processIncomingQueue()
    if incomingWorkerRunning then return end
    incomingWorkerRunning = true

    lua_thread.create(function()
        while #incomingQueue > 0 do
            local entry = table.remove(incomingQueue, 1)

            -- Avoid colliding with an outgoing Free API request.
            local waitStarted = os.clock()
            while translationBusy and (os.clock() - waitStarted) < 25 do
                wait(100)
            end

            local completed = false
            local function finish(result)
                if result and tostring(result) ~= "" then
                    entry.translated = cleanTranslation(result)
                    entry.status = "done"
                else
                    entry.status = "failed"
                end
                completed = true
                incomingAutoScroll = true
            end

            local ok = pcall(function()
                translateIncoming(entry.original, finish)
            end)
            if not ok then finish(nil) end

            local translateStarted = os.clock()
            while not completed and (os.clock() - translateStarted) < 25 do
                wait(100)
            end
            if not completed then finish(nil) end
        end

        incomingWorkerRunning = false
    end)
end

function sampev.onServerMessage(color, text)
    if not incoming[0] or type(text) ~= "string" then return end

    local markerStart, markerEnd = text:find("says:", 1, true)
    if not markerStart then return end

    local clean = stripChatColors(text)
    local cleanStart, cleanEnd = clean:find("says:", 1, true)
    if not cleanStart then return end

    local player = stripChatColors(clean:sub(1, cleanStart - 1))
    local message = stripChatColors(clean:sub(cleanEnd + 1))
    if message == "" then return end

    player = player:gsub("^%s+", ""):gsub("%s+$", "")
    if player == "" or not isPlayerLocked(player) then return end

    -- Keep bursts from filling the request queue or flooding the provider.
    local now = os.clock()
    local playerKey = player:lower()
    local lastRequest = incomingLastRequest[playerKey] or 0
    if now - lastRequest < 1.5 then return end
    if #incomingQueue >= 10 then return end
    incomingLastRequest[playerKey] = now

    local entry = {
        player = player,
        original = message,
        translated = "",
        status = "translating"
    }

    table.insert(incomingLog, entry)
    if #incomingLog > 60 then table.remove(incomingLog, 1) end

    -- Keep the existing Control Center ChatLog page populated with player lines only.
    table.insert(chatlog, entry.player .. ": " .. entry.original)
    if #chatlog > 100 then
        table.remove(chatlog, 1)
        if selectedChat > 1 then selectedChat = selectedChat - 1 end
    end

    incomingAutoScroll = true
    table.insert(incomingQueue, entry)
    processIncomingQueue()
end

-- =========================================
-- MAIN
-- =========================================

function main()

    while not isSampAvailable() do
        wait(100)
    end

    core.setKey(cfg.settings.apikey)

    sampRegisterChatCommand("menus", function()
        showMenu[0] = not showMenu[0]
    end)

    sampRegisterChatCommand("translator", function()
        showMenu[0] = not showMenu[0]
    end)

    sampRegisterChatCommand("chatlog", function()
        chatLogOpen[0] = not chatLogOpen[0]
    end)

    sampRegisterChatCommand("chatlogclear", function()
        incomingLog = {}
        chatlog = {}
        selectedChat = -1
    end)

    sampRegisterChatCommand("lock", function(param)
        local name = tostring(param or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if name == "" then
            sampAddChatMessage("{B58CFF}[Translator] Usage: /lock Player_Name", -1)
            return
        end

        if isPlayerLocked(name) then
            sampAddChatMessage("{FFCC66}[Translator] Player already locked: " .. name, -1)
            return
        end

        local names = getLockedPlayers()
        if #names >= 3 then
            sampAddChatMessage("{FF7777}[Translator] Lock limit reached (3 players). Use /clearlock first.", -1)
            return
        end

        names[#names + 1] = name
        saveLockedPlayers(names)
        sampAddChatMessage("{66FF99}[Translator] Locked: " .. name .. " (" .. tostring(#names) .. "/3)", -1)
    end)

    sampRegisterChatCommand("clearlock", function()
        saveLockedPlayers({})
        incomingQueue = {}
        incomingLastRequest = {}
        sampAddChatMessage("{66FF99}[Translator] All player locks cleared. Incoming translation is now paused.", -1)
    end)

    sampRegisterChatCommand("reloadtl", function()
        sampAddChatMessage(
            "{66FF99}[Translator] Reloading...",
            -1
        )

        thisScript():reload()
    end)

    sampRegisterChatCommand("setkey", function(key)

        if key == "" then
            currentPage = 1
            showMenu[0] = true
            return
        end

        cfg.settings.apikey = key

        ffiCopy(apiBuffer, key)

        core.setKey(key)

        saveConfig()

        sampAddChatMessage(
            "{66FF99}[Translator] API Key saved.",
            -1
        )

    end)

    sampRegisterChatCommand("tr", function(text)
        translateText(text)
    end)

    sampAddChatMessage(
        "{66FF99}[Translator] Control Center V2.0 Loaded. Use /menu",
        -1
    )

    wait(-1)

end
