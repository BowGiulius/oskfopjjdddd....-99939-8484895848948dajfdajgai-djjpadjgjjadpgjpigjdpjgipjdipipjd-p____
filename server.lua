--[[
    server.lua (SERVER) - VERSIONE AUTOSCAN (stesso comportamento di cjreplace/loader.lua)

    Tiene meta.xml sincronizzato con i file realmente presenti nelle cartelle
    obj/, skirts/, col/, ipl/, ide/, fx/ del resource E riavvia la risorsa DA
    SOLA quando qualcosa cambia, senza bisogno di stop/start manuale:

    fx/ e' diversa dalle altre: contiene .png per sostituire texture
    "globali" del gioco (effectsPC.txd, particle.txd, sangue, fumo,
    esplosioni...) che non sono legate a nessun model ID - quindi non
    passano da engineImportTXD ma da uno shader (vedi client.lua). Il nome
    del png DEVE coincidere col nome della texture originale in game.

    - scanMeta(): funzione PURA, legge solo lo stato attuale del disco e
      calcola come DOVREBBE essere meta.xml + un elenco di checksum MD5
      (uno per file). Non scrive nulla e non riavvia nulla.
    - applyScan(scan): confronta il risultato con meta.xml e
      assets_checksum.txt attualmente su disco. Se qualcosa e' cambiato
      (file aggiunto, rimosso, o contenuto modificato a parita' di nome)
      riscrive meta.xml + assets_checksum.txt e riavvia il resource.
    - Un timer di autoscan (ogni AUTOSCAN_INTERVAL ms) chiama scanMeta() da
      solo. Per sicurezza una modifica viene applicata solo dopo essere
      risultata IDENTICA per due controlli consecutivi, cosi' non si
      riavvia mentre un file e' ancora a meta' di un upload/copia lento.
    - Comando manuale "objreload" per forzare subito il controllo.

    client.lua NON tocca il meta.xml: si limita a caricare/sostituire con le
    funzioni engine*, leggendo dinamicamente le stesse cartelle - quindi non
    va rigenerato, a differenza del replace.lua di cjreplace.
]]

local FOLDERS = { "obj", "skirts", "col", "ipl", "ide", "fx" }

-- ====================================================================
-- LETTURA FILE GREZZA + HASH (con cache per non ricalcolare l'md5 se la
-- dimensione del file non e' cambiata dall'ultimo controllo)
-- ====================================================================
local function readFileRaw(path)
    if not fileExists(path) then return nil end
    local f = fileOpen(path, true)
    if not f then return nil end
    local content = fileRead(f, fileGetSize(f))
    fileClose(f)
    return content
end

local sizeCache = {}
local hashCache = {}

local function fileHashCached(path)
    local content = readFileRaw(path)
    if not content then
        sizeCache[path] = nil
        hashCache[path] = nil
        return "MISSING"
    end
    local size = #content
    if sizeCache[path] == size and hashCache[path] then
        return hashCache[path]
    end
    local hash = md5(content)
    sizeCache[path] = size
    hashCache[path] = hash
    return hash
end

-- ====================================================================
-- SCANSIONE CARTELLE
-- ====================================================================
local function getFilesByExtension(folder, ext)
    -- pathListDir non accetta lo slash finale nel path (es. "obj/" fallisce,
    -- va passato "obj").
    local entries = pathListDir((folder:gsub("/+$", ""))) or {}
    local files = {}
    for _, entry in ipairs(entries) do
        if entry:match("%." .. ext .. "$") then
            table.insert(files, entry)
        end
    end
    return files
end

-- Come getFilesByExtension, ma case-insensitive: i file .IPL vengono spesso
-- esportati con estensione maiuscola (es. "chilliadM.IPL"), a differenza di
-- obj/skirts/col che sono sempre minuscoli.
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

local UPGRADE_PREFIXES = {
    "wg_", "spl_", "nto_", "bnt", "exh_", "lgt_", "rf_",
    "wheel_", "misc_", "bbb_", "fbb_", "fbmp_", "rbmp_",
    "bntr_", "bntl_", "stereo", "hydralics"
}

local function manualReplacementFolder(rep)
    if rep.type ~= "dff" then return "obj" end
    for _, prefix in ipairs(UPGRADE_PREFIXES) do
        if rep.file:find("^" .. prefix) then
            return "skirts"
        end
    end
    return "obj"
end

-- scanMeta(): legge SOLO lo stato attuale del disco e calcola l'elenco di
-- file che objreplace deve dichiarare, il nuovo meta.xml e i relativi
-- checksum. Funzione pura: nessuna scrittura, nessun riavvio.
local function scanMeta()
    local files = {}
    local seen = {}

    local function addFile(path)
        if not seen[path] then
            seen[path] = true
            table.insert(files, path)
        end
    end

    -- Le sostituzioni manuali vanno sempre dichiarate, a prescindere dal
    -- fatto che il nome esista o meno nella lista IDE - ma solo se il file
    -- esiste davvero sul disco.
    for _, rep in ipairs(manualReplacements) do
        local path = manualReplacementFolder(rep) .. "/" .. rep.file
        if fileExists(path) then
            addFile(path)
        end
    end

    -- obj/*.txd: dichiarati SEMPRE, a prescindere dal fatto che il nome sia
    -- gia' noto nella lista IDE ufficiale. Se un file sta in questa
    -- cartella e' perche' serve al resource - vale sia per le sostituzioni
    -- vanilla sia per i TXD di oggetti custom (definiti in un .ide o
    -- rilevati automaticamente da client.lua tramite gli .ipl). Se
    -- restasse escluso qui, il client non lo riceverebbe mai e risulterebbe
    -- "mancante" anche se presente sul disco del server.
    for _, file in ipairs(getFilesByExtension("obj", "txd")) do
        addFile("obj/" .. file)
    end

    -- obj/*.dff: idem, sempre dichiarati (vanilla + custom).
    for _, file in ipairs(getFilesByExtension("obj", "dff")) do
        addFile("obj/" .. file)
    end

    -- skirts/*.dff (upgrade veicoli): idem, sempre dichiarati.
    for _, file in ipairs(getFilesByExtension("skirts", "dff")) do
        addFile("skirts/" .. file)
    end

    -- col/*.col: idem, sempre dichiarati.
    for _, file in ipairs(getFilesByExtension("col", "col")) do
        addFile("col/" .. file)
    end

    -- ipl/*.ipl (o .IPL): mappe di piazzamento oggetti, sempre dichiarate
    -- tutte (non dipendono dalla lista IDE: ogni file trovato viene incluso
    -- cosi' come sta, e' client.lua che poi lo legge e piazza gli oggetti).
    for _, file in ipairs(getFilesByExtensionCI("ipl", "ipl")) do
        addFile("ipl/" .. file)
    end

    -- ide/*.ide (o .IDE): definizioni di oggetti custom (ID, nome dff, nome
    -- txd) usate insieme agli .ipl per aggiungere oggetti NUOVI non presenti
    -- nel gioco base. Come ipl/, ogni file trovato viene sempre dichiarato,
    -- e' client.lua che poi lo legge e decide cosa applicare.
    for _, file in ipairs(getFilesByExtensionCI("ide", "ide")) do
        addFile("ide/" .. file)
    end

    -- fx/*.png: texture "globali" del gioco (effectsPC.txd, particle.txd,
    -- sangue, fumo, esplosioni...) che non sono legate a nessun model ID e
    -- quindi non possono passare da engineImportTXD come obj/skirts/col.
    -- Applicate via shader in client.lua, in base al NOME del file (che deve
    -- coincidere col nome della texture originale) - sempre dichiarate,
    -- nessuna lista IDE coinvolta, esattamente come ipl/ide.
    for _, file in ipairs(getFilesByExtensionCI("fx", "png")) do
        addFile("fx/" .. file)
    end

    table.sort(files)

    -- Checksum di ogni file effettivamente dichiarato, cosi' ci accorgiamo
    -- se il CONTENUTO di un file gia' noto (stesso nome/path) e' cambiato.
    local checksumLines = {}
    for _, path in ipairs(files) do
        table.insert(checksumLines, path .. "=" .. fileHashCached(path))
    end
    local checksums = table.concat(checksumLines, "\n")

    -- Ricostruzione completa di meta.xml (stessa struttura dell'originale).
    local newMeta = [[<meta>
    <info description="object replace" name="objreplace" type="script" version="1.1" author="Fanta" />
    <min_mta_version client="1.6.0-9.22470" server="1.6.0-9.22470" />
    <download_priority_group>-1</download_priority_group>

    <!-- data.lua: dati statici (lista IDE, mappe, sostituzioni manuali), gira su server e client -->
    <script type="shared" src="data.lua" cache="false" />
    <!-- server.lua: tiene sincronizzato questo meta.xml con i file reali su disco e riavvia il resource da solo -->
    <script type="server" src="server.lua" />
    <!-- client.lua: applica le sostituzioni con le funzioni engine* -->
    <script type="client" src="client.lua" />
    <!-- shader condiviso per le sostituzioni fx/*.png via engineApplyShaderToWorldTexture -->
    <file src="shader/texreplace.fx" />

    <!--
        Richiede il permesso per potersi riavviare da sola quando server.lua
        aggiorna meta.xml. Il server admin deve approvarla una volta sola.
    -->
    <aclrequest>
        <right name="function.restartResource" access="true"></right>
    </aclrequest>

    <!--
        Elenco file generato automaticamente da server.lua: NON modificare a
        mano, viene riscritto ad ogni scansione (avvio resource o autoscan
        periodico). Aggiungi/rimuovi semplicemente i file nelle cartelle
        obj/, skirts/, col/, ipl/, ide/, fx/: se ne accorge da solo ed il
        resource si riavvia automaticamente. Per fx/ il nome del png deve
        coincidere col nome della texture originale del gioco (vedi client.lua).
    -->
]]
    for _, path in ipairs(files) do
        newMeta = newMeta .. string.format('    <file type="client" src="%s" />\n', path)
    end
    newMeta = newMeta .. "</meta>"

    return {
        files = files,
        total = #files,
        metaXml = newMeta,
        checksums = checksums,
    }
end

-- ====================================================================
-- DIFF LOG (mostra esattamente cosa e' cambiato tra una scansione e l'altra)
-- ====================================================================
local function extractMetaFiles(metaText)
    local files = {}
    for path in (metaText or ""):gmatch('<file[^>]-src="([^"]+)"') do
        files[path] = true
    end
    return files
end

local function logFileDiff(oldMetaText, newFiles)
    local oldFiles = extractMetaFiles(oldMetaText)
    local newSet = {}
    for _, path in ipairs(newFiles) do newSet[path] = true end

    for path in pairs(oldFiles) do
        if not newSet[path] then
            outputDebugString("[objreplace] File RIMOSSO rilevato: " .. path .. " -> tolto da meta.xml/checksum.", 3)
        end
    end
    for path in pairs(newSet) do
        if not oldFiles[path] then
            outputDebugString("[objreplace] File NUOVO rilevato: " .. path .. " -> aggiunto a meta.xml/checksum.", 3)
        end
    end
end

-- ====================================================================
-- APPLICA LA SCANSIONE: scrive meta.xml + assets_checksum.txt e riavvia
-- il resource SOLO se qualcosa e' effettivamente cambiato.
-- Ritorna true se ha riavviato, false se non c'era nulla da fare.
-- ====================================================================
local function applyScan(scan)
    local oldChecksums = readFileRaw("assets_checksum.txt") or ""
    local oldMeta = readFileRaw("meta.xml") or ""

    local needRestart = false

    if scan.checksums ~= oldChecksums then
        needRestart = true
        outputDebugString("[objreplace] Contenuto di uno o piu' file cambiato (stesso nome) -> riavvio necessario.", 3)
    end

    if scan.metaXml ~= oldMeta then
        needRestart = true
    end

    if not needRestart then
        outputDebugString("[objreplace] Nessuna modifica rilevata, nessun riavvio.", 3)
        return false
    end

    logFileDiff(oldMeta, scan.files)

    local mf = fileCreate("meta.xml")
    if mf then
        fileWrite(mf, scan.metaXml)
        fileClose(mf)
    else
        outputDebugString("[objreplace] ERRORE: impossibile scrivere meta.xml!", 255, 0, 0)
        return false
    end

    local cf = fileCreate("assets_checksum.txt")
    if cf then
        fileWrite(cf, scan.checksums)
        fileClose(cf)
    end

    outputDebugString("[objreplace] meta.xml aggiornato. Totale file dichiarati: " .. scan.total .. ". Riavvio del resource...", 0, 255, 0)

    setTimer(function()
        if hasObjectPermissionTo(resource, "function.restartResource", true) then
            local ok = restartResource(resource)
            if ok then
                outputDebugString("[objreplace] Risorsa riavviata con successo, modifiche applicate.", 3)
            else
                outputDebugString("!! [objreplace] ERRORE: meta.xml e' stato aggiornato sul disco, ma il riavvio automatico e' FALLITO.", 1)
            end
        else
            outputDebugString("[objreplace] ATTENZIONE: questo resource non ha il permesso 'function.restartResource'.", 255, 255, 0)
            outputDebugString("[objreplace] Aggiungilo al gruppo giusto nell'ACL, oppure riavvia manualmente ('restart objreplace') per applicare le modifiche gia' scritte in meta.xml.", 255, 255, 0)
        end
    end, 500, 1)

    return true
end

-- ====================================================================
-- AUTOSCAN AUTOMATICO
-- Ogni AUTOSCAN_INTERVAL ms controlla obj/, skirts/, col/, ipl/, ide/, fx/ da solo. Non
-- serve piu' fermare/riavviare il resource a mano: basta copiare i file
-- e aspettare. Una modifica viene applicata solo dopo essere risultata
-- IDENTICA per due controlli consecutivi (protezione contro upload/copie
-- lente ancora in corso, es. FTP/SFTP).
-- ====================================================================
local AUTOSCAN_INTERVAL = 8000 -- ms tra un controllo automatico e l'altro
local pendingChecksums = nil

local function autoCheck()
    local ok, scan = pcall(scanMeta)
    if not ok then
        outputDebugString("[objreplace] Errore durante la scansione automatica: " .. tostring(scan), 1)
        return
    end

    local oldChecksums = readFileRaw("assets_checksum.txt") or ""

    if scan.checksums == oldChecksums then
        pendingChecksums = nil
        return
    end

    if pendingChecksums == scan.checksums then
        outputDebugString("[objreplace] Modifica confermata (stabile su 2 controlli), applico e riavvio...", 3)
        applyScan(scan)
        pendingChecksums = nil
    else
        pendingChecksums = scan.checksums
        outputDebugString("[objreplace] Rilevato un file nuovo/modificato in obj/, skirts/, col/, ipl/ o ide/, verifico tra "
            .. math.floor(AUTOSCAN_INTERVAL / 1000) .. "s che la copia sia completa...", 3)
    end
end

-- Comando manuale (console o in game da un admin con diritto su
-- restartResource) per forzare subito il controllo, senza aspettare
-- l'autoscan.
addCommandHandler("objreload", function(playerSource)
    if playerSource and isElement(playerSource) then
        if not hasObjectPermissionTo(playerSource, "function.restartResource", false) then
            outputChatBox("#FF0000[objreplace] #FFFFFFNon hai il permesso per usare questo comando.", playerSource, 255, 255, 255, true)
            return
        end
    end

    local ok, scan = pcall(scanMeta)
    if not ok then
        outputDebugString("[objreplace] Errore: " .. tostring(scan), 1)
        return
    end

    pendingChecksums = nil
    local changed = applyScan(scan)

    if playerSource and isElement(playerSource) then
        if changed then
            outputChatBox("#00FF00[objreplace] #FFFFFFModifiche trovate, riavvio in corso...", playerSource, 255, 255, 255, true)
        else
            outputChatBox("#FFFF00[objreplace] #FFFFFFNessuna modifica da applicare.", playerSource, 255, 255, 255, true)
        end
    end
end)

addEventHandler("onResourceStart", resourceRoot, function()
    local ok, scan = pcall(scanMeta)
    if ok then
        applyScan(scan)
    else
        outputDebugString("[objreplace] Errore in scanMeta: " .. tostring(scan), 1)
    end
    setTimer(autoCheck, AUTOSCAN_INTERVAL, 0)
end)