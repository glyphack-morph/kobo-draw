--[[
Registers every module of this plugin under the "kobodraw." prefix in
package.preload, so plugin modules never collide with KOReader modules or
with other plugins that use the same short file names.
]]

local MODULES = {
    "arrowhead",
    "book",
    "book_pictures",
    "book_pictures_ui",
    "book_ui",
    "boundtext",
    "canvas_book",
    "canvas_clip",
    "cards",
    "crop",
    "crop_ui",
    "discovery",
    "docjson",
    "canvas_pictures",
    "canvas_tools",
    "canvas_widget",
    "excalidraw",
    "file_sync",
    "geometry",
    "groups",
    "help",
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
    "paired_macs",
    "pairing",
    "paper",
    "perf",
    "picturebench",
    "picturebench_ui",
    "picture_viewer",
    "protocol",
    "raster",
    "render",
    "scroll",
    "selection",
    "snap",
    "settings",
    "share",
    "share_png",
    "share_ui",
    "smtp",
    "spatial",
    "speedtest",
    "speedtest_ui",
    "store",
    "stored_copy",
    "stretch",
    "style",
    "sync",
    "sync_now",
    "tls",
    "toolbar",
    "update_ui",
    "updater",
    "verified_tls",
    "writebox",
}

local Loader = {}

function Loader.register(dir)
    -- The plugin folder, for modules that read files shipped with it.
    package.preload["kobodraw.plugin_dir"] = function() return dir end
    for _, name in ipairs(MODULES) do
        local key = "kobodraw." .. name
        if not package.preload[key] then
            local path = dir .. "/" .. name .. ".lua"
            package.preload[key] = function()
                return dofile(path)
            end
        end
    end
end

return Loader
