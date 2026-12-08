-- mcp_reaper_bridge.lua
-- Zero-dependency ReaScript Lua bridge for mcp-reaper (MCP Server for REAPER)
-- Runs inside REAPER via reaper.defer(), polling a JSON file-IPC queue.

local BRIDGE_VERSION = "0.1.0"

--------------------------------------------------------------------------------
-- Minimal, self-contained JSON encoder / decoder (Lua 5.3 / REAPER Lua)
--------------------------------------------------------------------------------
local json = {}

local escape_char_map = {
  ["\\"] = "\\\\",
  ["\""] = "\\\"",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

local escape_char_map_inv = { ["/" ] = "/" }
for k, v in pairs(escape_char_map) do
  escape_char_map_inv[v:sub(2)] = k
end

local function escape_char(c)
  return escape_char_map[c] or string.format("\\u%04x", c:byte())
end

local function encode_string(val)
  return '"' .. val:gsub('[%z\1-\31\\"]', escape_char) .. '"'
end

local function is_array(t)
  if type(t) ~= "table" then return false end
  local count = 0
  for k, _ in pairs(t) do
    if type(k) ~= "number" or k <= 0 or math.floor(k) ~= k then
      return false
    end
    count = count + 1
  end
  return count > 0 and count == #t
end

-- Marker metatable to force empty Lua table to serialize as JSON []
local EMPTY_ARRAY_MT = { __is_empty_array = true }
local function empty_array()
  return setmetatable({}, EMPTY_ARRAY_MT)
end

local function encode_value(val, stack)
  local t = type(val)
  if val == nil then
    return "null"
  elseif t == "boolean" then
    return val and "true" or "false"
  elseif t == "number" then
    if val ~= val or val == math.huge or val == -math.huge then
      return "null"
    end
    return string.format("%.14g", val)
  elseif t == "string" then
    return encode_string(val)
  elseif t == "table" then
    stack = stack or {}
    if stack[val] then error("circular reference in JSON encoding") end
    stack[val] = true
    local res
    local mt = getmetatable(val)
    if mt and mt.__is_empty_array and next(val) == nil then
      res = "[]"
    elseif is_array(val) then
      local parts = {}
      for i = 1, #val do
        parts[i] = encode_value(val[i], stack)
      end
      res = "[" .. table.concat(parts, ",") .. "]"
    else
      local parts = {}
      for k, v in pairs(val) do
        if type(k) == "string" or type(k) == "number" then
          parts[#parts + 1] = encode_string(tostring(k)) .. ":" .. encode_value(v, stack)
        end
      end
      res = "{" .. table.concat(parts, ",") .. "}"
    end
    stack[val] = nil
    return res
  else
    return encode_string(tostring(val))
  end
end

function json.encode(val)
  return encode_value(val, {})
end

local function decode_error(str, idx, msg)
  error(string.format("JSON decode error at pos %d: %s", idx, msg))
end

local function skip_ws(str, idx)
  local _, next_idx = str:find("^[ \t\r\n]*", idx)
  return (next_idx or idx - 1) + 1
end

local parse_value

local function parse_string(str, idx)
  local res = {}
  idx = idx + 1 -- skip opening quote
  while idx <= #str do
    local c = str:sub(idx, idx)
    if c == '"' then
      return table.concat(res), idx + 1
    elseif c == "\\" then
      idx = idx + 1
      local esc = str:sub(idx, idx)
      if esc == "u" then
        local hex = str:sub(idx + 1, idx + 4)
        local code = tonumber(hex, 16)
        if not code then decode_error(str, idx, "invalid unicode escape") end
        if code < 0x80 then
          res[#res + 1] = string.char(code)
        elseif code < 0x800 then
          res[#res + 1] = string.char(0xC0 + math.floor(code / 0x40), 0x80 + (code % 0x40))
        else
          res[#res + 1] = string.char(
            0xE0 + math.floor(code / 0x1000),
            0x80 + (math.floor(code / 0x40) % 0x40),
            0x80 + (code % 0x40)
          )
        end
        idx = idx + 5
      else
        local mapped = escape_char_map_inv[esc]
        if not mapped then decode_error(str, idx, "invalid escape char: " .. esc) end
        res[#res + 1] = mapped
        idx = idx + 1
      end
    else
      res[#res + 1] = c
      idx = idx + 1
    end
  end
  decode_error(str, idx, "unterminated string")
end

local function parse_number(str, idx)
  local s, e = str:find("^-?%d+%.?%d*[eE]?[+-]?%d*", idx)
  if not s then decode_error(str, idx, "invalid number") end
  local num = tonumber(str:sub(s, e))
  if not num then decode_error(str, idx, "invalid number") end
  return num, e + 1
end

local function parse_array(str, idx)
  local res = {}
  idx = skip_ws(str, idx + 1)
  if str:sub(idx, idx) == "]" then
    return res, idx + 1
  end
  while true do
    local val
    val, idx = parse_value(str, idx)
    res[#res + 1] = val
    idx = skip_ws(str, idx)
    local c = str:sub(idx, idx)
    if c == "]" then
      return res, idx + 1
    elseif c == "," then
      idx = skip_ws(str, idx + 1)
    else
      decode_error(str, idx, "expected ']' or ','")
    end
  end
end

local function parse_object(str, idx)
  local res = {}
  idx = skip_ws(str, idx + 1)
  if str:sub(idx, idx) == "}" then
    return res, idx + 1
  end
  while true do
    if str:sub(idx, idx) ~= '"' then
      decode_error(str, idx, "expected string key")
    end
    local key
    key, idx = parse_string(str, idx)
    idx = skip_ws(str, idx)
    if str:sub(idx, idx) ~= ":" then
      decode_error(str, idx, "expected ':'")
    end
    idx = skip_ws(str, idx + 1)
    local val
    val, idx = parse_value(str, idx)
    res[key] = val
    idx = skip_ws(str, idx)
    local c = str:sub(idx, idx)
    if c == "}" then
      return res, idx + 1
    elseif c == "," then
      idx = skip_ws(str, idx + 1)
    else
      decode_error(str, idx, "expected '}' or ','")
    end
  end
end

parse_value = function(str, idx)
  idx = skip_ws(str, idx)
  local c = str:sub(idx, idx)
  if c == '"' then
    return parse_string(str, idx)
  elseif c == "{" then
    return parse_object(str, idx)
  elseif c == "[" then
    return parse_array(str, idx)
  elseif c == "t" and str:sub(idx, idx + 3) == "true" then
    return true, idx + 4
  elseif c == "f" and str:sub(idx, idx + 4) == "false" then
    return false, idx + 5
  elseif c == "n" and str:sub(idx, idx + 3) == "null" then
    return nil, idx + 4
  elseif c:match("[-%d]") then
    return parse_number(str, idx)
  else
    decode_error(str, idx, "unexpected character: " .. c)
  end
end

function json.decode(str)
  local val, _ = parse_value(str, 1)
  return val
end

--------------------------------------------------------------------------------
-- Utilities & REAPER helpers
--------------------------------------------------------------------------------
local is_windows = reaper.GetOS():match("Win") ~= nil
local SEP = is_windows and "\\" or "/"

local function get_ipc_dir()
  local env_dir = os.getenv("MCP_REAPER_IPC_DIR")
  if env_dir and env_dir ~= "" then
    return env_dir
  end
  if is_windows then
    local tmp = os.getenv("TEMP") or os.getenv("TMP") or "C:\\Temp"
    return tmp .. "\\mcp_reaper_ipc"
  end
  return "/tmp/mcp_reaper_ipc"
end

local IPC_DIR = get_ipc_dir()
reaper.RecursiveCreateDirectory(IPC_DIR, 0)

local function path_join(a, b)
  if a:sub(-1) == SEP then return a .. b end
  return a .. SEP .. b
end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  return data
end

local function write_file_atomic(path, content)
  local tmp_path = path .. ".tmp"
  local f, err = io.open(tmp_path, "wb")
  if not f then return false, err end
  f:write(content)
  f:close()
  os.remove(path)
  local ok, rerr = os.rename(tmp_path, path)
  return ok, rerr
end

local function db_to_linear(db)
  if db <= -150 then return 0.0 end
  return 10 ^ (db / 20.0)
end

local function linear_to_db(val)
  if val <= 0.0000000298023223876953125 then return -150.0 end
  return 20.0 * (math.log(val) / math.log(10))
end

local function hex_to_native_color(hex)
  if not hex or type(hex) ~= "string" then return nil end
  hex = hex:gsub("^#", "")
  if #hex ~= 6 then return nil end
  local r = tonumber(hex:sub(1, 2), 16)
  local g = tonumber(hex:sub(3, 4), 16)
  local b = tonumber(hex:sub(5, 6), 16)
  if not r or not g or not b then return nil end
  return reaper.ColorToNative(r, g, b) | 0x1000000
end

local function native_color_to_hex(native)
  if not native or native == 0 then return nil end
  local r, g, b = reaper.ColorFromNative(native & 0xFFFFFF)
  return string.format("#%02X%02X%02X", r, g, b)
end

local function get_track(track_index)
  if track_index == -1 then
    return reaper.GetMasterTrack(0)
  end
  local count = reaper.CountTracks(0)
  if type(track_index) ~= "number" or track_index < 0 or track_index >= count then
    error("Track index out of range: " .. tostring(track_index) .. " (track count: " .. tostring(count) .. ")")
  end
  return reaper.GetTrack(0, track_index)
end

local function get_item(track_index, item_index)
  local track = get_track(track_index)
  local count = reaper.CountTrackMediaItems(track)
  if type(item_index) ~= "number" or item_index < 0 or item_index >= count then
    error("Item index out of range: " .. tostring(item_index) .. " (item count: " .. tostring(count) .. ")")
  end
  return reaper.GetTrackMediaItem(track, item_index)
end

local function get_midi_take(track_index, item_index)
  local item = get_item(track_index, item_index)
  local take = reaper.GetActiveTake(item)
  if not take or not reaper.TakeIsMIDI(take) then
    error("Active take on track " .. tostring(track_index) .. " item " .. tostring(item_index) .. " is not a MIDI take")
  end
  return item, take
end

local function serialize_track(track, index)
  local _, name = reaper.GetSetMediaTrackInfo_String(track, "P_NAME", "", false)
  local vol = reaper.GetMediaTrackInfo_Value(track, "D_VOL")
  local pan = reaper.GetMediaTrackInfo_Value(track, "D_PAN")
  local mute = reaper.GetMediaTrackInfo_Value(track, "B_MUTE") == 1
  local solo = reaper.GetMediaTrackInfo_Value(track, "I_SOLO") > 0
  local rec_arm = reaper.GetMediaTrackInfo_Value(track, "I_RECARM") == 1
  local color = reaper.GetTrackColor(track)
  local folder_depth = reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
  local selected = reaper.IsTrackSelected(track)
  return {
    index = index,
    guid = reaper.GetTrackGUID(track),
    name = name,
    volume_db = math.floor(linear_to_db(vol) * 100 + 0.5) / 100,
    pan = math.floor(pan * 1000 + 0.5) / 1000,
    mute = mute,
    solo = solo,
    rec_arm = rec_arm,
    color = native_color_to_hex(color),
    folder_depth = folder_depth,
    selected = selected,
    fx_count = reaper.TrackFX_GetCount(track),
    item_count = reaper.CountTrackMediaItems(track),
  }
end

--------------------------------------------------------------------------------
-- Command Handlers
--------------------------------------------------------------------------------
local handlers = {}

-- 1. System / Ping
function handlers.ping(_)
  local proj_name = reaper.GetProjectName(0)
  local _, proj_path = reaper.EnumProjects(-1)
  return {
    status = "ok",
    bridge_version = BRIDGE_VERSION,
    reaper_version = reaper.GetAppVersion(),
    os = reaper.GetOS(),
    ipc_dir = IPC_DIR,
    project_name = proj_name,
    project_path = proj_path,
  }
end

-- 2. Transport & Project
function handlers.get_project_info(_)
  local proj_name = reaper.GetProjectName(0)
  local _, proj_path = reaper.EnumProjects(-1)
  local play_state = reaper.GetPlayState()
  local bpm, bpi = reaper.GetProjectTimeSignature2(0)
  local num, denom, _ = reaper.TimeMap_GetTimeSigAtTime(0, 0)
  local cursor_pos = reaper.GetCursorPosition()
  local play_pos = reaper.GetPlayPosition()
  local proj_len = reaper.GetProjectLength(0)
  local loop_start, loop_end = reaper.GetSet_LoopTimeRange2(0, false, true, 0, 0, false)
  local repeat_state = reaper.GetSetRepeat(-1) == 1
  local _, sr_str = reaper.GetSetProjectInfo_String(0, "PROJECT_SRATE", "", false)
  local sr = reaper.GetSetProjectInfo(0, "PROJECT_SRATE", 0, false)
  return {
    name = proj_name,
    path = proj_path,
    tempo_bpm = bpm,
    time_signature = { numerator = num, denominator = denom, bpi = bpi },
    play_state = {
      raw = play_state,
      playing = (play_state & 1) ~= 0,
      paused = (play_state & 2) ~= 0,
      recording = (play_state & 4) ~= 0,
    },
    cursor_position_sec = cursor_pos,
    play_position_sec = play_pos,
    project_length_sec = proj_len,
    loop_range = { start_sec = loop_start, end_sec = loop_end, repeat_enabled = repeat_state },
    track_count = reaper.CountTracks(0),
    sample_rate = sr > 0 and sr or tonumber(sr_str) or 0,
    is_dirty = reaper.IsProjectDirty(0) == 1,
  }
end

function handlers.transport_action(p)
  local cmd = p.command
  if cmd == "play" then
    reaper.OnPlayButton()
  elseif cmd == "stop" then
    reaper.OnStopButton()
  elseif cmd == "pause" then
    reaper.OnPauseButton()
  elseif cmd == "record" then
    reaper.Main_OnCommand(1013, 0)
  elseif cmd == "toggle_repeat" then
    reaper.GetSetRepeat(2)
  elseif cmd == "goto_start" then
    reaper.SetEditCurPos(0, true, true)
  elseif cmd == "goto_end" then
    reaper.SetEditCurPos(reaper.GetProjectLength(0), true, true)
  else
    error("Unknown transport command: " .. tostring(cmd))
  end
  return { command = cmd, play_state = reaper.GetPlayState() }
end

function handlers.set_cursor_position(p)
  local pos = p.position_sec
  if pos == nil and p.position_beats ~= nil then
    pos = reaper.TimeMap2_QNToTime(0, p.position_beats)
  end
  if pos == nil then error("Provide position_sec or position_beats") end
  reaper.SetEditCurPos(pos, true, p.seek_play == true)
  return { cursor_position_sec = reaper.GetCursorPosition() }
end

function handlers.set_loop_points(p)
  if p.start_sec ~= nil and p.end_sec ~= nil then
    reaper.GetSet_LoopTimeRange2(0, true, true, p.start_sec, p.end_sec, false)
    if p.set_time_selection ~= false then
      reaper.GetSet_LoopTimeRange2(0, true, false, p.start_sec, p.end_sec, false)
    end
  end
  if p.repeat_enabled ~= nil then
    reaper.GetSetRepeat(p.repeat_enabled and 1 or 0)
  end
  local ls, le = reaper.GetSet_LoopTimeRange2(0, false, true, 0, 0, false)
  return { start_sec = ls, end_sec = le, repeat_enabled = reaper.GetSetRepeat(-1) == 1 }
end

function handlers.set_tempo(p)
  local bpm = p.bpm
  if not bpm or bpm <= 0 then error("bpm must be a positive number") end
  local time_pos = p.time_sec or 0
  local num = p.numerator or -1
  local denom = p.denominator or -1
  if time_pos == 0 and num == -1 and denom == -1 then
    reaper.SetCurrentBPM(0, bpm, false)
  else
    reaper.SetTempoTimeSigMarker(0, -1, time_pos, -1, -1, bpm, num, denom, false)
    reaper.UpdateTimeline()
  end
  local new_bpm = reaper.Master_GetTempo()
  return { tempo_bpm = new_bpm }
end

function handlers.save_project(p)
  if p.save_as then
    reaper.Main_SaveProject(0, true)
  else
    reaper.Main_SaveProject(0, false)
  end
  local _, proj_path = reaper.EnumProjects(-1)
  return { saved = true, path = proj_path }
end

function handlers.undo(p)
  local steps = p.steps or 1
  local undone = 0
  for _ = 1, steps do
    if reaper.Undo_DoUndo2(0) > 0 then undone = undone + 1 end
  end
  return { undone_steps = undone }
end

function handlers.redo(p)
  local steps = p.steps or 1
  local redone = 0
  for _ = 1, steps do
    if reaper.Undo_DoRedo2(0) > 0 then redone = redone + 1 end
  end
  return { redone_steps = redone }
end

function handlers.list_markers_and_regions(_)
  local _, num_markers, num_regions = reaper.CountProjectMarkers(0)
  local total = num_markers + num_regions
  local items = empty_array()
  for i = 0, total - 1 do
    local retval, isrgn, pos, rgnend, name, markrgnindexnumber, color = reaper.EnumProjectMarkers3(0, i)
    if retval > 0 then
      items[#items + 1] = {
        enum_index = i,
        id = markrgnindexnumber,
        is_region = isrgn,
        name = name,
        pos_sec = pos,
        end_sec = isrgn and rgnend or nil,
        color = native_color_to_hex(color),
      }
    end
  end
  return { count = #items, items = items }
end

function handlers.add_marker_or_region(p)
  local is_region = p.is_region == true
  local pos = p.pos_sec or reaper.GetCursorPosition()
  local rgnend = is_region and (p.end_sec or (pos + 4.0)) or 0
  local name = p.name or ""
  local wantidx = p.id or -1
  local color = hex_to_native_color(p.color) or 0
  local idx = reaper.AddProjectMarker2(0, is_region, pos, rgnend, name, wantidx, color)
  return { id = idx, is_region = is_region, name = name, pos_sec = pos, end_sec = is_region and rgnend or nil }
end

function handlers.delete_marker_or_region(p)
  local ok = reaper.DeleteProjectMarker(0, p.id, p.is_region == true)
  return { deleted = ok, id = p.id, is_region = p.is_region == true }
end

-- 3. Tracks & Mixer
function handlers.list_tracks(_)
  local count = reaper.CountTracks(0)
  local tracks = empty_array()
  for i = 0, count - 1 do
    tracks[#tracks + 1] = serialize_track(reaper.GetTrack(0, i), i)
  end
  local master = serialize_track(reaper.GetMasterTrack(0), -1)
  master.name = "Master"
  return { track_count = count, master = master, tracks = tracks }
end

function handlers.create_track(p)
  local count = reaper.CountTracks(0)
  local idx = p.index
  if idx == nil or idx < 0 or idx > count then
    idx = count
  end
  reaper.InsertTrackAtIndex(idx, true)
  local track = reaper.GetTrack(0, idx)
  if p.name then
    reaper.GetSetMediaTrackInfo_String(track, "P_NAME", p.name, true)
  end
  if p.volume_db ~= nil then
    reaper.SetMediaTrackInfo_Value(track, "D_VOL", db_to_linear(p.volume_db))
  end
  if p.pan ~= nil then
    reaper.SetMediaTrackInfo_Value(track, "D_PAN", math.max(-1.0, math.min(1.0, p.pan)))
  end
  if p.color then
    local c = hex_to_native_color(p.color)
    if c then reaper.SetTrackColor(track, c) end
  end
  reaper.TrackList_AdjustWindows(false)
  return serialize_track(track, idx)
end

function handlers.delete_track(p)
  local track = get_track(p.track_index)
  if p.track_index == -1 then error("Cannot delete Master track") end
  reaper.DeleteTrack(track)
  reaper.TrackList_AdjustWindows(false)
  return { deleted = true, track_index = p.track_index }
end

function handlers.set_track_properties(p)
  local track = get_track(p.track_index)
  if p.name ~= nil and p.track_index ~= -1 then
    reaper.GetSetMediaTrackInfo_String(track, "P_NAME", p.name, true)
  end
  if p.volume_db ~= nil then
    reaper.SetMediaTrackInfo_Value(track, "D_VOL", db_to_linear(p.volume_db))
  end
  if p.pan ~= nil then
    reaper.SetMediaTrackInfo_Value(track, "D_PAN", math.max(-1.0, math.min(1.0, p.pan)))
  end
  if p.mute ~= nil then
    reaper.SetMediaTrackInfo_Value(track, "B_MUTE", p.mute and 1 or 0)
  end
  if p.solo ~= nil and p.track_index ~= -1 then
    reaper.SetMediaTrackInfo_Value(track, "I_SOLO", p.solo and 1 or 0)
  end
  if p.rec_arm ~= nil and p.track_index ~= -1 then
    reaper.SetMediaTrackInfo_Value(track, "I_RECARM", p.rec_arm and 1 or 0)
  end
  if p.color ~= nil and p.track_index ~= -1 then
    local c = hex_to_native_color(p.color)
    if c then reaper.SetTrackColor(track, c) end
  end
  if p.folder_depth ~= nil and p.track_index ~= -1 then
    reaper.SetMediaTrackInfo_Value(track, "I_FOLDERDEPTH", p.folder_depth)
  end
  if p.selected ~= nil then
    reaper.SetTrackSelected(track, p.selected == true)
  end
  return serialize_track(track, p.track_index)
end

function handlers.get_track_sends(p)
  local track = get_track(p.track_index)
  local num_sends = reaper.GetTrackNumSends(track, 0)
  local sends = empty_array()
  for i = 0, num_sends - 1 do
    local dst = reaper.GetTrackSendInfo_Value(track, 0, i, "P_DESTTRACK")
    local dst_idx = dst and (reaper.GetMediaTrackInfo_Value(dst, "IP_TRACKNUMBER") - 1) or -1
    local _, dst_name = "", ""
    if dst then _, dst_name = reaper.GetSetMediaTrackInfo_String(dst, "P_NAME", "", false) end
    local vol = reaper.GetTrackSendInfo_Value(track, 0, i, "D_VOL")
    local pan = reaper.GetTrackSendInfo_Value(track, 0, i, "D_PAN")
    local mute = reaper.GetTrackSendInfo_Value(track, 0, i, "B_MUTE") == 1
    local mode = reaper.GetTrackSendInfo_Value(track, 0, i, "I_SENDMODE")
    sends[#sends + 1] = {
      send_index = i,
      dest_track_index = dst_idx,
      dest_track_name = dst_name,
      volume_db = math.floor(linear_to_db(vol) * 100 + 0.5) / 100,
      pan = pan,
      mute = mute,
      send_mode = mode,
    }
  end
  return { track_index = p.track_index, sends = sends }
end

function handlers.create_track_send(p)
  local src = get_track(p.src_track_index)
  local dst = get_track(p.dst_track_index)
  local send_idx = reaper.CreateTrackSend(src, dst)
  if send_idx < 0 then error("Failed to create track send") end
  if p.volume_db ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, send_idx, "D_VOL", db_to_linear(p.volume_db))
  end
  if p.pan ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, send_idx, "D_PAN", p.pan)
  end
  if p.mute ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, send_idx, "B_MUTE", p.mute and 1 or 0)
  end
  if p.send_mode ~= nil then
    reaper.SetTrackSendInfo_Value(src, 0, send_idx, "I_SENDMODE", p.send_mode)
  end
  return { send_index = send_idx, src_track_index = p.src_track_index, dst_track_index = p.dst_track_index }
end

function handlers.delete_track_send(p)
  local src = get_track(p.track_index)
  local ok = reaper.RemoveTrackSend(src, 0, p.send_index)
  return { deleted = ok, track_index = p.track_index, send_index = p.send_index }
end

-- 4. MIDI & Media Items
local function serialize_item(item, track_index, item_index)
  local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
  local muted = reaper.GetMediaItemInfo_Value(item, "B_MUTE") == 1
  local fade_in = reaper.GetMediaItemInfo_Value(item, "D_FADEINLEN")
  local fade_out = reaper.GetMediaItemInfo_Value(item, "D_FADEOUTLEN")
  local vol = reaper.GetMediaItemInfo_Value(item, "D_VOL")
  local take = reaper.GetActiveTake(item)
  local name = ""
  local is_midi = false
  if take then
    name = reaper.GetTakeName(take)
    is_midi = reaper.TakeIsMIDI(take)
  end
  return {
    track_index = track_index,
    item_index = item_index,
    name = name,
    position_sec = pos,
    length_sec = len,
    end_sec = pos + len,
    is_midi = is_midi,
    muted = muted,
    fade_in_sec = fade_in,
    fade_out_sec = fade_out,
    gain_db = math.floor(linear_to_db(vol) * 100 + 0.5) / 100,
    take_count = reaper.CountTakes(item),
  }
end

function handlers.list_items(p)
  local items = empty_array()
  if p.track_index ~= nil then
    local track = get_track(p.track_index)
    local cnt = reaper.CountTrackMediaItems(track)
    for i = 0, cnt - 1 do
      items[#items + 1] = serialize_item(reaper.GetTrackMediaItem(track, i), p.track_index, i)
    end
  else
    local tcnt = reaper.CountTracks(0)
    for ti = 0, tcnt - 1 do
      local track = reaper.GetTrack(0, ti)
      local cnt = reaper.CountTrackMediaItems(track)
      for i = 0, cnt - 1 do
        items[#items + 1] = serialize_item(reaper.GetTrackMediaItem(track, i), ti, i)
      end
    end
  end
  return { count = #items, items = items }
end

function handlers.create_midi_item(p)
  local track = get_track(p.track_index)
  local start_sec, end_sec
  if p.start_beats ~= nil then
    start_sec = reaper.TimeMap2_QNToTime(0, p.start_beats)
    local len_beats = p.length_beats or 4.0
    end_sec = reaper.TimeMap2_QNToTime(0, p.start_beats + len_beats)
  else
    start_sec = p.start_sec or 0.0
    end_sec = start_sec + (p.length_sec or 4.0)
  end
  local item = reaper.CreateNewMIDIItemInProj(track, start_sec, end_sec, false)
  if not item then error("Failed to create MIDI item") end
  local take = reaper.GetActiveTake(item)
  if take and p.name then
    reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", p.name, true)
  end
  local item_idx = reaper.GetMediaItemInfo_Value(item, "IP_ITEMNUMBER")
  return serialize_item(item, p.track_index, item_idx)
end

function handlers.insert_audio_file(p)
  local track = get_track(p.track_index)
  local pos = p.position_sec or reaper.GetCursorPosition()
  reaper.SetOnlyTrackSelected(track)
  reaper.SetEditCurPos(pos, false, false)
  local ok = reaper.InsertMedia(p.file_path, 0)
  if ok == 0 then error("Failed to insert media file: " .. tostring(p.file_path)) end
  local cnt = reaper.CountTrackMediaItems(track)
  local item = reaper.GetTrackMediaItem(track, cnt - 1)
  return serialize_item(item, p.track_index, cnt - 1)
end

function handlers.modify_item(p)
  local item = get_item(p.track_index, p.item_index)
  if p.delete == true then
    local track = get_track(p.track_index)
    reaper.DeleteTrackMediaItem(track, item)
    return { deleted = true, track_index = p.track_index, item_index = p.item_index }
  end
  if p.position_sec ~= nil then
    reaper.SetMediaItemInfo_Value(item, "D_POSITION", p.position_sec)
  end
  if p.length_sec ~= nil then
    reaper.SetMediaItemInfo_Value(item, "D_LENGTH", p.length_sec)
  end
  if p.muted ~= nil then
    reaper.SetMediaItemInfo_Value(item, "B_MUTE", p.muted and 1 or 0)
  end
  if p.fade_in_sec ~= nil then
    reaper.SetMediaItemInfo_Value(item, "D_FADEINLEN", p.fade_in_sec)
  end
  if p.fade_out_sec ~= nil then
    reaper.SetMediaItemInfo_Value(item, "D_FADEOUTLEN", p.fade_out_sec)
  end
  if p.gain_db ~= nil then
    reaper.SetMediaItemInfo_Value(item, "D_VOL", db_to_linear(p.gain_db))
  end
  if p.name ~= nil then
    local take = reaper.GetActiveTake(item)
    if take then reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", p.name, true) end
  end
  local new_idx = reaper.GetMediaItemInfo_Value(item, "IP_ITEMNUMBER")
  return serialize_item(item, p.track_index, new_idx)
end

function handlers.split_item(p)
  local item = get_item(p.track_index, p.item_index)
  local right_item = reaper.SplitMediaItem(item, p.split_position_sec)
  if not right_item then error("Could not split item at position " .. tostring(p.split_position_sec)) end
  local left_idx = reaper.GetMediaItemInfo_Value(item, "IP_ITEMNUMBER")
  local right_idx = reaper.GetMediaItemInfo_Value(right_item, "IP_ITEMNUMBER")
  return {
    left = serialize_item(item, p.track_index, left_idx),
    right = serialize_item(right_item, p.track_index, right_idx),
  }
end

function handlers.get_midi_notes(p)
  local item, take = get_midi_take(p.track_index, p.item_index)
  local item_start_qn = reaper.TimeMap2_timeToQN(0, reaper.GetMediaItemInfo_Value(item, "D_POSITION"))
  local _, notecnt, _, _ = reaper.MIDI_CountEvts(take)
  local notes = empty_array()
  for i = 0, notecnt - 1 do
    local retval, selected, muted, startppq, endppq, chan, pitch, vel = reaper.MIDI_GetNote(take, i)
    if retval then
      local start_qn = reaper.MIDI_GetProjQNFromPPQPos(take, startppq)
      local end_qn = reaper.MIDI_GetProjQNFromPPQPos(take, endppq)
      notes[#notes + 1] = {
        index = i,
        pitch = pitch,
        velocity = vel,
        channel = chan,
        start_beats = start_qn - item_start_qn,
        length_beats = end_qn - start_qn,
        project_start_beats = start_qn,
        start_sec = reaper.MIDI_GetProjTimeFromPPQPos(take, startppq),
        end_sec = reaper.MIDI_GetProjTimeFromPPQPos(take, endppq),
        muted = muted,
        selected = selected,
      }
    end
  end
  return { track_index = p.track_index, item_index = p.item_index, count = #notes, notes = notes }
end

function handlers.insert_midi_notes(p)
  local item, take = get_midi_take(p.track_index, p.item_index)
  if p.clear_existing == true then
    local _, notecnt, _, _ = reaper.MIDI_CountEvts(take)
    for i = notecnt - 1, 0, -1 do
      reaper.MIDI_DeleteNote(take, i)
    end
  end
  local item_pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local item_start_qn = reaper.TimeMap2_timeToQN(0, item_pos)
  local inserted = 0
  for _, n in ipairs(p.notes or {}) do
    local start_ppq, end_ppq
    if n.start_beats ~= nil then
      local s_qn = item_start_qn + n.start_beats
      local e_qn = s_qn + (n.length_beats or 0.5)
      start_ppq = reaper.MIDI_GetPPQPosFromProjQN(take, s_qn)
      end_ppq = reaper.MIDI_GetPPQPosFromProjQN(take, e_qn)
    else
      local s_sec = item_pos + (n.start_sec or 0.0)
      local e_sec = s_sec + (n.length_sec or 0.5)
      start_ppq = reaper.MIDI_GetPPQPosFromProjTime(take, s_sec)
      end_ppq = reaper.MIDI_GetPPQPosFromProjTime(take, e_sec)
    end
    local chan = math.max(0, math.min(15, n.channel or 0))
    local pitch = math.max(0, math.min(127, n.pitch or 60))
    local vel = math.max(1, math.min(127, n.velocity or 100))
    local muted = n.muted == true
    local selected = n.selected == true
    reaper.MIDI_InsertNote(take, selected, muted, start_ppq, end_ppq, chan, pitch, vel, true)
    inserted = inserted + 1
  end
  reaper.MIDI_Sort(take)
  return { track_index = p.track_index, item_index = p.item_index, inserted = inserted }
end

function handlers.clear_midi_notes(p)
  local _, take = get_midi_take(p.track_index, p.item_index)
  local _, notecnt, _, _ = reaper.MIDI_CountEvts(take)
  local deleted = 0
  for i = notecnt - 1, 0, -1 do
    local _, _, _, _, _, _, pitch, _ = reaper.MIDI_GetNote(take, i)
    if p.pitch == nil or pitch == p.pitch then
      reaper.MIDI_DeleteNote(take, i)
      deleted = deleted + 1
    end
  end
  reaper.MIDI_Sort(take)
  return { deleted = deleted }
end

function handlers.insert_midi_cc(p)
  local item, take = get_midi_take(p.track_index, p.item_index)
  local item_pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local item_start_qn = reaper.TimeMap2_timeToQN(0, item_pos)
  local inserted = 0
  for _, ev in ipairs(p.events or {}) do
    local ppq
    if ev.pos_beats ~= nil then
      ppq = reaper.MIDI_GetPPQPosFromProjQN(take, item_start_qn + ev.pos_beats)
    else
      ppq = reaper.MIDI_GetPPQPosFromProjTime(take, item_pos + (ev.pos_sec or 0.0))
    end
    local chan = math.max(0, math.min(15, ev.channel or 0))
    local cc_num = math.max(0, math.min(127, ev.cc_num or 1))
    local val = math.max(0, math.min(127, ev.value or 0))
    reaper.MIDI_InsertCC(take, false, ev.muted == true, ppq, 0xB0, chan, cc_num, val)
    inserted = inserted + 1
  end
  reaper.MIDI_Sort(take)
  return { inserted = inserted }
end

function handlers.get_midi_cc(p)
  local item, take = get_midi_take(p.track_index, p.item_index)
  local item_start_qn = reaper.TimeMap2_timeToQN(0, reaper.GetMediaItemInfo_Value(item, "D_POSITION"))
  local _, _, ccevtcnt, _ = reaper.MIDI_CountEvts(take)
  local events = empty_array()
  for i = 0, ccevtcnt - 1 do
    local retval, selected, muted, ppqpos, chanmsg, chan, msg2, msg3 = reaper.MIDI_GetCC(take, i)
    if retval and chanmsg == 0xB0 then
      local qn = reaper.MIDI_GetProjQNFromPPQPos(take, ppqpos)
      events[#events + 1] = {
        index = i,
        cc_num = msg2,
        value = msg3,
        channel = chan,
        pos_beats = qn - item_start_qn,
        pos_sec = reaper.MIDI_GetProjTimeFromPPQPos(take, ppqpos),
        muted = muted,
        selected = selected,
      }
    end
  end
  return { count = #events, events = events }
end

-- 5. FX & Plugins
function handlers.list_track_fx(p)
  local track = get_track(p.track_index)
  local cnt = reaper.TrackFX_GetCount(track)
  local fx_list = empty_array()
  for i = 0, cnt - 1 do
    local _, name = reaper.TrackFX_GetFXName(track, i, "")
    local enabled = reaper.TrackFX_GetEnabled(track, i)
    local offline = reaper.TrackFX_GetOffline(track, i)
    local _, preset = reaper.TrackFX_GetPreset(track, i, "")
    local param_count = reaper.TrackFX_GetNumParams(track, i)
    fx_list[#fx_list + 1] = {
      fx_index = i,
      name = name,
      enabled = enabled,
      offline = offline,
      preset = preset,
      param_count = param_count,
    }
  end
  return { track_index = p.track_index, count = cnt, fx = fx_list }
end

function handlers.add_track_fx(p)
  local track = get_track(p.track_index)
  local instantiate = -1 -- always add new instance
  if p.position ~= nil then
    instantiate = -1000 - p.position
  end
  local fx_idx = reaper.TrackFX_AddByName(track, p.fx_name, false, instantiate)
  if fx_idx < 0 then
    error("Could not load FX '" .. tostring(p.fx_name) .. "' on track " .. tostring(p.track_index))
  end
  local _, actual_name = reaper.TrackFX_GetFXName(track, fx_idx, "")
  return {
    track_index = p.track_index,
    fx_index = fx_idx,
    name = actual_name,
    param_count = reaper.TrackFX_GetNumParams(track, fx_idx),
  }
end

function handlers.remove_track_fx(p)
  local track = get_track(p.track_index)
  local ok = reaper.TrackFX_Delete(track, p.fx_index)
  return { removed = ok, track_index = p.track_index, fx_index = p.fx_index }
end

function handlers.set_fx_enabled(p)
  local track = get_track(p.track_index)
  reaper.TrackFX_SetEnabled(track, p.fx_index, p.enabled == true)
  return { track_index = p.track_index, fx_index = p.fx_index, enabled = reaper.TrackFX_GetEnabled(track, p.fx_index) }
end

function handlers.list_fx_params(p)
  local track = get_track(p.track_index)
  local cnt = reaper.TrackFX_GetNumParams(track, p.fx_index)
  local limit = p.limit or cnt
  local offset = p.offset or 0
  local params = empty_array()
  local end_idx = math.min(cnt - 1, offset + limit - 1)
  for i = offset, end_idx do
    local _, pname = reaper.TrackFX_GetParamName(track, p.fx_index, i, "")
    local val, minval, maxval = reaper.TrackFX_GetParam(track, p.fx_index, i)
    local norm = reaper.TrackFX_GetParamNormalized(track, p.fx_index, i)
    local _, formatted = reaper.TrackFX_GetFormattedParamValue(track, p.fx_index, i, "")
    params[#params + 1] = {
      param_index = i,
      name = pname,
      normalized = norm,
      raw_value = val,
      min = minval,
      max = maxval,
      formatted = formatted,
    }
  end
  return { track_index = p.track_index, fx_index = p.fx_index, total_params = cnt, params = params }
end

function handlers.set_fx_param(p)
  local track = get_track(p.track_index)
  local param_idx = p.param_index
  if param_idx == nil and p.param_name then
    local cnt = reaper.TrackFX_GetNumParams(track, p.fx_index)
    local target = p.param_name:lower()
    for i = 0, cnt - 1 do
      local _, pname = reaper.TrackFX_GetParamName(track, p.fx_index, i, "")
      if pname:lower() == target or pname:lower():find(target, 1, true) then
        param_idx = i
        break
      end
    end
  end
  if param_idx == nil then error("Parameter not found") end
  local val = math.max(0.0, math.min(1.0, p.value))
  reaper.TrackFX_SetParamNormalized(track, p.fx_index, param_idx, val)
  local _, pname = reaper.TrackFX_GetParamName(track, p.fx_index, param_idx, "")
  local _, formatted = reaper.TrackFX_GetFormattedParamValue(track, p.fx_index, param_idx, "")
  return {
    track_index = p.track_index,
    fx_index = p.fx_index,
    param_index = param_idx,
    name = pname,
    normalized = reaper.TrackFX_GetParamNormalized(track, p.fx_index, param_idx),
    formatted = formatted,
  }
end

function handlers.set_fx_preset(p)
  local track = get_track(p.track_index)
  local ok = false
  if p.preset_name then
    ok = reaper.TrackFX_SetPreset(track, p.fx_index, p.preset_name)
  elseif p.preset_index ~= nil then
    ok = reaper.TrackFX_SetPresetByIndex(track, p.fx_index, p.preset_index)
  elseif p.navigate then
    ok = reaper.TrackFX_NavigatePresets(track, p.fx_index, p.navigate)
  end
  local _, current = reaper.TrackFX_GetPreset(track, p.fx_index, "")
  return { ok = ok, current_preset = current }
end

function handlers.show_fx_ui(p)
  local track = get_track(p.track_index)
  local flag = p.show == false and 2 or 3 -- 3 = open floating window, 2 = close floating window
  reaper.TrackFX_Show(track, p.fx_index, flag)
  return { track_index = p.track_index, fx_index = p.fx_index, shown = p.show ~= false }
end

-- 6. Automation & Envelopes & Rendering
local function resolve_envelope(track, p, create_if_missing)
  if p.fx_index ~= nil and p.param_index ~= nil then
    return reaper.GetFXEnvelope(track, p.fx_index, p.param_index, create_if_missing == true)
  end
  local env_name = p.envelope_name or "Volume"
  local env = reaper.GetTrackEnvelopeByName(track, env_name)
  if not env and create_if_missing then
    -- Toggle standard track envelope visibility via command if needed
    reaper.SetOnlyTrackSelected(track)
    local lower = env_name:lower()
    if lower == "volume" then
      reaper.Main_OnCommand(40406, 0) -- Toggle track volume envelope visible
    elseif lower == "pan" then
      reaper.Main_OnCommand(40407, 0) -- Toggle track pan envelope visible
    elseif lower == "mute" then
      reaper.Main_OnCommand(40867, 0) -- Toggle track mute envelope visible
    end
    env = reaper.GetTrackEnvelopeByName(track, env_name)
  end
  return env
end

function handlers.list_track_envelopes(p)
  local track = get_track(p.track_index)
  local cnt = reaper.CountTrackEnvelopes(track)
  local envs = empty_array()
  for i = 0, cnt - 1 do
    local env = reaper.GetTrackEnvelope(track, i)
    local _, name = reaper.GetEnvelopeName(env)
    envs[#envs + 1] = {
      envelope_index = i,
      name = name,
      point_count = reaper.CountEnvelopePoints(env),
    }
  end
  return { track_index = p.track_index, count = cnt, envelopes = envs }
end

function handlers.get_envelope_points(p)
  local track = get_track(p.track_index)
  local env = resolve_envelope(track, p, false)
  if not env then error("Envelope not found") end
  local _, name = reaper.GetEnvelopeName(env)
  local cnt = reaper.CountEnvelopePoints(env)
  local points = empty_array()
  for i = 0, cnt - 1 do
    local retval, time, value, shape, tension, selected = reaper.GetEnvelopePoint(env, i)
    if retval then
      points[#points + 1] = {
        index = i,
        time_sec = time,
        value = value,
        shape = shape,
        tension = tension,
        selected = selected,
      }
    end
  end
  return { envelope_name = name, count = #points, points = points }
end

function handlers.add_envelope_points(p)
  local track = get_track(p.track_index)
  local env = resolve_envelope(track, p, true)
  if not env then error("Could not resolve or create envelope") end
  if p.clear_existing == true then
    reaper.DeleteEnvelopePointRange(env, -1, 1e12)
  end
  local added = 0
  for _, pt in ipairs(p.points or {}) do
    local time_sec = pt.time_sec or 0.0
    local val = pt.value
    if p.envelope_name and p.envelope_name:lower() == "volume" and pt.value_db ~= nil then
      val = reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(env), db_to_linear(pt.value_db))
    end
    local shape = pt.shape or 0
    local tension = pt.tension or 0.0
    reaper.InsertEnvelopePoint(env, time_sec, val, shape, tension, false, true)
    added = added + 1
  end
  reaper.Envelope_SortPoints(env)
  return { added = added, total_points = reaper.CountEnvelopePoints(env) }
end

function handlers.clear_envelope_points(p)
  local track = get_track(p.track_index)
  local env = resolve_envelope(track, p, false)
  if not env then error("Envelope not found") end
  local t_start = p.start_sec or -1
  local t_end = p.end_sec or 1e12
  reaper.DeleteEnvelopePointRange(env, t_start, t_end)
  return { remaining_points = reaper.CountEnvelopePoints(env) }
end

function handlers.render_project(p)
  if p.output_dir then
    reaper.GetSetProjectInfo_String(0, "RENDER_FILE", p.output_dir, true)
  end
  if p.file_pattern then
    reaper.GetSetProjectInfo_String(0, "RENDER_PATTERN", p.file_pattern, true)
  end
  -- bounds: 0=custom, 1=entire project, 2=time selection, 3=all project regions, 4=selected media items
  if p.bounds ~= nil then
    local bmap = { custom = 0, entire_project = 1, time_selection = 2, regions = 3, selected_items = 4 }
    local bval = type(p.bounds) == "string" and bmap[p.bounds] or p.bounds
    if bval ~= nil then
      reaper.GetSetProjectInfo(0, "RENDER_BOUNDSFLAG", bval, true)
    end
  end
  if p.start_sec ~= nil then
    reaper.GetSetProjectInfo(0, "RENDER_STARTPOS", p.start_sec, true)
  end
  if p.end_sec ~= nil then
    reaper.GetSetProjectInfo(0, "RENDER_ENDPOS", p.end_sec, true)
  end
  -- source: 0=master mix, 1=master+stems, 3=stems (selected tracks)
  if p.source ~= nil then
    local smap = { master = 0, master_and_stems = 1, stems = 3 }
    local sval = type(p.source) == "string" and smap[p.source] or p.source
    if sval ~= nil then
      reaper.GetSetProjectInfo(0, "RENDER_SETTINGS", sval, true)
    end
  end
  if p.sample_rate ~= nil then
    reaper.GetSetProjectInfo(0, "RENDER_SRATE", p.sample_rate, true)
  end
  if p.channels ~= nil then
    reaper.GetSetProjectInfo(0, "RENDER_CHANNELS", p.channels, true)
  end
  if p.trigger ~= false then
    -- 41824 = File: Render project, using the most recent render settings
    reaper.Main_OnCommand(41824, 0)
  end
  local _, out_dir = reaper.GetSetProjectInfo_String(0, "RENDER_FILE", "", false)
  local _, pattern = reaper.GetSetProjectInfo_String(0, "RENDER_PATTERN", "", false)
  return {
    rendered = p.trigger ~= false,
    output_dir = out_dir,
    file_pattern = pattern,
  }
end

-- 6b. Live Meters & Non-Destructive Preview Render
function handlers.get_track_meters(p)
  local function read_track_peak(track, idx, name)
    local peak_l = reaper.Track_GetPeakInfo(track, 0)
    local peak_r = reaper.Track_GetPeakInfo(track, 1)
    return {
      track_index = idx,
      name = name,
      peak_l_db = math.floor(linear_to_db(peak_l) * 100 + 0.5) / 100,
      peak_r_db = math.floor(linear_to_db(peak_r) * 100 + 0.5) / 100,
      clipping = (peak_l >= 1.0 or peak_r >= 1.0),
    }
  end

  local master = read_track_peak(reaper.GetMasterTrack(0), -1, "Master")
  local tracks = empty_array()
  if p.track_index ~= nil then
    local tr = get_track(p.track_index)
    local _, name = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
    tracks[#tracks + 1] = read_track_peak(tr, p.track_index, p.track_index == -1 and "Master" or name)
  else
    local cnt = reaper.CountTracks(0)
    for i = 0, cnt - 1 do
      local tr = reaper.GetTrack(0, i)
      local _, name = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
      tracks[#tracks + 1] = read_track_peak(tr, i, name)
    end
  end
  return {
    play_state = reaper.GetPlayState(),
    master = master,
    tracks = tracks,
  }
end

function handlers.render_preview(p)
  local start_sec = p.start_sec
  local duration_sec = p.duration_sec or 10.0

  -- Resolve start_sec from marker_name if provided
  if p.marker_name and p.marker_name ~= "" then
    local target = p.marker_name:lower()
    local _, nm, nr = reaper.CountProjectMarkers(0)
    for i = 0, (nm + nr) - 1 do
      local rv, isrgn, pos, rgnend, name = reaper.EnumProjectMarkers(i)
      if rv > 0 and name:lower():find(target, 1, true) then
        start_sec = pos
        if isrgn and p.duration_sec == nil and rgnend > pos then
          duration_sec = math.min(rgnend - pos, 30.0)
        end
        break
      end
    end
    if start_sec == nil then
      error("Marker or region not found: " .. tostring(p.marker_name))
    end
  end

  if start_sec == nil then
    start_sec = reaper.GetCursorPosition()
  end
  local end_sec = p.end_sec or (start_sec + duration_sec)
  if end_sec <= start_sec then
    error("end_sec must be greater than start_sec")
  end

  -- Save current render settings so we leave project settings untouched
  local _, prev_dir = reaper.GetSetProjectInfo_String(0, "RENDER_FILE", "", false)
  local _, prev_pat = reaper.GetSetProjectInfo_String(0, "RENDER_PATTERN", "", false)
  local prev_bounds = reaper.GetSetProjectInfo(0, "RENDER_BOUNDSFLAG", 0, false)
  local prev_start = reaper.GetSetProjectInfo(0, "RENDER_STARTPOS", 0, false)
  local prev_end = reaper.GetSetProjectInfo(0, "RENDER_ENDPOS", 0, false)
  local prev_settings = reaper.GetSetProjectInfo(0, "RENDER_SETTINGS", 0, false)
  local prev_srate = reaper.GetSetProjectInfo(0, "RENDER_SRATE", 0, false)
  local prev_ch = reaper.GetSetProjectInfo(0, "RENDER_CHANNELS", 0, false)

  -- Optionally solo a single track during preview render
  local prev_solos = nil
  if p.track_index ~= nil and p.track_index >= 0 then
    prev_solos = {}
    local tcnt = reaper.CountTracks(0)
    for i = 0, tcnt - 1 do
      local tr = reaper.GetTrack(0, i)
      prev_solos[i] = reaper.GetMediaTrackInfo_Value(tr, "I_SOLO")
      reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", (i == p.track_index) and 2 or 0)
    end
  end

  local out_dir = p.output_dir or path_join(IPC_DIR, "previews")
  reaper.RecursiveCreateDirectory(out_dir, 0)
  local file_pattern = p.file_pattern or ("preview_" .. tostring(os.time()))

  local ok, err = pcall(function()
    reaper.GetSetProjectInfo_String(0, "RENDER_FILE", out_dir, true)
    reaper.GetSetProjectInfo_String(0, "RENDER_PATTERN", file_pattern, true)
    reaper.GetSetProjectInfo(0, "RENDER_BOUNDSFLAG", 0, true) -- custom time bounds
    reaper.GetSetProjectInfo(0, "RENDER_STARTPOS", start_sec, true)
    reaper.GetSetProjectInfo(0, "RENDER_ENDPOS", end_sec, true)
    reaper.GetSetProjectInfo(0, "RENDER_SETTINGS", 0, true) -- master mix
    reaper.GetSetProjectInfo(0, "RENDER_SRATE", p.sample_rate or 44100, true)
    reaper.GetSetProjectInfo(0, "RENDER_CHANNELS", 2, true)
    reaper.Main_OnCommand(41824, 0)
  end)

  -- Always restore previous solo states and render settings
  if prev_solos then
    for i, s in pairs(prev_solos) do
      reaper.SetMediaTrackInfo_Value(reaper.GetTrack(0, i), "I_SOLO", s)
    end
  end
  reaper.GetSetProjectInfo_String(0, "RENDER_FILE", prev_dir, true)
  reaper.GetSetProjectInfo_String(0, "RENDER_PATTERN", prev_pat, true)
  reaper.GetSetProjectInfo(0, "RENDER_BOUNDSFLAG", prev_bounds, true)
  reaper.GetSetProjectInfo(0, "RENDER_STARTPOS", prev_start, true)
  reaper.GetSetProjectInfo(0, "RENDER_ENDPOS", prev_end, true)
  reaper.GetSetProjectInfo(0, "RENDER_SETTINGS", prev_settings, true)
  reaper.GetSetProjectInfo(0, "RENDER_SRATE", prev_srate, true)
  reaper.GetSetProjectInfo(0, "RENDER_CHANNELS", prev_ch, true)

  if not ok then error(err) end

  return {
    file_path = path_join(out_dir, file_pattern .. ".wav"),
    start_sec = start_sec,
    end_sec = end_sec,
    duration_sec = end_sec - start_sec,
    track_index = p.track_index,
  }
end

-- 7. Actions & Arbitrary Lua ReaScript
function handlers.run_action(p)
  local action = p.action
  local section = p.section or "main"
  local cmd_id
  if type(action) == "number" then
    cmd_id = action
  elseif type(action) == "string" then
    cmd_id = tonumber(action) or reaper.NamedCommandLookup(action)
  end
  if not cmd_id or cmd_id == 0 then
    error("Invalid or unknown action: " .. tostring(action))
  end
  if section == "midi" then
    local hwnd = reaper.MIDIEditor_GetActive()
    if not hwnd then error("No active MIDI editor window") end
    reaper.MIDIEditor_OnCommand(hwnd, cmd_id)
  else
    reaper.Main_OnCommand(cmd_id, 0)
  end
  return { executed = true, command_id = cmd_id, section = section }
end

function handlers.execute_lua(p)
  local code = p.code
  if type(code) ~= "string" or code == "" then
    error("code must be a non-empty string")
  end
  local logs = {}
  local env = setmetatable({
    print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do
        parts[i] = tostring(select(i, ...))
      end
      logs[#logs + 1] = table.concat(parts, "\t")
    end,
  }, { __index = _G })

  local fn, load_err = load(code, "mcp_reaper_eval", "t", env)
  if not fn then
    error("Lua syntax error: " .. tostring(load_err))
  end
  local ok, res = pcall(fn)
  if not ok then
    error("Lua runtime error: " .. tostring(res))
  end
  return { result = res, logs = logs }
end

--------------------------------------------------------------------------------
-- Actions that mutate project state (wrapped in Undo block + UpdateArrange)
--------------------------------------------------------------------------------
local READ_ONLY_ACTIONS = {
  ping = true,
  get_project_info = true,
  list_markers_and_regions = true,
  list_tracks = true,
  get_track_sends = true,
  list_items = true,
  get_midi_notes = true,
  get_midi_cc = true,
  list_track_fx = true,
  list_fx_params = true,
  list_track_envelopes = true,
  get_envelope_points = true,
  get_track_meters = true,
  render_preview = true,
}

--------------------------------------------------------------------------------
-- Main defer loop
--------------------------------------------------------------------------------
local INSTANCE_ID = tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999))
reaper.SetExtState("mcp_reaper", "bridge_instance_id", INSTANCE_ID, false)

local tick_count = 0

local function write_heartbeat()
  local hb = {
    alive = true,
    instance_id = INSTANCE_ID,
    bridge_version = BRIDGE_VERSION,
    reaper_version = reaper.GetAppVersion(),
    timestamp = os.time(),
  }
  write_file_atomic(path_join(IPC_DIR, "heartbeat.json"), json.encode(hb))
end

local function process_requests()
  local req_files = {}
  local idx = 0
  while true do
    local fname = reaper.EnumerateFiles(IPC_DIR, idx)
    if not fname then break end
    if fname:match("^req_.+%.json$") then
      req_files[#req_files + 1] = fname
    end
    idx = idx + 1
  end

  if #req_files == 0 then return end
  table.sort(req_files)

  for _, fname in ipairs(req_files) do
    local req_path = path_join(IPC_DIR, fname)
    local raw = read_file(req_path)
    os.remove(req_path)
    if raw and raw ~= "" then
      local req_id = fname:match("^req_(.+)%.json$") or "unknown"
      local response
      local dec_ok, req = pcall(json.decode, raw)
      if not dec_ok or type(req) ~= "table" then
        response = { id = req_id, ok = false, error = "Invalid request JSON: " .. tostring(req) }
      else
        req_id = req.id or req_id
        local action = req.action
        local params = req.params or {}
        local handler = handlers[action]
        if not handler then
          response = { id = req_id, ok = false, error = "Unknown action: " .. tostring(action) }
        else
          local is_mutating = not READ_ONLY_ACTIONS[action]
          if is_mutating then
            reaper.Undo_BeginBlock()
            reaper.PreventUIRefresh(1)
          end
          local ok, res = xpcall(function() return handler(params) end, debug.traceback)
          if is_mutating then
            reaper.PreventUIRefresh(-1)
            reaper.UpdateArrange()
            reaper.Undo_EndBlock("MCP: " .. tostring(action), -1)
          end
          if ok then
            response = { id = req_id, ok = true, result = res }
          else
            response = { id = req_id, ok = false, error = tostring(res) }
          end
        end
      end
      local res_path = path_join(IPC_DIR, "res_" .. req_id .. ".json")
      write_file_atomic(res_path, json.encode(response))
    end
  end
end

local function main_loop()
  -- Stop cleanly if a newer bridge instance was started
  if reaper.GetExtState("mcp_reaper", "bridge_instance_id") ~= INSTANCE_ID then
    return
  end

  tick_count = tick_count + 1
  if tick_count == 1 or tick_count % 30 == 0 then
    write_heartbeat()
  end

  process_requests()
  reaper.defer(main_loop)
end

reaper.atexit(function()
  if reaper.GetExtState("mcp_reaper", "bridge_instance_id") == INSTANCE_ID then
    reaper.DeleteExtState("mcp_reaper", "bridge_instance_id", false)
    os.remove(path_join(IPC_DIR, "heartbeat.json"))
  end
end)

reaper.ShowConsoleMsg("[mcp_reaper] Bridge v" .. BRIDGE_VERSION .. " started. IPC dir: " .. IPC_DIR .. "\n")
main_loop()
