-- Tests for app.lua without an edge client: run with `lua5.3 tests/test_app.lua` from the repository root.
-- The price answers in tests/fixtures are real public answers of the two sources. All ids are made up.

local failures, count = 0, 0
local function check(name, fn)
  count = count + 1
  local ok, err = pcall(fn)
  if ok then print("ok   " .. name) else failures = failures + 1 print("FAIL " .. name .. ": " .. tostring(err)) end
end
local function eq(a, b, what)
  if a ~= b then error(string.format("%s: expected %s, got %s", what or "value", tostring(b), tostring(a)), 2) end
end
local function near(a, b, eps, what)
  if math.abs(a - b) > eps then error(string.format("%s: expected %s, got %s", what or "value", b, a), 2) end
end

local S = dofile("tests/sim.lua")
local M = S.load_app()
-- Stockholm local time to unix time, winter (+1) or summer (+2)
local function stockholm(y, mo, d, h, mi, summer) return M.utc(y, mo, d, h, mi or 0) - (summer and 7200 or 3600) end
local DEC16 = stockholm(2026, 12, 16, 14, 5)
local TOPIC = "obj/spot/SE3/sek"

-- ---- time ------------------------------------------------------------------------------------------------------------

check("UTC dates and the last Sunday of a month", function()
  eq(M.utc(1970, 1, 1, 0, 0, 0), 0)
  eq(M.utc(2026, 12, 16, 0, 0, 0), 1797379200)
  eq(M.lastSunday(2026, 3), 29) eq(M.lastSunday(2026, 10), 25) eq(M.lastSunday(2027, 3), 28) eq(M.lastSunday(2027, 10), 31)
end)

check("Swedish time: +1 in winter, +2 in summer, switching at 01:00 UTC", function()
  eq(M.offset(M.utc(2026, 12, 16, 12, 0, 0)), 3600)
  eq(M.offset(M.utc(2026, 7, 1, 12, 0, 0)), 7200)
  eq(M.offset(M.utc(2026, 3, 29, 0, 59, 59)), 3600) eq(M.offset(M.utc(2026, 3, 29, 1, 0, 0)), 7200)
  eq(M.offset(M.utc(2026, 10, 25, 0, 59, 59)), 7200) eq(M.offset(M.utc(2026, 10, 25, 1, 0, 0)), 3600)
end)

check("local dates and midnights, independent of the clock's own zone", function()
  local y, mo, d, h = M.localDate(M.utc(2026, 12, 31, 23, 30, 0))
  eq(y, 2027) eq(mo, 1) eq(d, 1) eq(h, 0)
  eq(M.midnight(2026, 12, 16), M.utc(2026, 12, 15, 23, 0, 0))
  eq(M.midnight(2026, 7, 1), M.utc(2026, 6, 30, 22, 0, 0))
  eq(M.midnight(2026, 3, 29), M.utc(2026, 3, 28, 23, 0, 0))
end)

check("ISO times with an offset", function()
  eq(M.parseIso("2026-12-16T00:00:00+01:00"), M.utc(2026, 12, 15, 23, 0, 0))
  eq(M.parseIso("2026-10-25T02:15:00+02:00"), M.utc(2026, 10, 25, 0, 15, 0))
  eq(M.parseIso("2026-10-25T02:15:00+01:00"), M.utc(2026, 10, 25, 1, 15, 0))
  eq(M.parseIso("2026-12-16T00:00:00Z"), M.utc(2026, 12, 16, 0, 0, 0))
  eq(M.parseIso("not a time"), nil)
end)

-- ---- sources ---------------------------------------------------------------------------------------------------------

check("elprisetjustnu.se: 96 quarters from local midnight", function()
  local p = assert(M.SOURCES.elprisetjustnu.fetch(2026, 12, 16, "SE3"))
  eq(#p, 96)
  eq(p[1].ts, M.midnight(2026, 12, 16)) eq(p[1].value, 1.30557) eq(p[1].len, 900)
  for i = 2, #p do eq(p[i].ts - p[i - 1].ts, 900, "step " .. i) end
  eq(p[96].ts + 900, M.midnight(2026, 12, 17))
end)

check("elprisetjustnu.se: 92 and 100 quarters on the days summer time starts and ends", function()
  for _, c in ipairs({ { 29, 3, 92 }, { 25, 10, 100 } }) do
    local d, mo, n = c[1], c[2], c[3]
    local p = assert(M.SOURCES.elprisetjustnu.fetch(2026, mo, d, "SE3"))
    eq(#p, n, "quarters")
    for i = 2, #p do eq(p[i].ts - p[i - 1].ts, 900, "step " .. i) end
    eq(p[1].ts, M.midnight(2026, mo, d)) eq(p[#p].ts + 900, M.midnight(2026, mo, d + 1))
  end
end)

check("elprisetjustnu.se: not published yet", function()
  local p, why = M.SOURCES.elprisetjustnu.fetch(2026, 12, 17, "SE3")
  eq(p, nil) eq(why, "later")
end)

check("mgrey.se: hours since midnight, also on the days summer time starts and ends", function()
  local p = assert(M.SOURCES.mgrey.fetch(2026, 12, 16, "SE3", {}))
  eq(#p, 24) eq(p[1].ts, M.midnight(2026, 12, 16)) eq(p[1].value, 1.2327) eq(p[1].len, 3600)
  p = assert(M.SOURCES.mgrey.fetch(2026, 3, 29, "SE3", {}))
  eq(p[3].ts, M.utc(2026, 3, 29, 1, 0, 0), "hour 2 = 03:00+02")
  eq(p[24].ts, M.midnight(2026, 3, 30), "hour 23 = the next midnight")
  p = assert(M.SOURCES.mgrey.fetch(2026, 10, 25, "SE3", {}))
  eq(p[4].ts, M.utc(2026, 10, 25, 1, 0, 0), "hour 3 = 02:00+01")
  eq(p[4].value, -0.0084)
end)

check("mgrey.se: one request for all areas of a day, empty lists mean not published", function()
  local cache = {}
  assert(M.SOURCES.mgrey.fetch(2026, 12, 16, "SE3", cache))
  local n = 0
  for k in pairs(cache) do n = n + 1 eq(k, "mgrey 2026-12-16") end
  eq(n, 1)
  assert(M.SOURCES.mgrey.fetch(2026, 12, 16, "SE4", cache))
  local p, why = M.SOURCES.mgrey.fetch(2026, 12, 17, "SE3", cache)
  eq(p, nil) eq(why, "later")
end)

check("the two sources agree: hourly means of the quarters within 0.1 öre", function()
  local q = assert(M.SOURCES.elprisetjustnu.fetch(2026, 12, 16, "SE3"))
  local h = assert(M.SOURCES.mgrey.fetch(2026, 12, 16, "SE3", {}))
  for i = 1, 24 do
    local sum = 0
    for j = 1, 4 do eq(q[(i - 1) * 4 + j].ts - h[i].ts, (j - 1) * 900) sum = sum + q[(i - 1) * 4 + j].value end
    near(sum / 4, h[i].value, 0.001, "hour " .. (i - 1))
  end
end)

-- ---- choosing a source -----------------------------------------------------------------------------------------------

check("elprisetjustnu.se is the default source", function()
  local A, _, sim = S.load_app()
  local p, name = A.fetchDay(2026, 12, 16, "SE3", {})
  eq(#p, 96) eq(name, "elprisetjustnu")
  eq(#sim.requests, 1)
end)

check("mgrey.se when chosen", function()
  local A, _, sim = S.load_app({ cfg = { SE3 = "yes", source = "mgrey" } })
  local p, name = A.fetchDay(2026, 12, 16, "SE3", {})
  eq(#p, 24) eq(name, "mgrey")
  assert(sim.requests[1]:find("mgrey.se", 1, true))
end)

check("an unknown source falls back to the default", function()
  local A = S.load_app({ cfg = { SE3 = "yes", source = "nowhere" } })
  local _, name = A.fetchDay(2026, 12, 16, "SE3", {})
  eq(name, "elprisetjustnu")
end)

check("an error at the chosen source: the other one is used, and logged", function()
  local A, _, sim = S.load_app({ http = {
    ["https://www.elprisetjustnu.se/api/v1/prices/2026/12-16_SE3.json"] = { 500, "oops" } } })
  local p, name = A.fetchDay(2026, 12, 16, "SE3", {})
  eq(#p, 24) eq(name, "mgrey")
  assert(sim.logs[#sim.logs]:find("mgrey.se used", 1, true), sim.logs[#sim.logs])
end)

check("no fallback when it is off", function()
  local A, _, sim = S.load_app({ cfg = { SE3 = "yes", fallback = "no" }, http = {
    ["https://www.elprisetjustnu.se/api/v1/prices/2026/12-16_SE3.json"] = { 500, "oops" } } })
  local p, why = A.fetchDay(2026, 12, 16, "SE3", {})
  eq(p, nil) assert(why:find("500", 1, true), why)
  eq(#sim.requests, 1)
end)

check("not published yet: the other source is not asked", function()
  local A, _, sim = S.load_app()
  local p, why = A.fetchDay(2026, 12, 17, "SE3", {})
  eq(p, nil) eq(why, "later") eq(#sim.requests, 1)
end)

check("a network error without an answer", function()
  local A = S.load_app({ cfg = { SE3 = "yes", fallback = "no" } , http = {
    ["https://www.elprisetjustnu.se/api/v1/prices/2026/12-16_SE3.json"] = function() return nil, "timeout" end } })
  local p, why = A.fetchDay(2026, 12, 16, "SE3", {})
  eq(p, nil) assert(why:find("timeout", 1, true), why)
end)

-- ---- publishing ------------------------------------------------------------------------------------------------------

check("today is published on the area's topic, tomorrow is retried in 15 minutes after noon", function()
  local A, _, sim = S.load_app()
  local nextFetch = A.fetch(DEC16)
  local sent = sim.sent(TOPIC)
  eq(#sent, 96)
  eq(sent[1].timestamp, A.midnight(2026, 12, 16)) eq(sent[1].value, 1.30557)
  eq(nextFetch, DEC16 + 900)
end)

check("before noon a missing tomorrow is not hurried: next fetch in an hour", function()
  local A = S.load_app()
  eq(A.fetch(stockholm(2026, 12, 16, 9, 0)), stockholm(2026, 12, 16, 10, 0))
end)

check("a missing today is retried in 15 minutes", function()
  local A = S.load_app({ http = {
    ["https://www.elprisetjustnu.se/api/v1/prices/2026/12-16_SE3.json"] = { 404, "not ready" } } })
  local t = stockholm(2026, 12, 16, 0, 5)
  eq(A.fetch(t), t + 900)
end)

check("an unchanged price is not sent again, and timestamps are exactly the same each time", function()
  local A, _, sim = S.load_app()
  A.fetch(DEC16)
  local first = sim.sent(TOPIC)
  sim.clear()
  A.fetch(DEC16 + 900)
  eq(#sim.sent(TOPIC), 0, "second run")
  -- a restarted app sends the same points with the same timestamps (IoT Open keeps one point per timestamp)
  local B, _, sim2 = S.load_app()
  B.fetch(DEC16)
  local again = sim2.sent(TOPIC)
  eq(#again, #first)
  for i = 1, #first do eq(again[i].timestamp, first[i].timestamp) eq(again[i].value, first[i].value) end
end)

check("a changed price is sent again with the same timestamp", function()
  local body
  local A, _, sim = S.load_app({ http = {
    ["https://www.elprisetjustnu.se/api/v1/prices/2026/12-16_SE3.json"] = function() return 200, body end } })
  local f = io.open("tests/fixtures/elprisetjustnu-2026-12-16-SE3.json") body = f:read("a") f:close()
  A.fetch(DEC16)
  sim.clear()
  body = body:gsub('"SEK_per_kWh":%s*1%.30557', '"SEK_per_kWh":1.4', 1)
  A.fetch(DEC16 + 900)
  local sent = sim.sent(TOPIC)
  eq(#sent, 1) eq(sent[1].timestamp, A.midnight(2026, 12, 16)) eq(sent[1].value, 1.4)
end)

check("only the chosen areas are fetched", function()
  local A, _, sim = S.load_app({ cfg = { SE3 = "yes", SE4 = "yes", SE1 = "no" } })
  A.fetch(DEC16)
  eq(#sim.sent("obj/spot/SE3/sek"), 96) eq(#sim.sent("obj/spot/SE4/sek"), 96)
  eq(#sim.sent("obj/spot/SE1/sek"), 0) eq(#sim.sent("obj/spot/SE2/sek"), 0)
  for _, u in ipairs(sim.requests) do assert(not u:find("SE1") and not u:find("SE2"), u) end
end)

check("the price right now is sent when a new quarter starts", function()
  local A, _, sim = S.load_app()
  local t = stockholm(2026, 12, 16, 0, 1)
  A.step(t)
  local now = sim.sent(TOPIC .. "/now")
  eq(#now, 1) eq(now[1].timestamp, A.midnight(2026, 12, 16)) eq(now[1].value, 1.30557)
  A.step(t + 60)
  eq(#sim.sent(TOPIC .. "/now"), 1, "same quarter")
  A.step(t + 15 * 60)
  now = sim.sent(TOPIC .. "/now")
  eq(#now, 2) eq(now[2].timestamp, A.midnight(2026, 12, 16) + 900)
end)

check("no price right now when it is off", function()
  local A, _, sim = S.load_app({ cfg = { SE3 = "yes", current = "no" } })
  A.step(DEC16)
  eq(#sim.sent(TOPIC .. "/now"), 0) eq(#sim.sent(TOPIC), 96)
end)

check("old prices are forgotten after two days", function()
  local A = S.load_app()
  A.fetch(DEC16)
  assert(A.priceAt("SE3", DEC16))
  A.forget(DEC16 + 3 * 86400)
  eq(A.priceAt("SE3", DEC16), nil)
end)

check("a failing step is logged and retried, the app keeps going", function()
  local A, env, sim = S.load_app()
  local pub = env.mq.pub
  env.mq.pub = function() error("broker gone") end
  A.step(DEC16)
  assert(sim.logs[#sim.logs]:find("broker gone", 1, true), sim.logs[#sim.logs])
  env.mq.pub = pub
  A.step(DEC16 + 60)
  eq(#sim.sent(TOPIC), 0, "not yet")
  A.step(DEC16 + 900)
  eq(#sim.sent(TOPIC), 96)
end)

-- ---- IoT Open objects ------------------------------------------------------------------------------------------------

check("setup creates the device and a price and a now function per area", function()
  local A, _, sim = S.load_app({ cfg = { SE3 = "yes", SE4 = "yes" } })
  A.setup()
  eq(#sim.devices, 1) eq(sim.devices[1].meta.device_type, "Spotprice electricity")
  eq(#sim.fns, 4)
  local f = sim.fns[1]
  eq(f.type, "spot price") eq(f.meta.spot_market_area, "SE3") eq(f.meta.topic_read, "obj/spot/SE3/sek")
  eq(f.meta.unit, "SEK/kWh") eq(f.meta.spot_source, "elprisetjustnu.se") eq(f.meta.spot_resolution, "15")
  eq(f.meta.device_id, tostring(sim.devices[1].id))
  eq(sim.fns[2].type, "spot price now") eq(sim.fns[2].meta.topic_read, "obj/spot/SE3/sek/now")
  -- a second start finds them
  A.setup()
  eq(#sim.devices, 1) eq(#sim.fns, 4)
end)

check("a function from the first version is kept and gets the source metadata", function()
  local old = { id = 42, type = "spot price", installation_id = 1001, meta = { name = "Spot price SE3",
    spot_market_area = "SE3", topic_read = "obj/spot/SE3/sek" } }
  local A, _, sim = S.load_app({ cfg = { SE3 = "yes", source = "mgrey", current = "no" },
    devices = { { id = 7, meta = { device_type = "Spotprice electricity" } } }, fns = { old } })
  A.setup()
  eq(#sim.fns, 1) eq(sim.fns[1].id, 42) eq(sim.fns[1].meta.topic_read, "obj/spot/SE3/sek")
  eq(sim.fns[1].meta.spot_source, "mgrey.se") eq(sim.fns[1].meta.spot_resolution, "60")
  eq(sim.api[#sim.api], "PUT /api/v2/functionx/1001/42")
  local n = #sim.api
  A.setup()
  eq(#sim.api, n + 2, "no update when nothing changed")
end)

check("onStart sets up, fetches and steps every minute", function()
  local _, env, sim = S.load_app()
  env.onStart()
  eq(#sim.fns, 2) eq(#sim.timers, 1) eq(sim.timers[1].secs, 60)
  assert(#sim.requests >= 1)
end)

check("app.lua fits in an edge app (under 64 KB) and sets no globals but onStart", function()
  local f = io.open("app.lua", "rb") local n = #f:read("a") f:close()
  assert(n < 65535, n)
  local _, env = S.load_app()
  for k in pairs(env) do
    local known = { SPOT_TEST = 1, SPOT_HTTP = 1, cfg = 1, app = 1, json = 1, lynx = 1, mq = 1, timer = 1, log = 1, onStart = 1 }
    assert(known[k], "global " .. k)
  end
end)

print(string.format("%d tests, %d failed", count, failures))
os.exit(failures == 0 and 0 or 1)
