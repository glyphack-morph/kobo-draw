--[[
Registers every module of this plugin under the "kobodraw." prefix in
package.preload, so plugin modules never collide with KOReader modules or
with other plugins that use the same short file names.
]]

local MODULES = {
    "arrowhead",
    "boundtext",
    "canvas_pictures",
    "canvas_widget",
    "excalidraw",
    "file_sync",
    "geometry",
    "groups",
    "help",
    "image_files",
    "images",
    "ink",
    "json",
    "jsoncodec",
    "messages",
    "notes_browser",
    "paired_macs",
    "pairing",
    "protocol",
    "render",
    "selection",
    "settings",
    "store",
    "style",
    "sync",
    "sync_now",
    "tls",
    "toolbar",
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
