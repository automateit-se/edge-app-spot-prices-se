-- The simulated edge client used by the tests: cfg, app, log, json, lynx, mq, timer and HTTP. The HTTP answers
-- come from tests/fixtures (real answers of the two sources), or from what a test sets. Ids are made up.

local S = {}

S.json = { null = setmetatable({}, { __tostring = function() return "null" end }) }
function S.json:encode(v)
  local t = type(v)
  if t == "nil" or v == S.json.null then return "null" end
  if t == "boolean" or t == "number" then return tostring(v) end
  if t == "string" then return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"' end
  if #v > 0 then
    local parts = {}
    for _, x in ipairs(v) do parts[#parts + 1] = S.json:encode(x) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys, parts = {}, {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do parts[#parts + 1] = S.json:encode(tostring(k)) .. ":" .. S.json:encode(v[k]) end
  return "{" .. table.concat(parts, ",") .. "}"
end
function S.json:decode(s) -- a small but real JSON decoder
  local i = 1
  local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end
  local value
  local function str()
    local out = {}
    i = i + 1
    while true do
      local c = s:sub(i, i)
      if c == "" then error("unterminated string") end
      if c == '"' then i = i + 1 break end
      if c == "\\" then
        local n = s:sub(i + 1, i + 1)
        if n == "u" then out[#out + 1] = utf8.char(tonumber(s:sub(i + 2, i + 5), 16)) i = i + 6
        else out[#out + 1] = ({ n = "\n", t = "\t", r = "\r", b = "\b", f = "\f" })[n] or n i = i + 2 end
      else out[#out + 1] = c i = i + 1 end
    end
    return table.concat(out)
  end
  function value()
    ws()
    local c = s:sub(i, i)
    if c == "{" then
      local t = {}
      i = i + 1 ws()
      if s:sub(i, i) == "}" then i = i + 1 return t end
      while true do
        ws() local k = str() ws() i = i + 1
        t[k] = value() ws()
        local d = s:sub(i, i) i = i + 1
        if d == "}" then return t end
        if d ~= "," then error("bad object") end
      end
    elseif c == "[" then
      local t = {}
      i = i + 1 ws()
      if s:sub(i, i) == "]" then i = i + 1 return t end
      while true do
        t[#t + 1] = value() ws()
        local d = s:sub(i, i) i = i + 1
        if d == "]" then return t end
        if d ~= "," then error("bad array") end
      end
    elseif c == '"' then return str()
    elseif s:sub(i, i + 3) == "true" then i = i + 4 return true
    elseif s:sub(i, i + 4) == "false" then i = i + 5 return false
    elseif s:sub(i, i + 3) == "null" then i = i + 4 return S.json.null
    else
      local n = s:match("^-?[%d%.eE+-]+", i)
      if not n then error("bad JSON at " .. i) end
      i = i + #n
      return tonumber(n)
    end
  end
  return value()
end


local function readFile(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("a") f:close()
  return s
end

--- Loads app.lua in a simulated edge client. opts: cfg, fns (functions IoT Open has), devices, http ({ [url] =
--- { status, body } or function(url) }).
function S.load_app(opts)
  opts = opts or {}
  local sim = { published = {}, logs = {}, api = {}, fns = opts.fns or {}, devices = opts.devices or {},
    http = opts.http or {}, requests = {}, timers = {} }
  local iid = 1001
  local lynx = {
    apiCall = function(method, path, body)
      sim.api[#sim.api + 1] = method .. " " .. path
      if method == "GET" and path == "/api/v2/functionx/" .. iid then return sim.fns end
      if method == "GET" and path == "/api/v2/devicex/" .. iid then return sim.devices end
      if method == "POST" and path == "/api/v2/devicex/" .. iid then
        body.id = 500 + #sim.devices sim.devices[#sim.devices + 1] = body return body
      end
      if method == "PUT" then
        local id = tonumber(path:match("/(%d+)$"))
        for i, f in ipairs(sim.fns) do if f.id == id then sim.fns[i] = body end end
        return body
      end
      error("unexpected " .. method .. " " .. path)
    end,
    createFunction = function(f) f.id = 100 + #sim.fns sim.fns[#sim.fns + 1] = f return f end,
  }
  local mq = {}
  function mq:pub(topic, payload)
    sim.published[#sim.published + 1] = { topic = topic, payload = S.json:decode(payload) }
  end
  local timer = {}
  function timer:interval(secs, fn) sim.timers[#sim.timers + 1] = { secs = secs, fn = fn } end
  local function logger(level) return function(f, ...) sim.logs[#sim.logs + 1] = level .. " " .. string.format(f, ...) end end
  local function http(url)
    sim.requests[#sim.requests + 1] = url
    local a = sim.http[url]
    if type(a) == "function" then return a(url) end
    if a then return a[1], a[2] end
    local y, mo, d, area = url:match("elprisetjustnu%.se/api/v1/prices/(%d+)/(%d+)%-(%d+)_(SE%d)%.json$")
    if y then
      local body = readFile(string.format("tests/fixtures/elprisetjustnu-%s-%s-%s-%s.json", y, mo, d, area))
      if body then return 200, body end
      return 404, "<p>404: Data not found or not ready yet</p>"
    end
    local date = url:match("mgrey%.se/espot%?format=json&date=([%d-]+)$")
    if date then
      return 200, readFile("tests/fixtures/mgrey-" .. date .. ".json")
        or ('{"date":"' .. date .. '","SE1":[],"SE2":[],"SE3":[],"SE4":[]}')
    end
    return nil, "no route to " .. url
  end
  local env = setmetatable({
    SPOT_TEST = true, SPOT_HTTP = http,
    cfg = opts.cfg or { SE3 = "yes" },
    app = { id = 7, installation_id = iid },
    json = S.json, lynx = lynx, mq = mq, timer = timer,
    log = { i = logger("I"), e = logger("E") },
  }, { __index = _G })
  local M = assert(loadfile("app.lua", "t", env))()
  function sim.sent(topic)
    local out = {}
    for _, p in ipairs(sim.published) do if p.topic == topic then out[#out + 1] = p.payload end end
    return out
  end
  function sim.clear() sim.published = {} sim.requests = {} end
  return M, env, sim
end

return S
