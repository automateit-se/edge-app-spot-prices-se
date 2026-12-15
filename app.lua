-- Spot price fetcher: Swedish day-ahead electricity prices (SE1-SE4) into IoT Open.
--
-- Today's and tomorrow's prices are published on obj/spot/<area>/sek with their own (future) timestamps, so IoT Open
-- keeps them in the log and a dashboard can read the prices ahead. A price is sent again with exactly the same
-- timestamp, so IoT Open overwrites it instead of storing a duplicate.
--
-- Sources (setting "source"):
--   elprisetjustnu  www.elprisetjustnu.se: 15 minute prices (the market's resolution since 1 Oct 2025), no key
--   mgrey           mgrey.se: hourly averages
-- With "fallback" on, the other source is used when the chosen one cannot be reached. Tomorrow's prices are published
-- by the market around 13:00; until then both sources answer "not yet" and the app tries again every 15 minutes.
--
-- Times are computed in Swedish time (Europe/Stockholm, with summer time), whatever the time zone of the edge client.

local M = {}
M.VERSION = "2.0.0"

local AREAS = { "SE1", "SE2", "SE3", "SE4" }
local NOW_TYPE = "spot price now"
local RETRY = 900 -- seconds: after an error, and while tomorrow's prices are not out yet
local REFRESH = 3600 -- seconds: otherwise

--- Logs through the edge client's log (log.i / log.e) when there is one, else prints.
local function log_(level, f, ...)
  local text = string.format(f, ...)
  if type(log) == "table" and log[level:lower()] then log[level:lower()]("%s", text) else print(text) end
end

-- ---- settings ------------------------------------------------------------------------------------------------------

local function setting(name, default)
  local c = (type(cfg) == "table") and cfg or {}
  local v = c[name]
  if v == nil or v == "" then return default end
  return v
end

local function yes(name, default)
  local v = setting(name, default)
  return v == true or v == "yes" or v == "true" or v == 1
end

-- ---- Swedish time ----------------------------------------------------------------------------------------------------

--- Unix time of a UTC date and time.
function M.utc(y, mo, d, h, mi, s)
  local a = (14 - mo) // 12
  local yy, mm = y + 4800 - a, mo + 12 * a - 3
  local days = d + (153 * mm + 2) // 5 + 365 * yy + yy // 4 - yy // 100 + yy // 400 - 32045 - 2440588
  return days * 86400 + (h or 0) * 3600 + (mi or 0) * 60 + (s or 0)
end

--- Day of month of the last Sunday of a month.
function M.lastSunday(y, mo)
  local nextFirst = mo == 12 and M.utc(y + 1, 1, 1) or M.utc(y, mo + 1, 1)
  local last = nextFirst - 86400
  local wday = (last // 86400 + 4) % 7 -- 0 = Sunday (1970-01-01 was a Thursday)
  return tonumber(os.date("!%d", last - wday * 86400))
end

--- Sweden's offset from UTC in seconds at unix time t: +1 h, +2 h from 01:00 UTC on the last Sunday of March to
--- 01:00 UTC on the last Sunday of October.
function M.offset(t)
  local y = tonumber(os.date("!%Y", t))
  local from = M.utc(y, 3, M.lastSunday(y, 3), 1)
  local to = M.utc(y, 10, M.lastSunday(y, 10), 1)
  return (t >= from and t < to) and 7200 or 3600
end

--- The Swedish date at unix time t: year, month, day, hour.
function M.localDate(t)
  local d = os.date("!*t", t + M.offset(t))
  return d.year, d.month, d.day, d.hour
end

--- Unix time of midnight starting a Swedish date (never in a summer time switch, which happens at 02:00-03:00).
function M.midnight(y, mo, d)
  local t = M.utc(y, mo, d) - 3600
  if M.offset(t) == 7200 then t = t - 3600 end
  return t
end

--- Unix time of an ISO 8601 time with offset, e.g. 2026-03-29T03:00:00+02:00.
function M.parseIso(s)
  local y, mo, d, h, mi, sec, rest = tostring(s):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(.*)$")
  if not y then return nil end
  local t = M.utc(tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(sec))
  local sign, oh, om = rest:match("([+-])(%d%d):?(%d%d)$")
  if sign then t = t - (sign == "+" and 1 or -1) * (tonumber(oh) * 3600 + tonumber(om) * 60) end
  return t
end

-- ---- HTTP --------------------------------------------------------------------------------------------------------------

--- GET url: returns status (number) and body, or nil and an error. Never raises.
function M.httpGet(url)
  if SPOT_HTTP then return SPOT_HTTP(url) end -- the tests
  local ok, status, body = pcall(function()
    local request = require("http.request")
    local headers, stream = request.new_from_uri(url):go(20)
    if not headers then error(tostring(stream)) end
    local b, err = stream:get_body_as_string(20)
    if not b then error(tostring(err)) end
    return tonumber(headers:get(":status")), b
  end)
  if not ok then return nil, tostring(status) end
  return status, body
end

local function decode(body)
  local ok, v = pcall(function() return json:decode(body) end)
  if ok then return v end
  return nil
end

-- ---- sources -----------------------------------------------------------------------------------------------------------
-- fetch(y, mo, d, area, cache) returns a list of { ts, value, len } (len in seconds), or nil and a reason:
-- "later" when the day's prices are not published yet, anything else for an error.

M.SOURCES = {}

M.SOURCES.elprisetjustnu = {
  label = "elprisetjustnu.se", resolution = 15,
  fetch = function(y, mo, d, area)
    local url = string.format("https://www.elprisetjustnu.se/api/v1/prices/%04d/%02d-%02d_%s.json", y, mo, d, area)
    local status, body = M.httpGet(url)
    if status == 404 then return nil, "later" end
    if status ~= 200 then return nil, "elprisetjustnu.se: " .. tostring(status ~= nil and status or body) end
    local list = decode(body)
    if type(list) ~= "table" then return nil, "elprisetjustnu.se: not JSON" end
    if #list == 0 then return nil, "later" end
    local out = {}
    for _, p in ipairs(list) do
      local ts, te, v = M.parseIso(p.time_start), M.parseIso(p.time_end), tonumber(p.SEK_per_kWh)
      if ts and v then out[#out + 1] = { ts = ts, value = v, len = (te and te > ts) and (te - ts) or 900 } end
    end
    return out
  end,
}

M.SOURCES.mgrey = {
  label = "mgrey.se", resolution = 60,
  -- one answer holds all four areas: kept in cache for the other areas of the same run
  fetch = function(y, mo, d, area, cache)
    local date = string.format("%04d-%02d-%02d", y, mo, d)
    cache = cache or {}
    local key = "mgrey " .. date
    if not cache[key] then
      local status, body = M.httpGet("https://mgrey.se/espot?format=json&date=" .. date)
      if status ~= 200 then return nil, "mgrey.se: " .. tostring(status ~= nil and status or body) end
      local data = decode(body)
      if type(data) ~= "table" then return nil, "mgrey.se: not JSON" end
      cache[key] = data
    end
    local list = cache[key][area]
    if type(list) ~= "table" or #list == 0 then return nil, "later" end
    -- "hour" counts the hours since midnight (02:00 on the night summer time starts is hour 2 = 03:00 on the clock)
    local midnight, out = M.midnight(y, mo, d), {}
    for _, p in ipairs(list) do
      local h, v = tonumber(p.hour), tonumber(p.price_sek)
      if h and v then out[#out + 1] = { ts = midnight + h * 3600, value = v / 100, len = 3600 } end
    end
    return out
  end,
}

-- ---- IoT Open objects ---------------------------------------------------------------------------------------------------

local state = { prices = {}, sent = {}, current = {}, fns = {}, nextFetch = 0 }
M.state = state

local function list(path)
  local ok, res = pcall(lynx.apiCall, "GET", path)
  if ok and type(res) == "table" then return res end
  return {}
end

local function device()
  local iid = app.installation_id
  for _ = 1, 2 do
    for _, d in ipairs(list("/api/v2/devicex/" .. iid)) do
      if d.meta and d.meta.device_type == "Spotprice electricity" then return d end
    end
    lynx.apiCall("POST", "/api/v2/devicex/" .. iid, { type = "spotprices", installation_id = iid,
      meta = { name = "Spotprices", device_type = "Spotprice electricity", credits = "mgrey.se, elprisetjustnu.se" } })
  end
  return nil
end

--- The function of an area: its prices (now = false) or the price right now (now = true). Created when missing; its
--- source and resolution metadata kept up to date.
function M.ensureFunction(area, now, source, dev)
  local iid = app.installation_id
  local want = now and {
    type = NOW_TYPE, name = "Spot price now - " .. area, topic = "obj/spot/" .. area .. "/sek/now",
  } or {
    type = "spot price", name = "Spot price - " .. area, topic = "obj/spot/" .. area .. "/sek",
  }
  local function find()
    for _, f in ipairs(list("/api/v2/functionx/" .. iid)) do
      local m = f.meta or {}
      if m.spot_market_area == area and ((f.type == NOW_TYPE) == now) then return f end
    end
  end
  local f = find()
  local meta = {
    spot_source = M.SOURCES[source].label, spot_resolution = tostring(M.SOURCES[source].resolution),
  }
  if not f then
    lynx.createFunction({ type = want.type, installation_id = iid, meta = {
      name = want.name, spot_market_area = area, device_id = dev and tostring(dev.id) or nil, unit = "SEK/kWh",
      format = "%0.4f SEK/kWh", topic_read = want.topic, spot_source = meta.spot_source,
      spot_resolution = meta.spot_resolution } })
    f = find()
  elseif f.meta.spot_source ~= meta.spot_source or f.meta.spot_resolution ~= meta.spot_resolution then
    for k, v in pairs(meta) do f.meta[k] = v end
    pcall(lynx.apiCall, "PUT", "/api/v2/functionx/" .. iid .. "/" .. tostring(f.id), f)
  end
  return f
end

-- ---- prices ------------------------------------------------------------------------------------------------------------

local function publish(topic, ts, value)
  mq:pub(topic, json:encode({ timestamp = ts, value = value }))
end

--- Fetches one day of one area: the chosen source, then (fallback) the other one when the first had an error.
function M.fetchDay(y, mo, d, area, cache)
  local first = setting("source", "elprisetjustnu")
  if not M.SOURCES[first] then first = "elprisetjustnu" end
  local order = { first }
  if yes("fallback", "yes") then order[2] = first == "mgrey" and "elprisetjustnu" or "mgrey" end
  local why
  for i, name in ipairs(order) do
    local prices, err = M.SOURCES[name].fetch(y, mo, d, area, cache)
    if prices then
      if i > 1 then log_("I", "%s %04d-%02d-%02d: %s did not answer (%s), %s used", area, y, mo, d,
        M.SOURCES[first].label, tostring(why), M.SOURCES[name].label) end
      return prices, name
    end
    if err == "later" then return nil, "later" end -- not out yet: the other source has it no sooner
    why = err
  end
  return nil, why
end

--- Fetches today and tomorrow for every chosen area and publishes what is new or changed. Returns the time of the
--- next fetch.
function M.fetch(now)
  local cache, retry = {}, false
  local y, mo, d, hour = M.localDate(now)
  local ty, tmo, td = M.localDate(M.midnight(y, mo, d) + 30 * 3600)
  for _, area in ipairs(AREAS) do
    if yes(area, "no") then
      for _, day in ipairs({ { y, mo, d }, { ty, tmo, td } }) do
        local prices, info = M.fetchDay(day[1], day[2], day[3], area, cache)
        if prices then
          local topic = "obj/spot/" .. area .. "/sek"
          state.prices[area] = state.prices[area] or {}
          for _, p in ipairs(prices) do
            local key = area .. " " .. p.ts
            state.prices[area][p.ts] = p
            if state.sent[key] ~= p.value then
              publish(topic, p.ts, p.value)
              state.sent[key] = p.value
            end
          end
        elseif info == "later" then
          -- tomorrow is expected from about 13:00; today's prices should always be there
          if day[3] == d or hour >= 12 then retry = true end
        else
          log_("E", "%s %04d-%02d-%02d: %s", area, day[1], day[2], day[3], tostring(info))
          retry = true
        end
      end
    end
  end
  M.forget(now)
  return now + (retry and RETRY or REFRESH)
end

--- Drops prices older than two days from memory.
function M.forget(now)
  for area, byTs in pairs(state.prices) do
    for ts in pairs(byTs) do
      if ts < now - 2 * 86400 then byTs[ts] = nil state.sent[area .. " " .. ts] = nil end
    end
  end
end

--- The price of an area right now, or nil.
function M.priceAt(area, now)
  for ts, p in pairs(state.prices[area] or {}) do
    if ts <= now and now < ts + p.len then return p end
  end
end

--- Publishes the price right now on obj/spot/<area>/sek/now when a new period has started.
function M.publishCurrent(now)
  if not yes("current", "yes") then return end
  for _, area in ipairs(AREAS) do
    if yes(area, "no") then
      local p = M.priceAt(area, now)
      if p and state.current[area] ~= p.ts .. " " .. p.value then
        publish("obj/spot/" .. area .. "/sek/now", p.ts, p.value)
        state.current[area] = p.ts .. " " .. p.value
      end
    end
  end
end

--- One step of the app, every minute: fetches when it is time, then the price right now.
function M.step(now)
  if now >= state.nextFetch then
    local ok, nextFetch = pcall(M.fetch, now)
    if ok then state.nextFetch = nextFetch else log_("E", "%s", tostring(nextFetch)) state.nextFetch = now + RETRY end
  end
  local ok, err = pcall(M.publishCurrent, now)
  if not ok then log_("E", "%s", tostring(err)) end
end

--- Creates the device and the functions of the chosen areas.
function M.setup()
  local source = setting("source", "elprisetjustnu")
  if not M.SOURCES[source] then source = "elprisetjustnu" end
  local dev = device()
  for _, area in ipairs(AREAS) do
    if yes(area, "no") then
      M.ensureFunction(area, false, source, dev)
      if yes("current", "yes") then M.ensureFunction(area, true, source, dev) end
    end
  end
end

function onStart()
  log_("I", "spot prices %s: source %s, fallback %s", M.VERSION, tostring(setting("source", "elprisetjustnu")),
    yes("fallback", "yes") and "on" or "off")
  local ok, err = pcall(M.setup)
  if not ok then log_("E", "setup: %s", tostring(err)) end
  M.step(os.time())
  timer:interval(60, function() M.step(os.time()) end)
end

if SPOT_TEST then return M end
