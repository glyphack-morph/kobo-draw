--[[
Registers every module of this plugin under the "kobodraw." prefix in
package.preload, so plugin modules never collide with KOReader modules or
with other plugins that use the same short file names. A module is read
from its file the first time it is required.

An update replaces the plugin folder while this version keeps running
until KOReader restarts ("Restart later"), so a module first required
after it would come from the new version, next to old modules already
loaded. Loader.freeze, called just before the update, compiles every
module not loaded yet into package.preload, so until the restart every
module is this version's. Compiling runs no module code and costs a
fraction of a second, once per update; nothing changes at plugin start.
The files that are not modules are kept by their own modules at the same
moment (update_ui.lua): the toolbar renders every icon and the picture
test reads its pictures into memory.
]]

local Loader = {}

Loader.MODULES = {
    "arrowhead",
    "book",
    "book_pictures",
    "book_pictures_ui",
    "book_ui",
    "boundtext",
    "canvas_book",
    "canvas_pages",
    "canvas_clip",
    "canvas_column",
    "canvas_highlight",
    "canvas_places",
    "cards",
    "changes",
    "crop",
    "crop_ui",
    "deleted_browser",
    "deleted_notes",
    "discovery",
    "docjson",
    "canvas_pictures",
    "canvas_tools",
    "canvas_widget",
    "excalidraw",
    "file_sync",
    "flowing_page",
    "geometry",
    "groups",
    "help",
    "highlight_pages",
    "highlights",
    "https_get",
    "image_files",
    "images",
    "inflight",
    "ink",
    "json",
    "lasso",
    "jsoncodec",
    "mail_mime",
    "messages",
    "notes_browser",
    "pacing",
    "page_backdrop",
    "page_column",
    "page_ink",
    "page_lines",
    "page_words",
    "paren_marks",
    "page_notes",
    "paired_macs",
    "pairing",
    "page_overlay",
    "page_point",
    "paper",
    "pen_input",
    "perf",
    "picturebench",
    "picturebench_ui",
    "picture_viewer",
    "placed_ink",
    "places",
    "protocol",
    "raster",
    "render",
    "reports",
    "scroll",
    "selection",
    "snap",
    "settings",
    "share",
    "share_png",
    "share_ui",
    "sleep_send",
    "smtp",
    "spatial",
    "speedtest",
    "speedtest_ui",
    "store",
    "stored_copy",
    "stretch",
    "style",
    "sync",
    "sync_loop",
    "sync_now",
    "tls",
    "toolbar",
    "unpainted_taps",
    "update_ui",
    "updater",
    "verified_tls",
    "word_anchor",
    "writebox",
}

-- The file of each module this copy registered, by key.
local paths = {}

function Loader.register(dir)
    -- The plugin folder, for modules that read files shipped with it.
    package.preload["kobodraw.plugin_dir"] = function() return dir end
    -- This loader, for Loader.freeze.
    if not package.preload["kobodraw.loader"] then
        package.preload["kobodraw.loader"] = function() return Loader end
    end
    for _, name in ipairs(Loader.MODULES) do
        local key = "kobodraw." .. name
        if not package.preload[key] then
            local path = dir .. "/" .. name .. ".lua"
            paths[key] = path
            package.preload[key] = function()
                return dofile(path)
            end
        end
    end
end

-- Compiles every registered module that is not loaded yet into
-- package.preload, so a later require runs the code of the files as they
-- are now (see the top). A file that does not compile keeps being read
-- when required. Returns how many modules were compiled.
function Loader.freeze()
    local count = 0
    for key, path in pairs(paths) do
        if package.loaded[key] == nil then
            local chunk = loadfile(path)
            if chunk then
                package.preload[key] = chunk
                count = count + 1
            end
        end
    end
    return count
end

return Loader
