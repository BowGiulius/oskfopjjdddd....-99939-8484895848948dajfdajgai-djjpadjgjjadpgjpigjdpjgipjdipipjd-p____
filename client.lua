--[[
    client.lua (CLIENT)

    Applica le sostituzioni di texture/modelli/collisioni usando le funzioni
    engine* (che esistono solo lato client). Presuppone che meta.xml sia
    gia' corretto - se ne occupa server.lua - quindi qui non si tocca mai
    il meta.xml e non si chiama mai restartResource.
]]

local startTime = getTickCount()

local successTXD, failTXD = 0, 0
local successDFF, failDFF = 0, 0
local successCOL, failCOL = 0, 0
local successFX, failFX = 0, 0
local totalTXD, totalDFF, totalCOL, totalFX = 0, 0, 0, 0
local failedTXDList, failedDFFList, failedCOLList, failedFXList = {}, {}, {}, {}

-- Shader applicati in fx/ (per nome texture), ripuliti allo stop del resource
local appliedShaders = {}

-- Tiene traccia dei file gia' gestiti da applyManualReplacements, cosi'
-- scanFolders() non li ricarica una seconda volta ne' li segna per errore
-- come "falliti" quando non fanno parte della lista IDE automatica.
local manualFilesHandled = {}

-- ID toccati in QUESTA sessione da engineReplaceModel/engineImportTXD
-- (touchedModelIds) e da engineReplaceCOL (touchedColIds). Servono per
-- riportare tutto al modello/collisione vanilla di default quando il
-- resource si ferma o si riavvia: le funzioni engine* modificano lo
-- stato del client e NON si annullano da sole solo perche' il resource
-- si riavvia, quindi se un file .dff/.txd/.col (o un oggetto .ide) viene
-- rimosso dal disco, senza questo ripristino l'ID resterebbe con
-- l'ultima sostituzione applicata nella sessione precedente anche dopo
-- che il file non esiste piu'.
local touchedModelIds = {}
local touchedColIds = {}

-- Nomi modello/txd usati da QUALSIASI file .ide custom (raccolti PRIMA di
-- scanFolders, vedi collectIDENames() e l'ordine in onClientResourceStart
-- in fondo al file). Servono a scanFolders() per non segnalare come
-- "falliti" i file .txd/.dff/.col che appartengono in realta' a un
-- oggetto custom .ide (nomi che ovviamente non esistono nella lista
-- ufficiale dffMap/txdMap di data.lua, quindi altrimenti verrebbero
-- sempre e comunque marcati come sconosciuti).
local ideModelNames = {}
local ideTxdNames = {}

local function applyTXD(fileName, ids)
    local txd = engineLoadTXD("obj/" .. fileName)
    if not txd then
        failTXD = failTXD + 1
        table.insert(failedTXDList, fileName)
        return false
    end
    for _, id in ipairs(ids) do
        engineImportTXD(txd, id)
        touchedModelIds[id] = true
    end
    successTXD = successTXD + 1
    return true
end

-- ids puo' essere un singolo numero o una lista {id1, id2, ...}: alcuni
-- nomi .dff/.col ufficiali sono condivisi da piu' ID (vedi nota in data.lua),
-- quindi il file va caricato una volta sola e applicato a tutti gli ID.
local function applyDFF(fileName, folder, ids)
    if type(ids) == "number" then ids = {ids} end
    local dff = engineLoadDFF(folder .. "/" .. fileName)
    if not dff then
        failDFF = failDFF + 1
        table.insert(failedDFFList, fileName)
        return false
    end
    for _, id in ipairs(ids) do
        engineReplaceModel(dff, id)
        touchedModelIds[id] = true
    end
    successDFF = successDFF + 1
    return true
end

local function applyCOL(fileName, ids)
    if type(ids) == "number" then ids = {ids} end
    local col = engineLoadCOL("col/" .. fileName)
    if not col then
        failCOL = failCOL + 1
        table.insert(failedCOLList, fileName)
        return false
    end
    for _, id in ipairs(ids) do
        engineReplaceCOL(col, id)
        touchedColIds[id] = true
    end
    successCOL = successCOL + 1
    return true
end

-- ====================================================================
-- FX (fx/*.png): texture "globali" del gioco (effectsPC.txd, particle.txd,
-- sangue, fumo, esplosioni...) NON legate a nessun model ID, quindi non
-- passano da engineImportTXD ma da uno shader applicato per NOME texture.
-- Il nome del file (senza estensione) DEVE coincidere col nome originale
-- della texture in game (es. fx/fireball6.png, fx/bloodpool.png).
-- ====================================================================
local function applyFX(fileName)
    local textureName = fileName:gsub("%.[Pp][Nn][Gg]$", "")

    -- Ogni texture ha bisogno del SUO shader: riusare la stessa istanza
    -- per piu' texture farebbe si' che tutte mostrino l'ultima immagine
    -- caricata (gTexture e' condiviso a livello di istanza shader).
    local shader = dxCreateShader("shader/texreplace.fx")
    if not shader then
        failFX = failFX + 1
        table.insert(failedFXList, fileName)
        return false
    end

    local tex = dxCreateTexture("fx/" .. fileName)
    if not tex then
        destroyElement(shader)
        failFX = failFX + 1
        table.insert(failedFXList, fileName)
        return false
    end

    dxSetShaderValue(shader, "gTexture", tex)
    local ok = engineApplyShaderToWorldTexture(shader, textureName)
    if not ok then
        -- Nome texture non riconosciuto dal motore: shader creato ma inutile,
        -- ripuliamo subito invece di lasciarlo appeso.
        destroyElement(tex)
        destroyElement(shader)
        failFX = failFX + 1
        table.insert(failedFXList, fileName)
        return false
    end

    table.insert(appliedShaders, { name = textureName, shader = shader, texture = tex })
    successFX = successFX + 1
    return true
end

-- ====================================================================
-- SOSTITUZIONI MANUALI (i pochi file non presenti nella lista IDE)
-- ====================================================================
local function applyManualReplacements()
    for _, rep in ipairs(manualReplacements) do
        if rep.type == "txd" then
            totalTXD = totalTXD + 1
            applyTXD(rep.file, {rep.id})
            manualFilesHandled["obj/" .. rep.file] = true
        elseif rep.type == "dff" then
            totalDFF = totalDFF + 1
            local folder = "obj"
            local upgradeNames = {
                "wg_", "spl_", "nto_", "bnt", "exh_", "lgt_", "rf_",
                "wheel_", "misc_", "bbb_", "fbb_", "fbmp_", "rbmp_",
                "bntr_", "bntl_", "stereo", "hydralics"
            }
            for _, prefix in ipairs(upgradeNames) do
                if rep.file:find("^" .. prefix) then
                    folder = "skirts"
                    break
                end
            end
            applyDFF(rep.file, folder, rep.id)
            manualFilesHandled[folder .. "/" .. rep.file] = true
        end
    end
end

-- ====================================================================
-- SCANSIONE AUTOMATICA DELLE CARTELLE (in base alla lista IDE)
-- ====================================================================
local function getFilesByExtension(folder, ext)
    local files = {}
    -- pathListDir non accetta lo slash finale nel path (es. "obj/" fallisce,
    -- va passato "obj"): lo togliamo qui, i chiamanti continuano a passare
    -- "obj/", "skirts/", "col/" come prima.
    local entries = pathListDir((folder:gsub("/+$", ""))) or {}
    for _, entry in ipairs(entries) do
        if entry:match("%." .. ext .. "$") then
            table.insert(files, entry)
        end
    end
    return files
end

local function scanFolders()
    -- TXD (obj/*.txd)
    for _, file in ipairs(getFilesByExtension("obj/", "txd")) do
        if not manualFilesHandled["obj/" .. file] then
            local name = file:gsub("%.txd$", ""):lower()
            if not ideTxdNames[name] then
                totalTXD = totalTXD + 1
                local ids = txdMap[name]
                if ids then
                    applyTXD(file, ids)
                else
                    failTXD = failTXD + 1
                    table.insert(failedTXDList, file)
                end
            end
        end
    end

    -- DFF (obj/*.dff)
    for _, file in ipairs(getFilesByExtension("obj/", "dff")) do
        if not manualFilesHandled["obj/" .. file] then
            local name = file:gsub("%.dff$", ""):lower()
            if not ideModelNames[name] then
                totalDFF = totalDFF + 1
                local ids = dffMap[name]
                if ids then
                    applyDFF(file, "obj", ids)
                else
                    failDFF = failDFF + 1
                    table.insert(failedDFFList, file)
                end
            end
        end
    end

    -- DFF upgrade (skirts/*.dff)
    for _, file in ipairs(getFilesByExtension("skirts/", "dff")) do
        if not manualFilesHandled["skirts/" .. file] then
            local name = file:gsub("%.dff$", ""):lower()
            if not ideModelNames[name] then
                totalDFF = totalDFF + 1
                local ids = dffMap[name]
                if ids then
                    applyDFF(file, "skirts", ids)
                else
                    failDFF = failDFF + 1
                    table.insert(failedDFFList, file)
                end
            end
        end
    end

    -- COL (col/*.col)
    for _, file in ipairs(getFilesByExtension("col/", "col")) do
        local name = file:gsub("%.col$", ""):lower()
        if not ideModelNames[name] then
            totalCOL = totalCOL + 1
            local ids = dffMap[name]
            if ids then
                applyCOL(file, ids)
            else
                failCOL = failCOL + 1
                table.insert(failedCOLList, file)
            end
        end
    end

    -- FX (fx/*.png): nessuna lista IDE coinvolta, ogni png trovato viene
    -- applicato cosi' com'e' - e' il nome del file che decide quale
    -- texture in game viene sostituita.
    for _, file in ipairs(getFilesByExtension("fx/", "png")) do
        totalFX = totalFX + 1
        applyFX(file)
    end
end

-- ====================================================================
-- RIEPILOGO IN CHAT
-- ====================================================================
local function showSummary()
    local elapsed = (getTickCount() - startTime) / 1000
    local totalSuccess = successTXD + successDFF + successCOL + successFX
    local totalFail = failTXD + failDFF + failCOL + failFX
    local totalFiles = totalSuccess + totalFail

    outputChatBox("", 0, 0, 0, false)
    outputChatBox("========== [objreplace] RIEPILOGO ==========", 255, 255, 255, false)

    if totalFiles == 0 then
        outputChatBox("Nessun file da caricare.", 255, 255, 0, false)
        outputChatBox("===========================================", 255, 255, 255, false)
        return
    end

    local msg = "Caricamento completato! " .. totalSuccess .. " file sostituiti"
    if totalFail > 0 then
        msg = msg .. ", " .. totalFail .. " falliti"
    end
    msg = msg .. " (" .. string.format("%.1f", elapsed) .. "s)"
    outputChatBox(msg, 0, 255, 0, false)

    local details = {}
    if successTXD > 0 then table.insert(details, successTXD .. " TXD") end
    if successDFF > 0 then table.insert(details, successDFF .. " DFF") end
    if successCOL > 0 then table.insert(details, successCOL .. " COL") end
    if successFX > 0 then table.insert(details, successFX .. " FX") end
    if failTXD > 0 then table.insert(details, failTXD .. " TXD falliti") end
    if failDFF > 0 then table.insert(details, failDFF .. " DFF falliti") end
    if failCOL > 0 then table.insert(details, failCOL .. " COL falliti") end
    if failFX > 0 then table.insert(details, failFX .. " FX falliti") end

    if #details > 0 then
        outputChatBox("Dettaglio: " .. table.concat(details, ", "), 200, 200, 200, false)
    end

    if #failedTXDList > 0 then
        outputChatBox("TXD falliti:", 255, 100, 100, false)
        for _, name in ipairs(failedTXDList) do
            outputChatBox("  - " .. name, 255, 150, 150, false)
        end
    end

    if #failedDFFList > 0 then
        outputChatBox("DFF falliti:", 255, 100, 100, false)
        for _, name in ipairs(failedDFFList) do
            outputChatBox("  - " .. name, 255, 150, 150, false)
        end
    end

    if #failedCOLList > 0 then
        outputChatBox("COL falliti:", 255, 100, 100, false)
        for _, name in ipairs(failedCOLList) do
            outputChatBox("  - " .. name, 255, 150, 150, false)
        end
    end

    if #failedFXList > 0 then
        outputChatBox("FX falliti:", 255, 100, 100, false)
        for _, name in ipairs(failedFXList) do
            outputChatBox("  - " .. name, 255, 150, 150, false)
        end
    end

    outputChatBox("===========================================", 255, 255, 255, false)
end

-- ====================================================================
-- SUPPORTO .IDE + .IPL (oggetti CUSTOM, non presenti nel gioco base)
--
-- A differenza delle sostituzioni sopra (che agiscono su ID gia'
-- esistenti nel gioco), questa sezione carica oggetti NUOVI definiti
-- da chi ha creato la mappa custom (es. un add-on tipo chilliadM con
-- il suo .ide dedicato, oppure un modello rilevato automaticamente
-- come "daisy1.dff").
--
-- SICUREZZA (non deve rovinare nulla del gioco esistente):
-- 1) L'ID scritto nell'.ide/.ipl NON viene mai usato direttamente sul
--    motore per un oggetto non-vanilla: serve solo come CHIAVE per
--    correlare la definizione .ide con le righe .ipl che la piazzano.
--    Il vero model ID e' allocato a runtime con engineRequestModel
--    (vedi requestCustomModelId piu' sopra), che garantisce uno slot
--    davvero libero - quindi non c'e' PIU' nessun rischio di
--    sovrascrivere un oggetto vanilla o di collidere con un altro
--    pacchetto custom, a prescindere da quale numero sia scritto nel
--    file sorgente. Solo se l'ID+nome coincidono ESATTAMENTE con
--    un'entry ufficiale nota (contenuto "cut" ripiazzato) si riusa lo
--    slot vanilla vero, perche' in quel caso e' proprio quello il
--    modello da mostrare.
-- 2) Un oggetto dell'.ipl viene piazzato SOLO se il suo ID e' stato
--    definito con successo da uno dei nostri .ide (o rilevato in
--    automatico, vedi tryAutoCustomObject). Qualsiasi altra riga
--    (oggetti vanilla, gia' piazzati nativamente dal gioco) viene
--    ignorata, cosi' non si crea mai un doppione.
-- 3) Funziona per un numero qualsiasi di file .ide/.ipl: basta
--    metterli nelle cartelle ide/ e ipl/, nessuna modifica a mano.
-- ====================================================================

local successIDE, failIDE, totalIDE = 0, 0, 0
local failedIDEList = {}
local customObjectsById = {}

-- ====================================================================
-- ALLOCAZIONE DINAMICA DEGLI ID (engineRequestModel)
--
-- Per un oggetto DAVVERO custom (nome modello che non corrisponde a
-- nessun ID ufficiale del gioco per quel nome) non ci fidiamo piu'
-- dell'ID scritto a mano nell'.ide/.ipl: quell'ID e' solo una chiave
-- per correlare la definizione .ide con le righe .ipl che la piazzano,
-- MA il vero model ID usato dal motore viene chiesto a runtime con
-- engineRequestModel, che garantisce uno slot libero (nessun rischio
-- di collisione con contenuto vanilla o con un altro pacchetto custom).
--
-- allocatedIdByOriginalId: ID originale (quello scritto nel file) ->
-- ID vero assegnato dal motore. allocatedModelIds: insieme degli ID
-- assegnati in questa sessione, da liberare con engineFreeModel allo
-- stop (engineRequestModel NON si annulla da solo, vedi wiki MTA).
-- ====================================================================
local allocatedIdByOriginalId = {}
local allocatedModelIds = {}

-- Distanza (in unita' di gioco) a cui restano visibili gli oggetti con
-- un ID allocato via engineRequestModel. NECESSARIO: a differenza di un
-- ID vanilla vero, un ID appena allocato NON eredita una draw distance
-- sensata di default - senza questa chiamata l'oggetto si vede solo a
-- pochissimi metri di distanza e sparisce appena ci si allontana un po'
-- (e' un comportamento noto e documentato di engineRequestModel, vedi
-- wiki MTA di engineSetModelLODDistance: "Always call this function...
-- if you allocated the model with using engineRequestModel"). 300 e'
-- appena sotto il limite hard di 325 oltre il quale l'oggetto smette di
-- dissolversi gradualmente e comincia a comparire/sparire di scatto.
local CUSTOM_OBJECT_LOD_DISTANCE = 300

local function requestCustomModelId(originalId)
    local existing = allocatedIdByOriginalId[originalId]
    if existing then return existing end

    local newId = engineRequestModel("object")
    if not newId then
        outputDebugString("[objreplace] ERRORE: nessun model ID libero disponibile per l'oggetto custom con ID originale " .. originalId .. " (slot esauriti).", 1)
        return nil
    end

    engineSetModelLODDistance(newId, CUSTOM_OBJECT_LOD_DISTANCE, true)

    allocatedIdByOriginalId[originalId] = newId
    allocatedModelIds[newId] = true
    return newId
end

local successIPL, failIPL, skippedIPL, totalIPL = 0, 0, 0, 0
local createdIPLObjects = {}

-- ====================================================================
-- GARAGE AUTOMATICI
--
-- Se un oggetto piazzato da un .ipl/.ide custom e' riconoscibile come
-- una porta di garage (il nome del modello contiene "garage"/"grge"/
-- "grgdoor" - copre praticamente tutti i modelli SA: cjgaragedoor,
-- garagdoor1_law, dyn_garage_door, oldgrgedoor3_sfse, sfse_hub_grgdoor02,
-- ecc.), viene registrato qui e gestito in automatico: si alza quando
-- il player si avvicina e si riabbassa quando si allontana, esattamente
-- come le porte garage "vere" del gioco - senza bisogno di nessun altro
-- script o configurazione manuale.
-- ====================================================================
local GARAGE_OPEN_HEIGHT = 4.2   -- di quanto si alza la porta quando si apre
local GARAGE_OPEN_RADIUS = 6.0   -- distanza (world units) a cui la porta si apre
local GARAGE_CLOSE_RADIUS = 8.5  -- si richiude solo un po' piu' lontano (isteresi, evita "sbattimenti")
local GARAGE_MOVE_TIME = 1200    -- ms per l'animazione di apertura/chiusura
local GARAGE_CHECK_INTERVAL = 400 -- ms tra un controllo di distanza e l'altro

local garageDoors = {}
local garageCheckTimer = nil

local function isGarageModelName(name)
    if not name then return false end
    local lower = name:lower()
    return lower:find("garage") ~= nil or lower:find("grge") ~= nil or lower:find("grgdoor") ~= nil
end

local function registerGarageDoor(obj, x, y, z, modelName)
    table.insert(garageDoors, {
        object = obj,
        baseX = x, baseY = y, baseZ = z,
        isOpen = false,
        name = modelName,
    })
end

local function garageCheckLoop()
    if #garageDoors == 0 then return end
    local player = localPlayer
    if not player or not isElement(player) then return end
    local px, py, pz = getElementPosition(player)

    for _, door in ipairs(garageDoors) do
        if isElement(door.object) then
            local dist = getDistanceBetweenPoints3D(px, py, pz, door.baseX, door.baseY, door.baseZ)
            if not door.isOpen and dist <= GARAGE_OPEN_RADIUS then
                door.isOpen = true
                moveObject(door.object, GARAGE_MOVE_TIME, door.baseX, door.baseY, door.baseZ + GARAGE_OPEN_HEIGHT)
            elseif door.isOpen and dist > GARAGE_CLOSE_RADIUS then
                door.isOpen = false
                moveObject(door.object, GARAGE_MOVE_TIME, door.baseX, door.baseY, door.baseZ)
            end
        end
    end
end

-- Come getFilesByExtension, ma case-insensitive (.IDE/.IPL vengono
-- spesso esportati con estensione maiuscola).
local function getFilesByExtensionCI(folder, ext)
    local entries = pathListDir((folder:gsub("/+$", ""))) or {}
    local extLower = ext:lower()
    local files = {}
    for _, entry in ipairs(entries) do
        if entry:lower():match("%." .. extLower .. "$") then
            table.insert(files, entry)
        end
    end
    return files
end

local function splitCSV(line)
    local fields = {}
    for field in line:gmatch("[^,]+") do
        table.insert(fields, (field:gsub("^%s+", ""):gsub("%s+$", "")))
    end
    return fields
end

-- --------------------------------------------------------------------
-- Parsing .ide: legge solo le sezioni "objs" e "tobj" (definizione
-- oggetti: ID, nomeModello, nomeTXD, ...). Qualsiasi altra sezione
-- (cars, peds, hier, path, 2dfx, weap, txdp, anim...) viene ignorata
-- perche' non ci serve, e non essendo mai "aperta" come sezione
-- riconosciuta non interferisce col parsing.
-- --------------------------------------------------------------------
local function parseIDEFile(filePath)
    local file = fileOpen(filePath, true)
    if not file then return nil end
    local content = fileRead(file, fileGetSize(file))
    fileClose(file)
    if not content then return nil end

    local defs = {}
    local currentSection = nil

    for line in content:gmatch("[^\r\n]+") do
        local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
        if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
            local lower = trimmed:lower()
            if lower == "objs" or lower == "tobj" then
                currentSection = lower
            elseif lower == "end" then
                currentSection = nil
            elseif currentSection == "objs" or currentSection == "tobj" then
                local fields = splitCSV(trimmed)
                if #fields >= 3 then
                    local id = tonumber(fields[1])
                    local modelName = fields[2]
                    local txdName = fields[3]
                    if id and modelName and txdName and modelName ~= "" and txdName ~= "" then
                        defs[id] = { modelName = modelName, txdName = txdName }
                    end
                end
            end
        end
    end

    return defs
end

-- Cache dei file .dff/.txd/.col gia' caricati da disco durante l'elaborazione
-- degli .ide: molte definizioni condividono lo stesso modello/texture (es.
-- "liberty.txd" usato da 5 ID diversi), quindi conviene leggerlo una volta
-- sola invece che ricaricarlo da disco per ogni ID che lo referenzia.
local loadedIDEDff = {}
local loadedIDETxd = {}
local loadedIDECol = {}

local function loadCachedDFF(name)
    if loadedIDEDff[name] == nil then
        loadedIDEDff[name] = engineLoadDFF("obj/" .. name .. ".dff") or false
    end
    return loadedIDEDff[name] or nil
end

local function loadCachedTXD(name)
    if loadedIDETxd[name] == nil then
        loadedIDETxd[name] = engineLoadTXD("obj/" .. name .. ".txd") or false
    end
    return loadedIDETxd[name] or nil
end

local function loadCachedCOL(name)
    if loadedIDECol[name] == nil then
        loadedIDECol[name] = engineLoadCOL("col/" .. name .. ".col") or false
    end
    return loadedIDECol[name] or nil
end

local function applyIDEDefinition(id, def)
    totalIDE = totalIDE + 1

    -- Molte mappe custom (es. chilliadM, islandhouse, il pacchetto Liberty
    -- City) riusano contenuto "cut"/mai piazzato che e' gia' presente nei
    -- file originali del gioco, con lo STESSO ID gia' noto nella lista IDE
    -- ufficiale (data.lua). Questo pero' e' SOLO un'informazione: la lista
    -- ufficiale puo' avere il nome del modello giusto ma il TXD sbagliato
    -- rispetto a quello che l'.ide del mapper dichiara davvero (e' un
    -- problema noto di questo tipo di contenuto cut, dove spesso la texture
    -- nativa e' mancante o placeholder) - quindi NON usiamo piu' questo
    -- come scorciatoia per saltare il caricamento: proviamo SEMPRE prima a
    -- caricare il .dff/.txd/.col che l'.ide dichiara esplicitamente, e solo
    -- se il file non esiste in obj/ ricadiamo sul modello nativo del gioco
    -- (che comunque, essendo l'ID gia' noto, esiste sempre).
    local nameLower = def.modelName:lower()
    local vanillaIds = dffMap[nameLower]
    local isExactVanillaMatch = false
    if vanillaIds then
        for _, vid in ipairs(vanillaIds) do
            if vid == id then
                isExactVanillaMatch = true
                break
            end
        end
    end

    -- Il nome-modello dichiarato nell'.ide (def.modelName) puo' essere un
    -- semplice ALIAS e non il vero nome del file su disco (es. daisy.ide
    -- dichiara "daisy1"/"daisy2"/"loddaisy1"/"loddaisy2" ma il file reale
    -- e' un unico "daisy.dff", condiviso e riferito anche nel campo TXD).
    -- Se obj/<modelName>.dff non esiste, ritentiamo con obj/<txdName>.dff
    -- prima di arrenderci: nella pratica il nome del TXD spesso coincide
    -- col vero nome del modello condiviso in questi casi.
    local dff = loadCachedDFF(def.modelName)
    local usedDffName = def.modelName
    if not dff and def.txdName and def.txdName:lower() ~= nameLower then
        dff = loadCachedDFF(def.txdName)
        if dff then usedDffName = def.txdName end
    end

    if not dff and not isExactVanillaMatch then
        -- Nessun modello custom fornito E l'ID non e' gia' un modello noto
        -- con questo stesso nome: e' un oggetto davvero nuovo che non puo'
        -- essere piazzato, manca la geometria.
        failIDE = failIDE + 1
        table.insert(failedIDEList, id .. " - manca obj/" .. def.modelName .. ".dff (provato anche obj/" .. def.txdName .. ".dff)")
        return false
    end

    -- targetId: per un ID gia' vanilla ufficiale riusiamo lo slot reale
    -- (nessuna allocazione necessaria, e' un modello del gioco che esiste
    -- comunque). Per un oggetto DAVVERO nuovo chiediamo un ID libero al
    -- motore con engineRequestModel: cosi' non serve piu' sperare che
    -- l'ID scritto nell'.ide sia uno slot vanilla realmente inutilizzato,
    -- ne' rischiare di sovrascrivere un altro oggetto che lo usa altrove.
    local targetId = id
    if not isExactVanillaMatch then
        targetId = requestCustomModelId(id)
        if not targetId then
            failIDE = failIDE + 1
            table.insert(failedIDEList, id .. " - impossibile allocare un nuovo model ID (slot liberi esauriti)")
            return false
        end
    end

    if dff then
        engineReplaceModel(dff, targetId)
        touchedModelIds[targetId] = true
    end

    -- Texture: idem, se l'utente fornisce obj/<txdName>.txd la usiamo
    -- SEMPRE (anche per gli ID gia' "vanilla"), altrimenti l'oggetto resta
    -- con la texture nativa del gioco per quell'ID.
    local txd = loadCachedTXD(def.txdName)
    if txd then
        engineImportTXD(txd, targetId)
        touchedModelIds[targetId] = true
    end

    -- Collisione custom OPZIONALE: se esiste un file col/<nomeFileReale>.col
    -- (stesso nome del modello EFFETTIVAMENTE caricato sopra, non
    -- necessariamente l'alias) lo applichiamo; se manca non e' un problema,
    -- l'oggetto viene comunque piazzato.
    local col = loadCachedCOL(usedDffName)
    if col then
        engineReplaceCOL(col, targetId)
        touchedColIds[targetId] = true
    end

    -- customObjectsById resta indicizzato per l'ID ORIGINALE (quello
    -- scritto nell'.ide/.ipl): serve a loadIPLFile() per riconoscere quali
    -- righe "inst" vanno piazzate, e a tradurre poi verso targetId tramite
    -- allocatedIdByOriginalId.
    customObjectsById[id] = true
    successIDE = successIDE + 1
    return true
end

-- Legge SOLO i nomi modello/txd usati da tutti i file .ide presenti,
-- senza applicare nulla: va chiamata PRIMA di scanFolders() (vedi
-- onClientResourceStart in fondo al file) cosi' i file .txd/.dff/.col
-- che appartengono a un oggetto .ide custom non vengono segnalati come
-- "falliti" solo perche' il loro nome non e' nella lista ufficiale.
local function collectIDENames()
    for _, file in ipairs(getFilesByExtensionCI("ide/", "ide")) do
        local defs = parseIDEFile("ide/" .. file)
        if defs then
            for _, def in pairs(defs) do
                ideModelNames[def.modelName:lower()] = true
                ideTxdNames[def.txdName:lower()] = true
            end
        end
    end
end

local function loadIDEFolder()
    for _, file in ipairs(getFilesByExtensionCI("ide/", "ide")) do
        local defs = parseIDEFile("ide/" .. file)
        if defs then
            for id, def in pairs(defs) do
                applyIDEDefinition(id, def)
            end
        end
    end
end

-- ====================================================================
-- RILEVAMENTO AUTOMATICO OGGETTI CUSTOM (senza dover scrivere un .ide)
--
-- Se un .ipl piazza un ID con un nome modello che NON e' ne' un nome
-- ufficiale vanilla ne' definito in un .ide custom, ma esiste comunque
-- un file obj/<nomeModello>.dff sul disco, lo registriamo qui in
-- automatico: basta che il nome del modello scritto nell'.ipl coincida
-- col nome del file (senza estensione) - la convenzione naturale quando
-- l'oggetto e' opera propria (es. "statueDC3.dff" piazzato con
-- modelName "statueDC3"). Non serve piu' creare/aggiornare un .ide a
-- mano per ogni oggetto nuovo.
--
-- Un .ide esplicito ha SEMPRE la precedenza su questo rilevamento (vedi
-- customObjectsById in tryAutoCustomObject) e resta utile solo per i
-- casi speciali che l'automatismo non puo' indovinare da solo: un nome
-- "alias" diverso dal file reale (es. daisy.ide: "daisy1"/"daisy2" ->
-- stesso daisy.dff), collisioni custom con nome diverso dal modello, o
-- draw distance/LOD non standard.
-- ====================================================================

-- Elenco (nome minuscolo -> nome reale sul disco, per rispettare
-- maiuscole/minuscole quando si carica il file) di tutti i .dff/.txd
-- presenti in obj/. Ricostruito una volta sola all'avvio.
local objDffSet, objTxdSet = {}, {}
local function buildObjFileSets()
    objDffSet, objTxdSet = {}, {}
    for _, file in ipairs(getFilesByExtension("obj/", "dff")) do
        local base = file:gsub("%.dff$", "")
        objDffSet[base:lower()] = base
    end
    for _, file in ipairs(getFilesByExtension("obj/", "txd")) do
        local base = file:gsub("%.txd$", "")
        objTxdSet[base:lower()] = base
    end
end

-- Cerca il TXD piu' probabile per un modello custom senza .ide:
-- 1) stesso nome del modello (caso piu' comune)
-- 2) nome del modello senza cifre finali (es. "daisy1"/"daisy2" -> "daisy")
-- 3) come sopra ma togliendo anche un prefisso "lod" (es. "loddaisy1" -> "daisy",
--    convenzione standard SA per i modelli LOD)
-- Se nessuna di queste combinazioni esiste su disco, l'oggetto viene
-- comunque piazzato ma resta con la texture di default (nessun TXD
-- custom applicato) - vedi messaggio di debug in tryAutoCustomObject.
local function guessTxdName(modelName)
    local lower = modelName:lower()
    if objTxdSet[lower] then return objTxdSet[lower] end

    local strippedLower = lower:gsub("%d+$", "")
    if strippedLower ~= lower and objTxdSet[strippedLower] then
        return objTxdSet[strippedLower]
    end

    if strippedLower:sub(1, 3) == "lod" then
        local noLodLower = strippedLower:sub(4)
        if objTxdSet[noLodLower] then return objTxdSet[noLodLower] end
    end

    return nil
end

local autoDetectedById = {}

local function tryAutoCustomObject(id, modelName)
    if customObjectsById[id] then return true end -- gia' gestito da un .ide esplicito
    if autoDetectedById[id] ~= nil then return autoDetectedById[id] end

    local nameLower = modelName:lower()
    local actualDffName = objDffSet[nameLower]
    if not actualDffName then
        autoDetectedById[id] = false
        return false
    end

    local dff = loadCachedDFF(actualDffName)
    if not dff then
        autoDetectedById[id] = false
        return false
    end

    -- Se il nome corrisponde ESATTAMENTE ad un modello ufficiale con
    -- questo stesso ID (es. contenuto "cut" ripiazzato), riusiamo lo slot
    -- vanilla vero e proprio - non serve allocare nulla.
    local isExactVanillaMatch = false
    local vanillaIds = dffMap[nameLower]
    if vanillaIds then
        for _, vid in ipairs(vanillaIds) do
            if vid == id then isExactVanillaMatch = true break end
        end
    end

    -- targetId: stesso principio di applyIDEDefinition sopra. Un nome
    -- come "daisy1.dff"/"statueDC3.dff" che non e' un ID ufficiale del
    -- gioco NON usa piu' l'ID letto dall'.ipl per fare engineReplaceModel:
    -- chiediamo un model ID libero al motore con engineRequestModel,
    -- garantito senza collisioni, e lo usiamo per tutto (replace + piazzamento).
    local targetId = id
    if not isExactVanillaMatch then
        targetId = requestCustomModelId(id)
        if not targetId then
            autoDetectedById[id] = false
            return false
        end
    end

    engineReplaceModel(dff, targetId)
    touchedModelIds[targetId] = true

    local txdName = guessTxdName(modelName)
    if txdName then
        local txd = loadCachedTXD(txdName)
        if txd then
            engineImportTXD(txd, targetId)
        end
    else
        outputDebugString("[objreplace] Oggetto custom rilevato automaticamente '" .. modelName .. "' (ID originale " .. id .. "): nessun TXD corrispondente trovato in obj/, restera' con la texture di default.", 255, 255, 0)
    end

    local col = loadCachedCOL(actualDffName)
    if col then
        engineReplaceCOL(col, targetId)
        touchedColIds[targetId] = true
    end

    -- customObjectsById/autoDetectedById restano indicizzati per l'ID
    -- ORIGINALE (quello scritto nell'.ipl): loadIPLFile() lo traduce
    -- verso targetId tramite allocatedIdByOriginalId al momento di
    -- chiamare createObject().
    customObjectsById[id] = true
    autoDetectedById[id] = true
    totalIDE = totalIDE + 1
    successIDE = successIDE + 1
    return true
end

-- Come collectIDENames(), ma per gli oggetti rilevati automaticamente:
-- pre-scansiona tutti gli .ipl per trovare i nomi modello che puntano a
-- un file obj/*.dff custom esistente (e non ad un nome ufficiale
-- vanilla), cosi' scanFolders() non li segnala come "falliti" solo
-- perche' non sono nella lista IDE ufficiale ne' in un .ide scritto a mano.
local function collectIPLModelNames()
    for _, file in ipairs(getFilesByExtensionCI("ipl/", "ipl")) do
        local f = fileOpen("ipl/" .. file, true)
        if f then
            local content = fileRead(f, fileGetSize(f))
            fileClose(f)
            if content then
                local readingInst = false
                for line in content:gmatch("[^\r\n]+") do
                    local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
                    if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
                        local lower = trimmed:lower()
                        if lower == "inst" then
                            readingInst = true
                        elseif lower == "end" then
                            readingInst = false
                        elseif readingInst then
                            local fields = splitCSV(trimmed)
                            if #fields >= 2 then
                                local modelName = fields[2]
                                local nameLower = modelName:lower()
                                if objDffSet[nameLower] and not dffMap[nameLower] then
                                    ideModelNames[nameLower] = true
                                    local txdName = guessTxdName(modelName)
                                    if txdName then ideTxdNames[txdName:lower()] = true end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

-- --------------------------------------------------------------------
-- Conversione quaternione (rx,ry,rz,rw dell'IPL) -> angoli euleriani
-- tramite matrice di rotazione 3x3 (metodo robusto standard, non la
-- conversione "ingenua" che causa le rotazioni storte).
-- --------------------------------------------------------------------
local identityMatrix = { {1, 0, 0}, {0, 1, 0}, {0, 0, 1} }

local function quaternionToMatrix(x, y, z, w)
    local sym = {
        { (-(y*y) - (z*z)), x*y, x*z },
        { x*y, (-(x*x) - (z*z)), y*z },
        { x*z, y*z, (-(x*x) - (y*y)) }
    }
    local anti = {
        { 0, -z, y },
        { z, 0, -x },
        { -y, x, 0 }
    }
    local m = { {}, {}, {} }
    for i = 1, 3 do
        for j = 1, 3 do
            m[i][j] = identityMatrix[i][j] + 2 * sym[i][j] + 2 * w * anti[i][j]
        end
    end
    return m
end

local function eulerFromMatrix(x1, y1, z1, x2, y2, z2, x3, y3, z3)
    local nz3 = math.sqrt(x2 * x2 + y2 * y2)
    local nz1 = -x2 * z2 / nz3
    local nz2 = -y2 * z2 / nz3
    local vx = nz1 * x1 + nz2 * y1 + nz3 * z1
    local vz = nz1 * x3 + nz2 * y3 + nz3 * z3
    return math.deg(math.asin(z2)), -math.deg(math.atan2(vx, vz)), -math.deg(math.atan2(x2, y2))
end

local function quaternionToEuler(x, y, z, w)
    local m = quaternionToMatrix(x, y, z, w)
    return eulerFromMatrix(
        m[1][1], m[1][2], m[1][3],
        m[2][1], m[2][2], m[2][3],
        m[3][1], m[3][2], m[3][3]
    )
end

-- --------------------------------------------------------------------
-- Parsing + piazzamento .ipl: legge solo la sezione "inst" e piazza
-- SOLO gli oggetti il cui ID e' stato definito da un nostro .ide.
-- Tutto il resto (oggetti vanilla, altre sezioni come cull/pick/path/
-- zone/enex/grge/tcyc) viene ignorato.
-- --------------------------------------------------------------------
local function loadIPLFile(filePath)
    local file = fileOpen(filePath, true)
    if not file then return end
    local content = fileRead(file, fileGetSize(file))
    fileClose(file)
    if not content then return end

    local readingInst = false

    for line in content:gmatch("[^\r\n]+") do
        local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
        if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
            local lower = trimmed:lower()
            if lower == "inst" then
                readingInst = true
            elseif lower == "end" then
                readingInst = false
            elseif readingInst then
                local fields = splitCSV(trimmed)
                if #fields >= 10 then
                    local id = tonumber(fields[1])
                    local modelName = fields[2]
                    local interior = tonumber(fields[3])
                    local x, y, z = tonumber(fields[4]), tonumber(fields[5]), tonumber(fields[6])
                    local rx, ry, rz, rw = tonumber(fields[7]), tonumber(fields[8]), tonumber(fields[9]), tonumber(fields[10])

                    if id and x and y and z and rx and ry and rz and rw then
                        totalIPL = totalIPL + 1

                        -- Piazzabile se: 1) l'ID e' stato definito da un
                        -- nostro .ide custom, OPPURE 2) ID+nome modello di
                        -- questa riga corrispondono ESATTAMENTE ad
                        -- un'entry gia' nota nella lista IDE ufficiale
                        -- (data.lua) - caso tipico dei file che ripiazzano
                        -- contenuto "cut"/mai usato del gioco base (es.
                        -- chilliadM, islandhouse): il modello esiste gia'
                        -- nativamente, non serve nessun .ide dedicato.
                        local placeable = customObjectsById[id]
                        if not placeable and modelName then
                            local vanillaIds = dffMap[modelName:lower()]
                            if vanillaIds then
                                for _, vid in ipairs(vanillaIds) do
                                    if vid == id then
                                        placeable = true
                                        break
                                    end
                                end
                            end
                        end

                        -- Nessun .ide esplicito ne' match vanilla: ultimo
                        -- tentativo, vedi RILEVAMENTO AUTOMATICO OGGETTI
                        -- CUSTOM piu' sopra (basta che il nome del modello
                        -- coincida col nome del file .dff in obj/).
                        if not placeable and modelName then
                            placeable = tryAutoCustomObject(id, modelName)
                        end

                        if placeable then
                            -- Per gli oggetti custom l'ID VERO usato dal
                            -- motore e' quello allocato da engineRequestModel,
                            -- non l'ID letterale scritto nell'.ipl (che resta
                            -- solo la chiave usata per correlare .ide/.ipl).
                            -- Per gli ID vanilla veri (isExactVanillaMatch)
                            -- non c'e' nessuna allocazione ed id resta quello
                            -- giusto da usare direttamente.
                            local placeId = allocatedIdByOriginalId[id] or id
                            local ex, ey, ez = quaternionToEuler(rx, ry, rz, rw)
                            local obj = createObject(placeId, x, y, z, ex, ey, ez)
                            if obj then
                                if interior and interior > 0 then
                                    setElementInterior(obj, interior)
                                end
                                table.insert(createdIPLObjects, obj)
                                successIPL = successIPL + 1

                                -- Se il modello e' riconoscibile come porta
                                -- di garage, lo registriamo per l'apertura
                                -- automatica di prossimita' (vedi sopra).
                                if isGarageModelName(modelName) then
                                    registerGarageDoor(obj, x, y, z, modelName)
                                end
                            else
                                failIPL = failIPL + 1
                            end
                        else
                            -- ID non definito da nessun nostro .ide e non
                            -- corrisponde a nessuna entry ufficiale nota per
                            -- questo nome: e' quasi certamente un oggetto
                            -- vanilla gia' piazzato dal gioco stesso altrove,
                            -- lo ignoriamo per non duplicarlo.
                            skippedIPL = skippedIPL + 1
                        end
                    end
                end
            end
        end
    end
end

local function loadIPLFolder()
    for _, file in ipairs(getFilesByExtensionCI("ipl/", "ipl")) do
        loadIPLFile("ipl/" .. file)
    end
end

local function showIDEIPLSummary()
    if totalIDE == 0 and totalIPL == 0 then return end

    outputChatBox("========== [objreplace] MAPPE CUSTOM (.ide/.ipl) ==========", 255, 255, 255, false)

    if totalIDE > 0 then
        local msg = ".ide: " .. successIDE .. "/" .. totalIDE .. " definizioni caricate"
        if failIDE > 0 then msg = msg .. ", " .. failIDE .. " fallite" end
        outputChatBox(msg, 0, 255, 0, false)
        for _, m in ipairs(failedIDEList) do
            outputChatBox("  - " .. m, 255, 150, 150, false)
        end
    end

    if totalIPL > 0 then
        local msg = ".ipl: " .. successIPL .. " oggetti custom piazzati, " .. skippedIPL .. " ignorati (vanilla)"
        if failIPL > 0 then msg = msg .. ", " .. failIPL .. " falliti" end
        outputChatBox(msg, 0, 255, 0, false)
    end

    outputChatBox("Debug: /mapdebug [raggio] oppure tasto F6 per identificare oggetti fantasma e la resource che li ha creati", 200, 200, 255, false)

    outputChatBox("=============================================================", 255, 255, 255, false)
end

-- Ripulisce gli oggetti custom piazzati, gli shader fx/ e il timer dei
-- garage quando il resource si ferma (stop/restart), cosi' non restano
-- elementi orfani in giro ne' un timer che gira a vuoto dopo il riavvio.
addEventHandler("onClientResourceStop", resourceRoot, function()
    for _, obj in ipairs(createdIPLObjects) do
        if isElement(obj) then
            destroyElement(obj)
        end
    end
    for _, applied in ipairs(appliedShaders) do
        if isElement(applied.texture) then destroyElement(applied.texture) end
        if isElement(applied.shader) then destroyElement(applied.shader) end
    end
    if garageCheckTimer and isTimer(garageCheckTimer) then
        killTimer(garageCheckTimer)
        garageCheckTimer = nil
    end
    garageDoors = {}

    -- Riporta al modello/collisione vanilla ogni ID VANILLA toccato in
    -- questa sessione. Senza questo, se un .dff/.txd/.col (o un oggetto
    -- .ide con ID vanilla) viene rimosso dal disco, la sostituzione della
    -- sessione precedente resterebbe attiva anche dopo il riavvio, perche'
    -- scanFolders() non la ricaricherebbe piu' ma niente la annullerebbe
    -- nemmeno.
    for id in pairs(touchedColIds) do
        engineRestoreCOL(id)
    end
    for id in pairs(touchedModelIds) do
        if not allocatedModelIds[id] then
            engineRestoreModel(id)
        end
    end

    -- Gli ID allocati con engineRequestModel NON hanno un modello
    -- "vanilla" a cui tornare (non lo sono mai stati) e soprattutto NON
    -- si liberano da soli allo stop del resource: vanno rilasciati a mano
    -- con engineFreeModel, altrimenti restano occupati e prima o poi si
    -- esauriscono gli slot liberi assegnabili (vedi nota nella wiki MTA
    -- di engineRequestModel).
    for id in pairs(allocatedModelIds) do
        engineFreeModel(id)
    end
end)
-- ====================================================================
-- DEBUG: /mapdebug
--
-- Comando diagnostico temporaneo: elenca ogni oggetto entro un certo
-- raggio dal player, con model ID, posizione e la resource che lo ha
-- creato (risalendo il parent fino al dynamic element root di ciascuna
-- resource in esecuzione). Serve a capire con certezza se un pezzo di
-- mappa "fantasma" appartiene davvero a objreplace o a un'altra
-- resource/file mappa dichiarato altrove - invece di doverlo intuire.
-- Puoi rimuovere questo blocco quando non serve piu'.
-- ====================================================================
local function runMapDebug(radiusArg)
    local radius = tonumber(radiusArg) or 400
    local px, py, pz = getElementPosition(localPlayer)
    if not px then return end

    -- Precalcola i dynamic root di tutte le resource in esecuzione, una
    -- volta sola, cosi' il confronto sotto e' rapido.
    local rootToName = {}
    for _, res in ipairs(getResources()) do
        if getResourceState(res) == "running" then
            local root = getResourceDynamicElementRoot(res)
            if root then
                rootToName[root] = getResourceName(res)
            end
        end
    end

    local count = 0
    outputChatBox("=== mapdebug: oggetti entro " .. radius .. " unita' ===", 255, 255, 0)
    for _, obj in ipairs(getElementsByType("object")) do
        local ox, oy, oz = getElementPosition(obj)
        if ox then
            local dist = getDistanceBetweenPoints3D(px, py, pz, ox, oy, oz)
            if dist <= radius then
                count = count + 1
                local model = getElementModel(obj)
                local owner = "sconosciuta (non e' un dynamic root diretto)"
                local parent = getElementParent(obj)
                if parent and rootToName[parent] then
                    owner = rootToName[parent]
                end
                outputChatBox(string.format(
                    "model=%d  dist=%.0f  pos=%.0f,%.0f,%.0f  resource=%s",
                    model, dist, ox, oy, oz, owner
                ), 255, 200, 0)
            end
        end
    end
    outputChatBox("=== Trovati " .. count .. " oggetti. Se 'resource' non e' objreplace, il pezzo non viene da qui. ===", 255, 255, 0)
end

addCommandHandler("mapdebug", function(_, radiusArg)
    runMapDebug(radiusArg)
end)

-- Tasto F6 come alternativa al comando in chat: se il server ha un sistema
-- di chat/comandi custom che intercetta i messaggi "/" prima che arrivino
-- al gestore nativo di MTA, il comando sopra potrebbe non arrivare mai a
-- eseguirsi. bindKey e' indipendente dalla chat, quindi funziona comunque.
bindKey("F6", "down", function()
    runMapDebug()
end)

-- ====================================================================
-- AVVIO
-- ====================================================================
addEventHandler("onClientResourceStart", resourceRoot, function()
    buildObjFileSets()
    collectIDENames()
    collectIPLModelNames()
    applyManualReplacements()
    scanFolders()
    showSummary()
    loadIDEFolder()
    loadIPLFolder()
    showIDEIPLSummary()
    if #garageDoors > 0 then
        garageCheckTimer = setTimer(garageCheckLoop, GARAGE_CHECK_INTERVAL, 0)
    end
end)