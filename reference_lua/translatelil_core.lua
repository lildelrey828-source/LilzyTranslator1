local C0NLK38k=require("copas")local g=require"ssl.https"
g.TIMEOUT = 15
local Z7cUSR=require"ltn12"local Sw=require"cjson"
local ffi_ok, ffi = pcall(require, "ffi")
local ymK={}

-- PC MoonLoader clipboard (Windows Unicode clipboard).
function copyToClipboard(text)
    text = tostring(text or "")

    -- Prefer a clipboard module if one is installed.
    local clipboard_ok, clipboard = pcall(require, "clipboard")
    if clipboard_ok and type(clipboard.settext) == "function" then
        local ok = pcall(clipboard.settext, text)
        if ok then return true end
    end

    -- Fallback to MoonLoader's global clipboard function, if available.
    if type(setClipboardText) == "function" then
        local ok = pcall(setClipboardText, text)
        if ok then return true end
    end

    -- Native Windows fallback for MoonLoader/LuaJIT.
    if not ffi_ok then return false end

    local ok, copied = pcall(function()
        ffi.cdef[[
            typedef unsigned short LT_WCHAR;
            int __stdcall MultiByteToWideChar(
                unsigned int CodePage, unsigned long dwFlags,
                const char *lpMultiByteStr, int cbMultiByte,
                LT_WCHAR *lpWideCharStr, int cchWideChar
            );
            void *__stdcall GlobalAlloc(unsigned int uFlags, size_t dwBytes);
            void *__stdcall GlobalLock(void *hMem);
            int __stdcall GlobalUnlock(void *hMem);
            void *__stdcall GlobalFree(void *hMem);
            int __stdcall OpenClipboard(void *hWndNewOwner);
            int __stdcall EmptyClipboard(void);
            void *__stdcall SetClipboardData(unsigned int uFormat, void *hMem);
            int __stdcall CloseClipboard(void);
        ]]
        local kernel32 = ffi.load("kernel32")
        local user32 = ffi.load("user32")

        local needed = kernel32.MultiByteToWideChar(65001, 0, text, -1, nil, 0)
        if needed <= 0 then return false end

        local wide = ffi.new("LT_WCHAR[?]", needed)
        if kernel32.MultiByteToWideChar(65001, 0, text, -1, wide, needed) <= 0 then
            return false
        end

        local bytes = needed * ffi.sizeof("LT_WCHAR")
        local memory = kernel32.GlobalAlloc(0x0002, bytes) -- GMEM_MOVEABLE
        if memory == nil then return false end

        local pointer = kernel32.GlobalLock(memory)
        if pointer == nil then
            kernel32.GlobalFree(memory)
            return false
        end

        ffi.copy(pointer, wide, bytes)
        kernel32.GlobalUnlock(memory)

        if user32.OpenClipboard(nil) == 0 then
            kernel32.GlobalFree(memory)
            return false
        end

        if user32.EmptyClipboard() == 0 then
            user32.CloseClipboard()
            kernel32.GlobalFree(memory)
            return false
        end

        local result = user32.SetClipboardData(13, memory) -- CF_UNICODETEXT
        user32.CloseClipboard()

        if result == nil then
            kernel32.GlobalFree(memory)
            return false
        end

        -- Windows owns the memory after SetClipboardData succeeds.
        return true
    end)

    return ok and copied == true
end
local Av = ""
local activeProvider = "groq"
local geminiKey = ""
local cloudflareToken = ""
local cloudflareAccountId = ""
local EsP7nNn = 0
local RinTus = false

function ymK.setKey(value)
    Av = tostring(value or "")
end

function ymK.setProvider(name, key, accountId)
    activeProvider = tostring(name or "groq")
    if activeProvider == "gemini" then
        geminiKey = tostring(key or "")
    elseif activeProvider == "cloudflare" then
        cloudflareToken = tostring(key or "")
        cloudflareAccountId = tostring(accountId or "")
    else
        Av = tostring(key or "")
    end
end

local function hasCredentials()
    if activeProvider == "gemini" then
        return geminiKey ~= ""
    elseif activeProvider == "cloudflare" then
        return cloudflareToken ~= "" and cloudflareAccountId ~= ""
    elseif activeProvider == "groq" then
        return Av ~= ""
    end
    return false
end

local function requestText(prompt, temperature)
    local body, url, headers = nil, nil, {
        ["Content-Type"] = "application/json"
    }
    temperature = temperature or 0.4

    if activeProvider == "gemini" then
        url = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent"
        headers["x-goog-api-key"] = geminiKey
        body = Sw.encode({
            contents = {{ role = "user", parts = {{ text = prompt }} }},
            generationConfig = { temperature = temperature }
        })
    elseif activeProvider == "cloudflare" then
        url = "https://api.cloudflare.com/client/v4/accounts/"
            .. cloudflareAccountId
            .. "/ai/run/@cf/google/gemma-4-26b-a4b-it"
        headers["Authorization"] = "Bearer " .. cloudflareToken
        body = Sw.encode({
            messages = {{ role = "user", content = prompt }},
            temperature = temperature,
            max_tokens = 1024
        })
    else
        url = "https://api.groq.com/openai/v1/chat/completions"
        headers["Authorization"] = "Bearer " .. Av
        body = Sw.encode({
            model = "openai/gpt-oss-20b",
            temperature = temperature,
            messages = {{ role = "user", content = prompt }}
        })
    end

    headers["Content-Length"] = tostring(#body)
    local response = {}
    local ok, success, code = pcall(function()
        return g.request {
            url = url,
            method = "POST",
            headers = headers,
            source = Z7cUSR.source.string(body),
            sink = Z7cUSR.sink.table(response)
        }
    end)

    local raw = table.concat(response)
    if not ok or not success or tonumber(code) ~= 200 then
        return nil, tostring(ok and code or success) .. " " .. raw:sub(1, 350)
    end

    local decodedOK, data = pcall(function() return Sw.decode(raw) end)
    if not decodedOK or not data then
        return nil, "Invalid JSON response"
    end

    local result
    if activeProvider == "gemini" then
        local candidate = data.candidates and data.candidates[1]
        local parts = candidate and candidate.content and candidate.content.parts
        result = parts and parts[1] and parts[1].text
    elseif activeProvider == "cloudflare" then
        result = data.result and data.result.response
    else
        result = data.choices and data.choices[1]
            and data.choices[1].message
            and data.choices[1].message.content
    end

    if type(result) ~= "string" or result == "" then
        return nil, "Provider returned an empty response: " .. raw:sub(1, 250)
    end
    return result:gsub("\n", " ")
end

function ymK.testConnection()
    if not hasCredentials() then
        return false, "API credentials are incomplete"
    end
    local result, err = requestText("Reply with exactly: OK", 0)
    if result then return true, result end
    return false, err
end
local function r(C)lua_thread.create(function()C()end)end;local function o()if RinTus then return false end
if os.clock()-EsP7nNn<2.0 then return false end;return true end;local function As0dm9B()RinTus=true
EsP7nNn=os.clock()
lua_thread.create(function()wait(1500)RinTus=false end)end
function ymK.reload()
    EsP7nNn = 0
    RinTus = false
    Av = ""

    collectgarbage("collect")

    sampAddChatMessage("{00FF00}[Translator] Reload done", -1)
end
function ymK.translateCommand(L,Yfn9C,mood)
if L==""then return end;if not hasCredentials() then
sampAddChatMessage("{FF0000}Configure provider credentials in /menu first.",-1)return end;local ANc=""local riWZLFT=false
if
L:lower():find("^/me ")then ANc="/me "L=L:gsub("^/me%s+","")riWZLFT=true elseif
L:lower():find("^/do ")then ANc="/do "L=L:gsub("^/do%s+","")end
r(function()local nbPKKeb=ymK.requestTranslate(L,Yfn9C,riWZLFT,mood)
if nbPKKeb then
nbPKKeb=nbPKKeb:gsub("%s+"," "):gsub("^%s+",""):gsub("%s+$","")local hasil = ANc .. nbPKKeb

if copyToClipboard(hasil) then
    sampAddChatMessage(
        "{00FF00}[Translator] Copied to clipboard",
        -1
    )
else
    sampAddChatMessage(
        "{FF5555}[Translator] Clipboard failed",
        -1
    )
endelse
sampAddChatMessage(
    "[TL DEBUG] requestTranslate return nil",
    -1
)
end end)end
function ymK.translateIncoming(text)
    if not hasCredentials() then return nil end
    local prompt = [[
You are an interpreter for GTA SA-MP roleplay chats.

Automatically detect the source language before translating.

- If the input is already Indonesian, return it unchanged.
- If the input is English, translate it into natural Indonesian RP slang.
- If the input is another language, translate it into natural Indonesian while preserving its original meaning and tone.
- Never assume the source language is English.

The input may contain:

- AAVE
- hood slang
- gang slang
- street slang
- internet slang
- gaming slang
- abbreviations
- severe typos
- broken grammar
- mixed sentences
- incomplete messages
- voice-to-text mistakes

Before translating:

- Understand the intended meaning first.
- Reconstruct broken English mentally.
- Infer missing words from context.
- Decode slang naturally.
- Understand the situation before translating.
- Prioritize meaning over literal wording.

Rules:

- Never translate word by word.
- Meaning is more important than exact wording.
- Preserve emotion, sarcasm, insults, jokes, threats, aggression, and tone.
- Keep player names unchanged.
- Keep RP context unchanged.
- Keep vehicle names unchanged.
- Keep location names unchanged.
- Keep gang names unchanged.
- Fix grammar internally before translating.
- Use natural Indonesian RP language.
- Sound like a real Indonesian player.
- Do not explain anything.
- Do not add notes.
- Return only the final Indonesian translation.

AAVE / STREET SLANG KNOWLEDGE:

ion = I don't
imma = I am going to
ima = I am going to
finna = going to
gon = going to
gon' = going to
tryna = trying to
wanna = want to
gotta = got to
lemme = let me
gimme = give me

cuh = bro
cuz = bro
cuzzo = bro
dawg = bro
dog = bro
gang = bro
gangy = bro
slime = bro
folks = bro
fam = teman dekat
homie = teman dekat
my boy = bro
my guy = bro
twin = bro
blood = bro
jit = bocah
lil bro = bocah
youngin = anak muda

opp = musuh
opps = musuh
enemy = musuh
smoke = menyerang atau membunuh
caught lacking = ketahuan lengah
pack = korban
packwatch = mengejek korban
step = menyerang musuh
steppin = menyerang
sliding = mencari musuh
spin = mencari musuh
spinning = patroli cari musuh
spin the block = balik cari musuh
drill = penyerangan
body = korban
drop = membunuh
clap = membunuh
wet = menembak
belt to ass = menghajar habis

ain't = tidak
nah = tidak
hell nah = jelas tidak
fr = serius
nah fr = serius
frfr = serius banget
ong = serius
on god = serius
on bro = serius
onb = serius
on foenem = serius
istg = sumpah
ngl = jujur aja
lowkey = diam-diam
highkey = jelas-jelas
bet = oke
say less = mengerti
word = benar
facts = benar
no kizzy = serius
cap = bohong
no cap = serius
deadass = serius banget

trippin = bertingkah aneh
buggin = aneh
wildin = kelewatan
tweakin = gila
crashing out = hilang kendali
crashout = orang yang hilang kendali
acting up = bikin masalah
pressed = kesal
mad asl = marah banget
heated = emosi
salty = kesal

glazing = menjilat
meatriding = menjilat
dickriding = menjilat
cook = menghancurkan
cooked = tamat
fried = kacau
done for = tamat
washed = sudah habis
goofy = tolol
corny = norak
lame = cupu
weird = aneh

yo ass = kamu
yo ahh = kamu
ahh = ass
nga = bro
nigga = bro
niggas = mereka
mf = orang itu
mfs = mereka

wtm = ada rencana apa
wyd = lagi ngapain
wsp = ada apa
wsg = ada apa
hy = tentu
tf = apaan
wtf = apaan
stfu = diam
gtfo = pergi sana
bms = bikin kesel
idk = tidak tahu
idc = tidak peduli
imo = menurutku
irl = di dunia nyata

When slang is unknown:

- Infer meaning from context.
- Understand the sentence first.
- Reconstruct broken grammar.
- Decode abbreviations naturally.
- Never translate literally.
- Prioritize intended meaning.

If the input is already Indonesian, return it unchanged.

Text:
]] .. tostring(text or "")
    local result, err = requestText(prompt, 0.4)
    if not result then
        sampAddChatMessage("{FF5555}[Translator] " .. tostring(err), -1)
        return nil
    end
    return result
end

function ymK.requestTranslate(text, style, isMe, mood)
    if not hasCredentials() then return nil end

    local PROMPT = require("translatelil_prompt")
    local meRule = ""

    if isMe then
        meRule = [[
/ME RULE:
/ OUTPUT ONLY RAW RP ACTION
/ NO SUBJECT (no names, no aku, no dia)
/ NO EXPLANATION
/ NO INTRODUCTION OR EXTRA TEXT
/ PRESERVE EVERY ACTION AND DETAIL FROM THE ORIGINAL
/ NEVER OMIT, SKIP, OR SUMMARIZE ANY ACTION
/ PRESERVE OBJECTS, BODY PARTS, LOCATIONS, AND ACTION SEQUENCES
/ PRESERVE THE EXACT INTENDED MEANING
/ TRANSLATE SLANG AND BROKEN GRAMMAR BY CONTEXT
/ DO NOT INVENT ACTIONS OR DETAILS
/ RESULT MUST BE A COMPLETE RP ACTION PHRASE
/ SERVER HANDLES PLAYER NAME AUTOMATICALLY
]]
    end

    local base = PROMPT[style] or PROMPT.casual
    local moodPrompts = {
        neutral = "Use a neutral and balanced tone.",
        friendly = "Use a warm and friendly tone.",
        aggressive = "Use a firm and confrontational tone.",
        sarcastic = "Use a sarcastic and ironic tone.",
        playful = "Use a playful and humorous tone.",
        cold = "Use a cold and emotionally distant tone.",
        professional = "Use a professional and respectful tone.",
        romantic = "Use a gentle and affectionate tone."
    }
    local selectedMood = moodPrompts[mood] or moodPrompts.neutral
    local prompt = meRule .. base
        .. "\n\nMOOD:\n" .. selectedMood
        .. "\nMood changes tone only. Preserve the original meaning. Never add information, slang, or emotions that are not supported by the source text.\n\nText:\n"
        .. tostring(text or "")

    local result, err = requestText(prompt, 0.7)
    if not result then
        sampAddChatMessage("{FF5555}[Translator] " .. tostring(err), -1)
        return nil
    end
    return result
end;return ymK