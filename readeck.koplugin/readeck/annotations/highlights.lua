local Highlights = {}

local READECK_HIGHLIGHT_COLORS = {
    blue = "blue",
    cyan = "blue",
    gray = "yellow",
    green = "green",
    none = "none",
    olive = "green",
    orange = "yellow",
    purple = "blue",
    red = "red",
    yellow = "yellow",
}

local KOREADER_HIGHLIGHT_COLORS = {
    blue = "blue",
    green = "green",
    none = "none",
    red = "red",
    yellow = "yellow",
}

local MAX_NOTE_LENGTH = 1024

local UNSAFE_BOUNDARY_ELEMENTS = {
    area = true,
    base = true,
    br = true,
    col = true,
    embed = true,
    hr = true,
    img = true,
    input = true,
    link = true,
    meta = true,
    param = true,
    source = true,
    track = true,
    wbr = true,
}

local function split_path(selector)
    local parts = {}
    for part in tostring(selector or ""):gmatch("[^/]+") do
        table.insert(parts, part)
    end
    return parts
end

function Highlights.selector_last_element(selector)
    local last
    for _, part in ipairs(split_path(selector)) do
        last = part
    end
    if not last then
        return nil
    end
    return tostring(last):match("^([^%[]+)"):lower()
end

function Highlights.is_safe_boundary_selector(selector)
    local element = Highlights.selector_last_element(selector)
    return element ~= nil and not UNSAFE_BOUNDARY_ELEMENTS[element]
end

function Highlights.selector_parent(selector)
    return tostring(selector or ""):match("^(.*)/[^/]+$") or ""
end

function Highlights.text_length(text)
    text = tostring(text or "")
    local count = 0
    for i = 1, #text do
        local byte = text:byte(i)
        if byte < 128 or byte >= 192 then
            count = count + 1
        end
    end
    return count
end

function Highlights.clean_selector(selector)
    if not selector then
        return ""
    end
    return tostring(selector)
        :gsub("/body/DocFragment/body/main/", "")
        :gsub("/text%(%)%[%d+%]$", "")
        :gsub("/text%(%)$", "")
end

local XPOINTER_ROOT = "/body/DocFragment/body/main/"

local function step_key(part)
    local name, index = part:match("^([^%[]+)%[(%d+)%]$")
    return (name or part) .. "[" .. (index or "1") .. "]"
end

-- Walks the text nodes of the element at selector in the article XHTML below <main>, in
-- document order. Calls visit(child_path, n, length) for each, where child_path is the path
-- below the element ("" for its own text) and n is the node's index in that parent.
-- Returns the first value visit returns, or nil.
local function walk_text_nodes(html, selector, visit)
    local root_at = type(html) == "string" and html:find("<main[%s>]")
    if not root_at then
        return nil
    end
    local steps = {}
    for _, part in ipairs(split_path(selector)) do
        table.insert(steps, step_key(part))
    end
    local target = "/" .. table.concat(steps, "/")
    local stack = { { path = "", counts = {}, texts = 0 } }
    local target_depth

    local pos = html:find(">", root_at, true) + 1
    while true do
        local lt = html:find("<", pos, true)
        if not lt then
            break
        end
        local frame = stack[#stack]
        local raw = html:sub(pos, lt - 1)
        if target_depth and raw ~= "" then
            frame.texts = frame.texts + 1
            local length = Highlights.text_length((raw:gsub("&[#%w]+;", "x")))
            local result = visit(frame.path:sub(#target + 1), frame.texts, length)
            if result ~= nil then
                return result
            end
        end
        if html:sub(lt, lt + 3) == "<!--" then
            pos = (html:find("-->", lt, true) or #html) + 3
        else
            local gt = html:find(">", lt, true)
            if not gt then
                break
            end
            local tag = html:sub(lt + 1, gt - 1)
            pos = gt + 1
            local closing, name = tag:match("^(/?)([%w:_-]+)")
            if closing == "/" then
                if #stack == 1 or #stack == target_depth then
                    break
                end
                table.remove(stack)
            elseif name then
                frame.counts[name] = (frame.counts[name] or 0) + 1
                if not (tag:sub(-1) == "/" or UNSAFE_BOUNDARY_ELEMENTS[name]) then
                    local path = frame.path .. "/" .. name .. "[" .. frame.counts[name] .. "]"
                    table.insert(stack, { path = path, counts = {}, texts = 0 })
                    if path == target then
                        target_depth = #stack
                    end
                end
            end
        end
    end
    return nil
end

-- Readeck counts an offset in the element's whole text, CRE in one text node.
-- Finds that text node in the article XHTML below <main> and returns
-- "<selector>/<child path>/text()[n].<offset>", or nil when the element is not found.
function Highlights.text_point(html, selector, offset, is_end)
    offset = tonumber(offset)
    if not offset then
        return nil
    end
    local last
    local function point(child_path, n, at)
        local node = n == 1 and "text()" or "text()[" .. n .. "]"
        return selector .. child_path .. "/" .. node .. "." .. at
    end
    -- An offset past the element's text ends in its last text node.
    return walk_text_nodes(html, selector, function(child_path, n, length)
        if offset < length or (is_end and offset == length) then
            return point(child_path, n, offset)
        end
        offset = offset - length
        last = point(child_path, n, length)
    end) or last
end

-- The reverse of text_point: converts a CRE offset in "<selector>/text()[n]" to the
-- offset in the element's whole text, as Readeck counts it (#31). Returns nil when the
-- selector does not end in a text node or the article has no such node.
function Highlights.element_offset(html, selector, offset)
    selector = tostring(selector or ""):gsub(XPOINTER_ROOT, "")
    local element, n = selector:match("^(.*)/text%(%)%[(%d+)%]$")
    element = element or selector:match("^(.*)/text%(%)$")
    n = tonumber(n) or 1
    offset = tonumber(offset)
    if not (element and offset) then
        return nil
    end
    local before = 0
    return walk_text_nodes(html, element, function(child_path, index, length)
        if child_path == "" and index == n then
            return before + offset
        end
        before = before + length
    end)
end

function Highlights.normalize_selector(selector)
    if not selector then
        return ""
    end

    local parts = {}
    for _, part in ipairs(split_path(selector)) do
        if not part:find("%[") then
            part = part .. "[1]"
        end
        table.insert(parts, part)
    end

    return table.concat(parts, "/"):gsub("%[(%d+)%]", function(d)
        return string.format("[%05d]", tonumber(d))
    end)
end

function Highlights.compare_points(s1, o1, s2, o2)
    local norm_s1 = Highlights.normalize_selector(s1)
    local norm_s2 = Highlights.normalize_selector(s2)

    if norm_s1 < norm_s2 then
        return -1
    end
    if norm_s1 > norm_s2 then
        return 1
    end

    o1 = tonumber(o1) or 0
    o2 = tonumber(o2) or 0
    if o1 < o2 then
        return -1
    end
    if o1 > o2 then
        return 1
    end
    return 0
end

function Highlights.overlap(h1, h2)
    if not (h1 and h1.start_selector and h1.end_selector and h1.start_offset and h1.end_offset) then
        return false
    end
    if not (h2 and h2.start_selector and h2.end_selector and h2.start_offset and h2.end_offset) then
        return false
    end

    local h2_start_s, h2_start_o, h2_end_s, h2_end_o
    local clean_s1 = Highlights.clean_selector(h2.start_selector)
    local clean_s2 = Highlights.clean_selector(h2.end_selector)
    if Highlights.compare_points(clean_s1, h2.start_offset, clean_s2, h2.end_offset) <= 0 then
        h2_start_s, h2_start_o, h2_end_s, h2_end_o = clean_s1, h2.start_offset, clean_s2, h2.end_offset
    else
        h2_start_s, h2_start_o, h2_end_s, h2_end_o = clean_s2, h2.end_offset, clean_s1, h2.start_offset
    end

    local start1_before_end2 = Highlights.compare_points(h1.start_selector, h1.start_offset, h2_end_s, h2_end_o) < 0
    local start2_before_end1 = Highlights.compare_points(h2_start_s, h2_start_o, h1.end_selector, h1.end_offset) < 0

    return start1_before_end2 and start2_before_end1
end

function Highlights.local_matches_remote_id(local_highlight, remote_highlight)
    return remote_highlight
        and remote_highlight.id
        and local_highlight
        and tostring(local_highlight.readeck_annotation_id or "") == tostring(remote_highlight.id)
end

function Highlights.normalize_note(note)
    note = type(note) == "string" and note or ""
    if #note > MAX_NOTE_LENGTH then
        note = note:sub(1, MAX_NOTE_LENGTH)
    end
    return note
end

function Highlights.local_note(local_highlight, profile)
    if not (profile and profile.notes) then
        return nil
    end
    return Highlights.normalize_note(local_highlight and local_highlight.note)
end

function Highlights.remote_note(remote_highlight, profile)
    if not (profile and profile.notes) then
        return nil
    end
    return Highlights.normalize_note(remote_highlight and remote_highlight.note)
end

function Highlights.local_color(local_highlight, profile)
    local color = READECK_HIGHLIGHT_COLORS[tostring(local_highlight and local_highlight.color or ""):lower()]
        or "yellow"
    if color == "none" and not (profile and profile.none_color) then
        return "yellow"
    end
    return color
end

function Highlights.remote_color(remote_highlight, profile)
    local color = READECK_HIGHLIGHT_COLORS[tostring(remote_highlight and remote_highlight.color or ""):lower()]
        or "yellow"
    if color == "none" and not (profile and profile.none_color) then
        return "yellow"
    end
    return color
end

function Highlights.remote_color_to_local(color)
    return KOREADER_HIGHLIGHT_COLORS[tostring(color or ""):lower()] or "yellow"
end

function Highlights.apply_sync_snapshot(local_highlight, source, profile)
    if type(local_highlight) ~= "table" or type(source) ~= "table" then
        return
    end
    if profile and profile.notes then
        local_highlight.readeck_synced_note = Highlights.remote_note(source, profile) or ""
    else
        local_highlight.readeck_synced_note = nil
    end
    local_highlight.readeck_synced_color = Highlights.remote_color(source, profile)
    local_highlight.readeck_synced_at = os.date("%Y-%m-%d %H:%M:%S")
end

function Highlights.merge_notes(local_note, remote_note)
    local_note = Highlights.normalize_note(local_note)
    remote_note = Highlights.normalize_note(remote_note)
    if local_note == remote_note then
        return local_note
    end
    if local_note == "" then
        return remote_note
    end
    if remote_note == "" then
        return local_note
    end
    return Highlights.normalize_note("KOReader note:\n" .. local_note .. "\n\nReadeck note:\n" .. remote_note)
end

function Highlights.set_local_note(local_highlight, note)
    note = Highlights.normalize_note(note)
    local current = Highlights.normalize_note(local_highlight.note)
    if current == note then
        return false
    end
    local_highlight.note = note ~= "" and note or nil
    return true
end

function Highlights.set_local_color(local_highlight, remote_color)
    local local_color = Highlights.remote_color_to_local(remote_color)
    local current = local_highlight.color or "yellow"
    if current == local_color then
        return false
    end
    local_highlight.color = local_color
    return true
end

function Highlights.plan_linked_sync(local_highlight, remote_highlight, profile, policy)
    profile = profile or {}
    policy = policy or "merge"

    local local_note = Highlights.local_note(local_highlight, profile)
    local remote_note = Highlights.remote_note(remote_highlight, profile)
    local final_note = local_note
    local note_conflict = false

    if profile.notes then
        if policy == "remote_wins" then
            final_note = remote_note
        elseif policy == "local_wins" then
            final_note = local_note
        else
            local base_note = type(local_highlight.readeck_synced_note) == "string"
                    and Highlights.normalize_note(local_highlight.readeck_synced_note)
                or nil
            if base_note then
                local local_changed = local_note ~= base_note
                local remote_changed = remote_note ~= base_note
                if local_changed and remote_changed and local_note ~= remote_note then
                    final_note = Highlights.merge_notes(local_note, remote_note)
                    note_conflict = true
                elseif remote_changed then
                    final_note = remote_note
                else
                    final_note = local_note
                end
            elseif local_note == remote_note then
                final_note = local_note
            elseif local_note == "" or remote_note == "" then
                final_note = local_note ~= "" and local_note or remote_note
            else
                final_note = Highlights.merge_notes(local_note, remote_note)
                note_conflict = true
            end
        end
    end

    local local_color = Highlights.local_color(local_highlight, profile)
    local remote_color = Highlights.remote_color(remote_highlight, profile)
    local final_color = local_color
    local color_conflict = false

    if policy == "remote_wins" then
        final_color = remote_color
    elseif policy == "local_wins" then
        final_color = local_color
    else
        local base_color = type(local_highlight.readeck_synced_color) == "string"
                and Highlights.remote_color({ color = local_highlight.readeck_synced_color }, profile)
            or nil
        if base_color then
            local local_changed = local_color ~= base_color
            local remote_changed = remote_color ~= base_color
            if local_changed and remote_changed and local_color ~= remote_color then
                final_color = local_color
                color_conflict = true
            elseif remote_changed then
                final_color = remote_color
            else
                final_color = local_color
            end
        elseif local_color ~= remote_color then
            final_color = local_color
            color_conflict = true
        end
    end

    local local_update = {}
    if profile.notes and final_note ~= local_note then
        local_update.note = final_note
    end
    if final_color ~= local_color then
        local_update.color = final_color
    end

    local remote_update
    if (profile.notes and final_note ~= remote_note) or final_color ~= remote_color then
        remote_update = {
            color = final_color,
        }
        if profile.notes then
            remote_update.note = final_note
        end
    end

    return {
        local_update = next(local_update) ~= nil and local_update or nil,
        remote_update = remote_update,
        snapshot = {
            note = final_note,
            color = final_color,
        },
        conflict = note_conflict or color_conflict,
    }
end

function Highlights.remote_to_local_annotation(remote_highlight, profile, html)
    if type(remote_highlight) ~= "table" then
        return nil, "invalid_annotation"
    end

    local start_selector = Highlights.clean_selector(remote_highlight.start_selector)
    local end_selector = Highlights.clean_selector(remote_highlight.end_selector)
    local start_offset = tonumber(remote_highlight.start_offset)
    local end_offset = tonumber(remote_highlight.end_offset)
    if start_selector == "" or end_selector == "" or start_offset == nil or end_offset == nil then
        return nil, "invalid_position"
    end

    if Highlights.compare_points(start_selector, start_offset, end_selector, end_offset) > 0 then
        start_selector, end_selector = end_selector, start_selector
        start_offset, end_offset = end_offset, start_offset
    end

    if
        not Highlights.is_safe_boundary_selector(start_selector)
        or not Highlights.is_safe_boundary_selector(end_selector)
    then
        return nil, "unsupported_selector"
    end

    local text = type(remote_highlight.text) == "string" and remote_highlight.text or ""
    local note = type(remote_highlight.note) == "string" and remote_highlight.note or nil
    if note == "" then
        note = nil
    end

    local datetime = remote_highlight.created or remote_highlight.updated
    if type(datetime) == "string" then
        datetime = datetime:gsub("T", " "):gsub("Z$", ""):gsub("%.%d+", "")
    else
        datetime = nil
    end

    local color = Highlights.remote_color_to_local(remote_highlight.color)
    -- Without the article HTML, text() is the first text node, so the offset is exact only
    -- when the element starts with its text (#31).
    local pos0 = XPOINTER_ROOT
        .. (
            Highlights.text_point(html, start_selector, start_offset, false)
            or start_selector .. "/text()." .. start_offset
        )
    local pos1 = XPOINTER_ROOT
        .. (Highlights.text_point(html, end_selector, end_offset, true) or end_selector .. "/text()." .. end_offset)

    local local_annotation = {
        page = pos0,
        pos0 = pos0,
        pos1 = pos1,
        text = text,
        datetime = datetime,
        drawer = "lighten",
        color = color,
        note = note,
        readeck_annotation_id = remote_highlight.id,
    }
    if profile then
        Highlights.apply_sync_snapshot(local_annotation, remote_highlight, profile)
    end
    return local_annotation
end

function Highlights.build_payload(h, profile, html)
    profile = profile or {}
    if type(h) ~= "table" or not h.drawer or type(h.pos0) ~= "string" or type(h.pos1) ~= "string" then
        return nil, "invalid_annotation"
    end

    local start_selector, start_offset = h.pos0:match("(.*)%.(%d+)")
    local end_selector, end_offset = h.pos1:match("(.*)%.(%d+)")
    if not (start_selector and start_offset and end_selector and end_offset) then
        return nil, "invalid_position"
    end

    -- Without the article HTML, the text node offset is sent as is (#31).
    local s_offset = Highlights.element_offset(html, start_selector, start_offset) or tonumber(start_offset)
    local e_offset = Highlights.element_offset(html, end_selector, end_offset) or tonumber(end_offset)
    start_selector = Highlights.clean_selector(start_selector)
    end_selector = Highlights.clean_selector(end_selector)

    if start_selector == "" or end_selector == "" then
        return nil, "unsupported_selector"
    end

    if Highlights.compare_points(start_selector, s_offset, end_selector, e_offset) > 0 then
        start_selector, end_selector = end_selector, start_selector
        s_offset, e_offset = e_offset, s_offset
    end

    local text_length = Highlights.text_length(h.text)
    local same_parent = Highlights.selector_parent(start_selector) == Highlights.selector_parent(end_selector)
    if not Highlights.is_safe_boundary_selector(start_selector) then
        if same_parent and Highlights.is_safe_boundary_selector(end_selector) then
            start_selector = end_selector
            s_offset = math.max(0, e_offset - text_length)
        else
            return nil, "unsupported_selector"
        end
    end
    if not Highlights.is_safe_boundary_selector(end_selector) then
        if same_parent and Highlights.is_safe_boundary_selector(start_selector) then
            end_selector = start_selector
            e_offset = s_offset + text_length
        else
            return nil, "unsupported_selector"
        end
    end

    local note = Highlights.normalize_note(h.note)
    local color = Highlights.local_color(h, profile)

    local payload = {
        text = h.text,
        color = color,
        start_selector = start_selector,
        start_offset = s_offset,
        end_selector = end_selector,
        end_offset = e_offset,
    }

    if profile.notes then
        payload.note = note
    end

    return payload
end

function Highlights.build_update_payload(h, profile, values)
    profile = profile or {}
    values = values or {}
    local color = values.color or Highlights.local_color(h, profile)
    if color == "none" and not profile.none_color then
        color = "yellow"
    end

    local payload = {
        color = color,
    }
    if profile.notes then
        payload.note = Highlights.normalize_note(values.note ~= nil and values.note or h.note)
    end
    return payload
end

return Highlights
