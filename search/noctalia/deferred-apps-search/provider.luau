-- Launcher provider of Get Apps: `/get video editor`
--
-- Searching is offline and never starts anything. Enter hands the app to
-- `deferred-apps open`, which asks before the first download.

-- The Nix package puts the full path of its own command here
local PACKAGED = ""
local LIMIT = "20"

type App = {
    attribute: string,
    name: string,
    generic: string?,
    description: string?,
    icon: string?,
    unfree: boolean?,
    size_upto: number?,
    state: string?,
    needs_module: string?,
    limited: boolean?,
}

local latest = ""

local function command(): string?
    if PACKAGED ~= "" and noctalia.commandExists(PACKAGED) then
        return PACKAGED
    end
    return if noctalia.commandExists("deferred-apps") then "deferred-apps" else nil
end

-- A row that only says something. Its empty id makes onActivate do nothing.
local function note(text: string, title: string, subtitle: string, glyph: string)
    launcher.setResults(text, { { id = "", title = title, subtitle = subtitle, glyph = glyph } })
end

local function size(bytes: number): string
    if bytes < 1e6 then
        return "under 1 MB"
    elseif bytes < 1e9 then
        return string.format("%.0f MB", bytes / 1e6)
    end
    return string.format("%.1f GB", bytes / 1e9)
end

local function status(app: App): string
    if app.state == "ready" then
        return "Ready"
    elseif app.needs_module then
        return "Needs a system setting"
    elseif app.limited then
        return "Limited in the sandbox"
    elseif app.unfree then
        return "Proprietary"
    elseif app.size_upto then
        return "Up to " .. size(app.size_upto)
    end
    return "Size unknown"
end

local function row(app: App)
    local about = app.generic or ""
    if about == "" then
        about = app.description or ""
    end
    return {
        id = app.attribute,
        title = app.name,
        -- The status comes first, because long rows are cut at the end
        subtitle = status(app) .. (if about ~= "" then " · " .. about else ""),
        icon = app.icon,
        glyph = if app.icon == nil then "package" else nil,
    }
end

function onQuery(text: string)
    latest = text
    local program = command()
    if program == nil then
        note(text, "The command deferred-apps was not found",
            "Turn on the app search of Deferred Apps, then restart Noctalia", "alert-triangle")
        return
    end

    local words = noctalia.string.trim(text)
    if #words < 2 then
        note(text, "Type what you need", "For example: video editor", "search")
        return
    end

    noctalia.runAsync({ program, "search", "--json", "--limit", LIMIT, "--", words }, function(result)
        if text ~= latest then
            return -- the user has typed on
        end
        local answer = if result.exitCode == 0 then noctalia.json.decode(result.stdout) else nil
        if type(answer) ~= "table" or type(answer.results) ~= "table" then
            noctalia.log("deferred-apps search failed: " .. tostring(result.stderr))
            note(text, "The search failed", "Run “deferred-apps search " .. words .. "” in a terminal", "alert-triangle")
            return
        end
        if #answer.results == 0 then
            note(text, "No app found", "Try other words", "mood-empty")
            return
        end
        local rows = {}
        if answer.blocked then
            table.insert(rows, {
                id = "",
                title = "Apps cannot be started here yet",
                subtitle = "Pick one to see the missing setting of " .. tostring(answer.blocked),
                glyph = "lock",
            })
        end
        for _, app in answer.results do
            table.insert(rows, row(app))
        end
        launcher.setResults(text, rows)
    end)
end

function onActivate(id: string)
    local program = command()
    if id == "" or program == nil then
        return
    end
    -- Without a callback: Noctalia ends a process with a callback after a minute
    -- at most, and a download can take longer
    noctalia.runAsync({ program, "open", id })
end
