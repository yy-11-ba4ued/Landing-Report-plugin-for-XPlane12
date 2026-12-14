--[[ ---------------------------------------------------------------------------
  LandingReport.lua — landing report / FOQA-style touchdown analysis for X-Plane
  Version 1.11 · FlyWithLua NG 2.7+ · XP11 / XP12
  SPDX-License-Identifier: GPL-3.0-or-later · Copyright (c) 2026 BA4UED

  What it does
    * Samples every frame inside do_every_frame; the clock accumulates from the
      sim session time, so consecutive landings never drift.
    * Touchdown time is interpolated between the last airborne frame and the
      first on-ground frame; attitude is averaged just before contact.
    * Touchdown sink rate uses sim/flightmodel/position/local_vy (true vertical
      velocity) instead of the lagged barometric VSI. Touchdown G is the peak of
      gforce_normal after a 3-sample median (single-frame spikes dropped, real
      impact preserved), tracked for 1.2 s after contact.
    * 55 s popup (sim time) with KEEP / DISCARD / close. One key=value TXT
      record is written to Output/ when the timer expires or the panel closes.
    * Airborne state is decided from the actual wheel load: the sum of every
      gear's tire normal force over the current gross weight. On the ground that
      ratio is ~1.0; it reaches 0 only when the tires really leave the runway, so
      oleo compression / rebound can no longer fake a liftoff.
    * Bounce: a re-contact within 35 s of the first touchdown, 0.30–10 s airborne
      and ≤ 8 m AGL. When the wheel-load data is available the physical evidence
      decides (tires unloaded = real bounce); otherwise it falls back to "rise
      0.25 m above the rolling attitude plus a real sink rate".
    * Strikes (tail / wingtip / structure) come from misc contact points and are
      filtered against gear geometry, so third-party gear noise is ignored.
    * One main gear lifting and settling back while the aircraft stays down is
      logged as GEAR_REBOUND: it is not a bounce, and the touchdown-G score only
      looks at the first 0.5 s so that re-contact cannot pose as a hard landing.
    * The weather at touchdown (visibility, ceiling, cloud cover, rain,
      turbulence, QNH, OAT) is recorded next to the wind, along with the sim
      local/Zulu time, so a report can be reproduced later.
    * The runway index loads at script start, so short hops that never climb
      above 150 m still get a runway diagram and touchdown-zone distance.

  Install
    1) Copy LandingReport.lua to <XP>/Resources/plugins/FlyWithLua/Scripts/
    2) Generate the runway index once (Python 3, from your own X-Plane install):
         python tools/build_runway_index.py "<XP root>"
       then copy LandingReport_data/RunwayIndex.txt next to the script:
         <XP>/Resources/plugins/FlyWithLua/Scripts/LandingReport_data/RunwayIndex.txt
    3) FlyWithLua menu → Reload Lua Scripts. Disable other landing-rate plugins
       (LandingRate.lua, XGS, ...) to avoid overlapping popups.

  Logs: Output/LandingReport.txt — every field is documented in docs/LogSpec.txt
--------------------------------------------------------------------------- ]]

-- ============================= 用户配置 =====================================
local cfg = {
  popup_seconds        = 55,     -- 弹窗停留时间（秒，模拟时间）
  panel_w              = 520,    -- 面板像素宽（1080p 基准）
  panel_h              = 404,    -- 面板像素高
  anchor_x             = 0.0,    -- 0=贴左 0.5=居中 1=贴右
  anchor_y             = 0.0,    -- 0=贴底 1=贴顶
  margin               = 16,     -- 贴边留白（像素，随 UI 缩放）
  bg_alpha             = 0.55,   -- 背景不透明度：越小越透（0.0 全透 / 1.0 全实）
  save_txt             = true,   -- 写 Output/LandingReport.txt（唯一的日志）
  save_csv             = false,  -- 默认不写 CSV；需要机器分析时改成 true
  record_touch_and_go  = true,   -- 连续起落(touch&go)也记录
  bounce_window        = 35,     -- 首次接地后多少秒内算“同一次着陆”（再晚也不可能发生第二次着陆）
  bounce_airtime       = 10.0,   -- 弹跳：两次接地的空中时间上限（秒）
  bounce_agl           = 8.0,    -- 弹跳：离地最大高度上限（米）；超过即判定为复飞/新一次落地
  bounce_rise          = 0.25,   -- 弹跳：比"接地后的正常滚动姿态"抬高多少才算离地（米）——
                                 --   y_agl 是机身参考点离地高，738 滑跑时就约 0.6 m，
                                 --   所以只能看"相对基准抬升"，不能用绝对 AGL 当阈值
  bounce_vs            = 100,    -- 弹跳：再次接地时的下降率下限（fpm）。真弹跳必然以明显下降率砸回，
                                 --   只有 on_ground 掉一下、垂直速度≈0 的是减震支柱回弹
  bounce_airmin        = 0.30,   -- 弹跳：最短空中时间（秒），更短视为起落架抖动
  g_score_window       = 0.50,   -- 评分用接地冲击窗（秒）：只取接地后这段时间的过载峰值
  wheel_load_off       = 0.05,   -- 离地判据（物理）：全部机轮法向载荷之和占总重的比例低于它 = 真的离地
  wheel_off_min        = 0.10,   -- 离地要持续这么久才算数（秒），滤掉单帧
  touch_min_airtime    = 0.40,   -- 新报告：最少离地时间（秒），更短视为轮子抖动
  show_diagram         = true,   -- 显示跑道示意图
}
LR_CFG = cfg
LR_VERSION = "1.11"

-- 本地时区偏移（日志里的 ISO 8601 时间戳用）
local TZ_SUFFIX = "+00:00"
do
  local diff = os.difftime(os.time(), os.time(os.date("!*t")))     -- 秒
  local sign = (diff >= 0) and "+" or "-"
  diff = math.abs(diff)
  TZ_SUFFIX = string.format("%s%02d:%02d", sign,
    math.floor(diff / 3600), math.floor((diff % 3600) / 60))
end

local function iso_now()
  local m = os.date("*t")
  return string.format("%04d-%02d-%02dT%02d:%02d:%02d%s",
    m.year, m.month, m.day, m.hour, m.min, m.sec, TZ_SUFFIX)
end

-- ============================= DataRef ======================================
dataref("dr_agl",    "sim/flightmodel/position/y_agl",              "readonly")
dataref("dr_vs",     "sim/flightmodel/position/vh_ind_fpm",         "readonly")
dataref("dr_lvy",    "sim/flightmodel/position/local_vy",           "readonly")
dataref("dr_gf",     "sim/flightmodel2/misc/gforce_normal",         "readonly")
dataref("dr_pit",    "sim/flightmodel/position/theta",              "readonly")
dataref("dr_rol",    "sim/flightmodel/position/phi",                "readonly")
dataref("dr_prad",   "sim/flightmodel/position/theta_dot",          "readonly")
dataref("dr_hdg",    "sim/flightmodel/position/psi",                "readonly")
dataref("dr_gs",     "sim/flightmodel/position/groundspeed",        "readonly")
dataref("dr_ias",    "sim/flightmodel/position/indicated_airspeed", "readonly")
dataref("dr_tas",    "sim/flightmodel/position/true_airspeed",      "readonly")
dataref("dr_lat",    "sim/flightmodel/position/latitude",           "readonly")
dataref("dr_lon",    "sim/flightmodel/position/longitude",          "readonly")
dataref("dr_el",     "sim/flightmodel/position/elevation",          "readonly")
dataref("dr_ong",    "sim/flightmodel/failures/onground_any",       "readonly")
dataref("dr_onga",   "sim/flightmodel/failures/onground_all",       "readonly")
dataref("dr_pause",  "sim/time/paused",                             "readonly")
dataref("dr_replay", "sim/time/is_in_replay",                       "readonly")
dataref("dr_rtime",  "sim/time/total_running_time_sec",             "readonly")
dataref("dr_speed",  "sim/time/sim_speed_actual",                   "readonly")
-- 起降阶段判定（区分落地 / 起飞 / 复飞，避免误判）
dataref("dr_thr",    "sim/cockpit2/engine/actuators/throttle_ratio_all", "readonly")
dataref("dr_flap",   "sim/cockpit2/controls/flap_system_deploy_ratio",   "readonly")
dataref("dr_brake",  "sim/cockpit2/controls/left_brake_ratio",           "readonly")
dataref("dr_abrk",   "sim/cockpit2/switches/auto_brake_level",           "readonly")
dataref("dr_mmax",   "sim/aircraft/weight/acf_m_max",                    "readonly")

-- 非起落架接触点（擦尾 / 翼尖 / 浮筒 / 结构）：0..9 共 10 个 misc body
local mis_active = dataref_table("sim/flightmodel2/misc/contact/active")
local mis_force  = dataref_table("sim/flightmodel2/misc/contact/force")
local mis_speed  = dataref_table("sim/flightmodel2/misc/contact/speed")
local mis_x      = dataref_table("sim/flightmodel2/misc/contact/x")
local mis_y      = dataref_table("sim/flightmodel2/misc/contact/y")
local mis_z      = dataref_table("sim/flightmodel2/misc/contact/z")
local mis_water  = dataref_table("sim/flightmodel2/misc/contact/on_water")
local gear_ong   = dataref_table("sim/flightmodel2/gear/on_ground")
-- 每个机轮的法向载荷（N）：这是"轮子到底有没有被跑道托着"的直接测量，
-- 比 on_ground 布尔量可靠得多——布尔量会抖，载荷不会撒谎。
local ok_vfrc, gear_vfrc = pcall(dataref_table, "sim/flightmodel2/gear/tire_vertical_force_n_mtr")
if not ok_vfrc then gear_vfrc = nil end
local gear_xn    = dataref_table("sim/aircraft/parts/acf_gear_xnodef")
local gear_type  = dataref_table("sim/aircraft/parts/acf_gear_type")

-- 起落架几何：用来区分"真翼尖/擦尾"和"起落架附近的 misc 接触噪声"
local gear_ref, gear_xlim = nil, 3.0
local function gear_init()
  if gear_ref then return end
  local minx, maxx, idx = math.huge, 0, nil
  for i = 0, 9 do
    local t = (gear_type and gear_type[i]) or 0
    local x = (gear_xn and gear_xn[i]) or 0
    if t ~= 0 then
      if math.abs(x) < minx then minx, idx = math.abs(x), i end
      if math.abs(x) > maxx then maxx = math.abs(x) end
    end
  end
  gear_ref = idx                                  -- 前轮（或后三点机的尾轮）
  gear_xlim = (maxx > 0.5) and maxx or 3.0
end
dataref("dr_zulu",   "sim/time/zulu_time_sec",                      "readonly")
dataref("dr_ltime",  "sim/time/local_time_sec",                     "readonly")
dataref("dr_wdir",   "sim/weather/aircraft/wind_now_direction_degt","readonly")
dataref("dr_wspd",   "sim/weather/aircraft/wind_now_speed_msc",     "readonly")
dataref("dr_wt",     "sim/flightmodel/weight/m_total",              "readonly")
dataref("dr_fuel",   "sim/flightmodel/weight/m_fuel_total",         "readonly")

-- 天气（顺带把这次的天气条件记进报告：能证明"当时是什么天气"，也方便事后复盘）
-- 这些 DataRef 在个别版本/机模里可能不存在，用 soft 绑定：找不到就置 nil，日志留空，不报错。
local function soft_dataref(var, name)
  local ok = pcall(dataref, var, name, "readonly")
  if not ok then _G[var] = nil end
  return ok
end
soft_dataref("dr_wx_vis", "sim/weather/aircraft/visibility_reported_sm")
soft_dataref("dr_wx_qnh", "sim/weather/aircraft/qnh_pas")
soft_dataref("dr_wx_oat", "sim/weather/aircraft/temperature_ambient_deg_c")
local ok_cvr, wx_cover = pcall(dataref_table, "sim/weather/aircraft/cloud_coverage_percent")
if not ok_cvr then wx_cover = nil end
local ok_cld, wx_cloud = pcall(dataref_table, "sim/weather/aircraft/cloud_base_msl_m")
if not ok_cld then wx_cloud = nil end
local ok_trb, wx_turb  = pcall(dataref_table, "sim/weather/aircraft/turbulence")
if not ok_trb then wx_turb = nil end
soft_dataref("dr_wx_rain", "sim/weather/region/rain_percent")

-- ============================= 环形缓冲区 ===================================
local NBUF = 4096
local bt, bagl, bvs, bg, bgm, bpit, brol, bpr = {}, {}, {}, {}, {}, {}, {}, {}
local blvy = {}
local bhdg, bgs, bias, blat, blon, bel, bon = {}, {}, {}, {}, {}, {}, {}
local sh  = 0      -- 下一次写入下标
local cnt = 0      -- 已写入样本数（<=NBUF）

-- 3 点中值：只滞后 1 帧，单帧毛刺被完全丢掉，2 帧以上的真实冲击原样保留。
-- 之前用 0.09 s 一阶 EMA，实测会把 3~5 帧的接地冲击削到 30%~40%，读数系统性偏小。
local function median3(src, buf)
  local a, b, c = src[1], src[2], src[3]
  if a > b then a, b = b, a end
  if b > c then b, c = c, b end
  if a > b then a, b = b, a end
  buf[1], buf[2], buf[3] = a, b, c
  return b
end

-- ============================= 运行状态 =====================================
local t_now      = 0      -- 运行时钟（模拟时间，暂停不累加）
local raw_base   = nil
local last_rel   = 0
local air_since  = nil
local air_peak   = 0      -- 本次离地期间最大 AGL（区分弹跳/复飞）
local takeoff_mode, takeoff_ts  -- 已停用（v1.4 去掉起飞阶段判定），保留变量名防止旧代码引用
local on_prev    = false
local g_filt     = nil    -- 过载 3 点中值（去单帧尖峰，同时保留真实接地冲击的幅值）
local g_win      = { 0, 0, 0 }
local g_sort     = { 0, 0, 0 }
local agl_filt   = 0      -- 离地高同样走 3 点中值：y_agl 偶尔会单帧跳一下，不能让"假抬高"触发弹跳
local agl_win    = { 0, 0, 0 }
local agl_sort   = { 0, 0, 0 }
local air_base   = nil    -- 本次离地瞬间的 AGL 基准（=接地后正常滚动姿态），弹跳只算相对它的抬升
local wheel_ratio = nil   -- 全部机轮法向载荷 / 总重：约 1.0=完全压在地上，≈0=真离地
local wheel_peak  = 0     -- 见过的最小"压地"比例峰值，用来确认这套载荷数据是活的
local wheel_off_since = nil
local air_phys    = false -- 本次离地是由机轮载荷判定的（物理证据），不是靠 on_ground 标志
local gear_ratio  = {}    -- 每个机轮载荷占全重的比例（本帧），用于识别"单侧主轮被抬起"
local gear_loaded = {}    -- 每个机轮是否处于受压状态
local gear_seen   = {}    -- 该机轮是否曾经压过地（否则不算"重新接地"）
local gear_off_t  = {}    -- 该机轮卸载的时刻
local vy_up_sign = 1      -- local_vy 的符号约定（+1=向上为正），飞行中用 AGL 斜率自动校准
local cooldown   = 0      -- 该时刻之前不触发新记录
local last_lat, last_lon, last_el = nil, nil, nil
local R          = nil    -- 当前报告
local RW         = nil    -- 跑道索引
local toast      = nil

local function log(msg)
  if logMsg then logMsg("LandingReport: " .. tostring(msg)) end
end

-- ============================= 基础工具 =====================================
local function split(s, sep)
  local out, i = {}, 1
  while true do
    local j = string.find(s, sep, i, true)
    if not j then out[#out + 1] = string.sub(s, i); break end
    out[#out + 1] = string.sub(s, i, j - 1)
    i = j + 1
  end
  return out
end

local function idx_back(k)          -- k=0 表示本帧，k=1 表示上一帧
  local i = sh - k
  if i < 1 then i = i + NBUF end
  return i
end

local function angdiff(a, b)
  local d = (a - b) % 360
  if d > 180 then d = d - 360 end
  return d
end

-- LuaJIT 有 math.atan2；Lua 5.3+ 用 math.atan(y, x)
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

-- 时间窗内的均值（x = 相对窗口右端的秒数，避免大数相减）
local function win_avg(arr, t0, t1, only_air)
  local n, sy = 0, 0
  for k = 0, cnt - 1 do
    local i = idx_back(k)
    local ts = bt[i]
    if ts < t0 then break end
    if ts <= t1 and (not only_air or bon[i] == 0) then
      n = n + 1
      sy = sy + arr[i]
    end
  end
  if n == 0 then return nil end
  return sy / n
end

-- 时间窗内的一元线性回归，返回 (斜率, 右端值)
local function win_fit(arr, t0, t1, only_air)
  local n, sx, sy, sxx, sxy = 0, 0, 0, 0, 0
  for k = 0, cnt - 1 do
    local i = idx_back(k)
    local ts = bt[i]
    if ts < t0 then break end
    if ts <= t1 and (not only_air or bon[i] == 0) then
      local x = ts - t1
      local y = arr[i]
      n = n + 1
      sx = sx + x
      sy = sy + y
      sxx = sxx + x * x
      sxy = sxy + x * y
    end
  end
  if n < 3 then return nil end
  local den = n * sxx - sx * sx
  if den < 1e-9 then return nil end
  local slope = (n * sxy - sx * sy) / den
  local at_end = (sy - slope * sx) / n
  return slope, at_end
end

local function win_min(arr, t0, t1)
  local m = nil
  for k = 0, cnt - 1 do
    local i = idx_back(k)
    local ts = bt[i]
    if ts < t0 then break end
    if ts <= t1 then
      local v = arr[i]
      if m == nil or v < m then m = v end
    end
  end
  return m
end

local function fmt_hms(sec)
  if not sec then return "--:--:--" end
  sec = math.floor(sec) % 86400
  return string.format("%02d:%02d:%02d", math.floor(sec / 3600),
    math.floor((sec % 3600) / 60), sec % 60)
end

-- ============================= 时钟 =========================================
-- sim/time/total_running_time_sec 是 float，直接用差值会有量化误差；
-- 这里只取“相对定基点”的差值（数值很小、精度高），并按 sim_speed_actual
-- 折算成模拟时间（开时间加速也准）。每 60 秒重新定基一次。
local function rebase_sessions(shift)
  for k = 0, cnt - 1 do
    local i = idx_back(k)
    bt[i] = bt[i] - shift
  end
  if R then
    R.t_td = R.t_td - shift
    R.show_until = R.show_until - shift
  end
  if air_since then air_since = air_since - shift end
  cooldown = cooldown - shift
  t_now = t_now - shift
end

local function clock_tick(paused)
  local raw = dr_rtime
  if raw_base == nil then
    raw_base = raw
    last_rel = 0
    return 0
  end
  if paused then
    raw_base = raw
    last_rel = 0
    return 0
  end
  local rel = raw - raw_base
  if rel < last_rel then              -- sim 时间被重置（载入场景等）
    raw_base = raw
    last_rel = 0
    rel = 0
  end
  local dt_wall = rel - last_rel
  if dt_wall < 0 then dt_wall = 0 end
  if dt_wall > 0.5 then dt_wall = 0.5 end
  last_rel = rel

  local mult = dr_speed
  if (not mult) or mult <= 0 then mult = 1 end
  if mult > 16 then mult = 16 end
  local dt = dt_wall * mult
  t_now = t_now + dt

  if t_now > 60 then                  -- 重新定基，保持数值精度
    rebase_sessions(t_now)
    raw_base = raw
    last_rel = 0
  end
  return dt
end

-- ============================= 跑道索引 =====================================
local function load_index()
  if RW then return end
  local path = SCRIPT_DIRECTORY .. "LandingReport_data" .. DIRECTORY_SEPARATOR .. "RunwayIndex.txt"
  local f = io.open(path, "r")
  if not f then
    log("RunwayIndex.txt 不存在，跑道/偏移量功能将不可用: " .. path)
    RW = {}
    return
  end
  local t, n = {}, 0
  for line in f:lines() do
    if string.sub(line, 1, 1) ~= "#" then
      local p = split(line, "|")
      if #p >= 12 then
        n = n + 1
        t[n] = {
          icao = p[1], name = p[2], a = p[3],
          alat = tonumber(p[4]), alon = tonumber(p[5]),
          b = p[6], blat = tonumber(p[7]), blon = tonumber(p[8]),
          len = tonumber(p[9]), wid = tonumber(p[10]) or 30,
          surf = p[12],
        }
      end
    end
  end
  f:close()
  RW = t
end

local function nearest_runway(lat, lon, hdg)
  if RW == nil then load_index() end
  if not RW or #RW == 0 then return nil end
  local cosl = math.cos(lat * 0.0174532925)
  local best, bestsc = nil, nil
  local n_icao, n_km = nil, nil          -- 最近的机场（即使不在跑道上，也给个参照）
  local m_per_deg_lat = 110574.0
  local m_per_deg_lon = 111320.0
  for i = 1, #RW do
    local r = RW[i]
    local dlat = lat - r.alat
    local dlon = lon - r.alon
    if math.abs(dlat) < 0.25 and math.abs(dlon) < 0.30 then
      local bx = (r.blon - r.alon) * cosl * m_per_deg_lon
      local by = (r.blat - r.alat) * m_per_deg_lat
      local ax, ay = dlon * cosl * m_per_deg_lon, dlat * m_per_deg_lat
      local d1 = math.sqrt(ax * ax + ay * ay)
      local d2 = math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by))
      local dd = math.min(d1, d2) / 1000.0
      if not n_km or dd < n_km then
        n_icao, n_km = r.icao, dd
      end
    end
    if math.abs(dlat) < 0.07 and math.abs(dlon) < 0.09 then
      local dxA = dlon * cosl * m_per_deg_lon
      local dyA = dlat * m_per_deg_lat
      local exB = (r.blon - r.alon) * cosl * m_per_deg_lon
      local eyB = (r.blat - r.alat) * m_per_deg_lat
      local lu = math.sqrt(exB * exB + eyB * eyB)
      if lu > 60 then
        local ux, uy = exB / lu, eyB / lu
        local s = dxA * ux + dyA * uy
        local cross = ux * dyA - uy * dxA          -- >0 = 在 A→B 方向左侧
        if s > -100 and s < lu + 600 and math.abs(cross) < (r.wid * 0.5 + 70) then
          local sc = math.abs(cross)
          if not bestsc or sc < bestsc then
            bestsc = sc
            best = { r = r, lu = lu, s = s, cross = cross }
          end
        end
      end
    end
  end
  if not best then return nil, n_icao, n_km end

  local r = best.r
  local exB = (r.blon - r.alon) * cosl * m_per_deg_lon
  local eyB = (r.blat - r.alat) * m_per_deg_lat
  local hdgAB = math.deg(atan2(exB, eyB))
  hdgAB = (hdgAB + 360) % 360

  local dir_ab = math.abs(angdiff(hdg, hdgAB)) <= math.abs(angdiff(hdg, hdgAB + 180))
  local id, dist, off, rhdg, tlat, tlon
  if dir_ab then
    id, dist, off, rhdg = r.a, best.s, best.cross, hdgAB
    tlat, tlon = r.alat, r.alon
  else
    id, dist, off, rhdg = r.b, best.lu - best.s, -best.cross, (hdgAB + 180) % 360
    tlat, tlon = r.blat, r.blon
  end
  return {
    icao = r.icao, name = r.name, rwy = id, len = best.lu, wid = r.wid,
    dist = dist, off = off, remain = best.lu - dist, hdg = rhdg,
    thr_lat = tlat, thr_lon = tlon, surf = r.surf,
  }, n_icao, n_km
end

-- ============================= 评分 =========================================
-- 机型档位：运输机/支线/公务机/轻型机的容差完全不同，不能一套阈值打天下
local ACF_MAP = {
  { "B744", "heavy" }, { "B748", "heavy" }, { "B77W", "heavy" }, { "B772", "heavy" },
  { "B763", "heavy" }, { "A388", "heavy" }, { "A359", "heavy" }, { "A346", "heavy" },
  { "A333", "heavy" }, { "A332", "heavy" },
  { "B738", "narrow" }, { "B737", "narrow" }, { "B739", "narrow" }, { "B38M", "narrow" },
  { "B39M", "narrow" }, { "B736", "narrow" }, { "A320", "narrow" }, { "A321", "narrow" },
  { "A319", "narrow" }, { "A318", "narrow" }, { "A20N", "narrow" }, { "A21N", "narrow" },
  { "CRJ", "regional" }, { "E170", "regional" }, { "E175", "regional" }, { "E190", "regional" },
  { "E195", "regional" }, { "AT7", "regional" }, { "DH8", "regional" }, { "Q400", "regional" },
  { "C172", "ga" }, { "C152", "ga" }, { "C182", "ga" }, { "C206", "ga" }, { "C208", "ga" },
  { "PA28", "ga" }, { "P28A", "ga" }, { "PA18", "ga" }, { "SR22", "ga" }, { "DA40", "ga" },
  { "DA42", "ga" }, { "M20P", "ga" }, { "BE36", "ga" }, { "BE58", "ga" }, { "RV7", "ga" },
  { "C25", "bizjet" }, { "C56X", "bizjet" }, { "C68A", "bizjet" }, { "C750", "bizjet" },
  { "E55P", "bizjet" }, { "GLF", "bizjet" }, { "LJ", "bizjet" }, { "PC12", "bizjet" },
  { "TBM", "bizjet" }, { "BE20", "bizjet" },
}

-- 机型分档：ideal=不扣分起点，hard=扣满分的位置。
-- ideal 取“正常航班真实接地水平”，不是抹油理想值：737 接地瞬间常见 120~200 fpm、
-- 1.2~1.5 G，接地惯性点 300~500 m。hard 对齐波音检查门槛：600 fpm / 2.1 G。
local PROFILE = {
  heavy    = { sink_ideal = 150, sink_hard = 700, g_ideal = 1.22, g_hard = 2.10,
               off_good = 1.5, off_bad = 15, tdz_lo = 300, tdz_hi = 650, tdz_bad = 1300,
               pitch_lo = 1.3, pitch_hi = 6.5, roll_good = 1.0, roll_bad = 6.0 },
  narrow   = { sink_ideal = 140, sink_hard = 620, g_ideal = 1.20, g_hard = 2.00,
               off_good = 1.5, off_bad = 15, tdz_lo = 250, tdz_hi = 550, tdz_bad = 1150,
               pitch_lo = 1.2, pitch_hi = 7.0, roll_good = 1.0, roll_bad = 6.0 },
  regional = { sink_ideal = 135, sink_hard = 620, g_ideal = 1.18, g_hard = 1.95,
               off_good = 2.0, off_bad = 18, tdz_lo = 220, tdz_hi = 520, tdz_bad = 1100,
               pitch_lo = 1.6, pitch_hi = 8.0, roll_good = 1.5, roll_bad = 8.0 },
  bizjet   = { sink_ideal = 120, sink_hard = 580, g_ideal = 1.15, g_hard = 1.85,
               off_good = 1.5, off_bad = 14, tdz_lo = 200, tdz_hi = 480, tdz_bad = 1000,
               pitch_lo = 1.6, pitch_hi = 8.0, roll_good = 1.5, roll_bad = 7.0 },
  ga       = { sink_ideal = 180, sink_hard = 800, g_ideal = 1.25, g_hard = 2.20,
               off_good = 3.0, off_bad = 25, tdz_lo = 200, tdz_hi = 550, tdz_bad = 1300,
               pitch_lo = 0.8, pitch_hi = 9.0, roll_good = 2.0, roll_bad = 10.0 },
}

local function acf_class()
  local icao = tostring(PLANE_ICAO or ""):upper()
  for i = 1, #ACF_MAP do
    local k, v = ACF_MAP[i][1], ACF_MAP[i][2]
    if #icao >= #k and icao:sub(1, #k) == k then return v end
  end
  local t = (dr_wt or 0) / 1000.0        -- 吨
  if t >= 80 then return "heavy" end
  if t >= 30 then return "narrow" end
  if t >= 8 then return "regional" end
  return "ga"
end

local function grade_of(score)
  if score >= 96 then return "SMOOTH LANDING",    0.20, 0.95, 0.35 end
  if score >= 86 then return "GOOD LANDING",      0.45, 0.90, 0.30 end
  if score >= 74 then return "ACCEPTABLE",        0.95, 0.85, 0.25 end
  if score >= 62 then return "FIRM LANDING",      1.00, 0.55, 0.15 end
  if score >= 46 then return "HARD LANDING",      1.00, 0.32, 0.10 end
  return "SEVERE / CHECK ACFT", 1.00, 0.12, 0.12
end

local function neg(x, cap)
  if x ~= x then return 0 end          -- NaN 保护
  if x < 0 then return 0 end
  if x > (cap or 1.8) then return (cap or 1.8) end
  return x
end

local function compute_score(r)
  local cls = acf_class()
  local p = PROFILE[cls] or PROFILE.narrow
  r.acf_class = cls

  local W_SINK, W_G, W_OFF, W_TDZ, W_PITCH, W_ROLL = 30, 24, 12, 12, 10, 6
  local pen_total = 0
  local pen = {}

  -- 接地下降率：从 ideal 起扣，hard 处扣满（v1.5 收紧：ideal 是“无感接地”的水平）
  local v = math.abs(r.vs_fpm or 0)
  pen.sink = W_SINK * neg((v - p.sink_ideal) / (p.sink_hard - p.sink_ideal)) ^ 0.90
  pen_total = pen_total + pen.sink

  -- 过载峰值（同样从 ideal 起扣，窄体 1.72 G 扣满）
  -- 评分用"接地冲击窗"内的峰值（g_imp）：接地 0.5 s 之后单个主轮被重新抬起再落回，
  -- 那是另一回事（会单独记 GEAR_REBOUND 事件），不能拿来当整机砸地的过载。
  local g = r.g_imp or r.g_peak or 1
  pen.g = W_G * neg((g - p.g_ideal) / (p.g_hard - p.g_ideal)) ^ 0.90
  pen_total = pen_total + pen.g

  -- 横向偏移
  if r.off then
    pen.off = W_OFF * neg((math.abs(r.off) - p.off_good) / (p.off_bad - p.off_good)) ^ 0.90
  else
    pen.off = W_OFF * 0.45              -- 无跑道数据，按部分扣分
  end
  pen_total = pen_total + pen.off

  -- 接地区域（远/近）
  pen.tdz = 0
  if r.dist then
    local dd = r.dist
    if dd > p.tdz_hi then
      pen.tdz = W_TDZ * neg((dd - p.tdz_hi) / (p.tdz_bad - p.tdz_hi))
    elseif dd < p.tdz_lo - 150 then
      pen.tdz = W_TDZ * neg(((p.tdz_lo - 150) - dd) / 300.0)
    end
  end
  pen_total = pen_total + pen.tdz

  -- 俯仰
  local pit = r.pitch or 0
  local pdev = 0
  if pit < p.pitch_lo then pdev = (p.pitch_lo - pit) / 3.0
  elseif pit > p.pitch_hi then pdev = (pit - p.pitch_hi) / 5.0 end
  pen.pitch = W_PITCH * neg(pdev)
  pen_total = pen_total + pen.pitch

  -- 滚转
  pen.roll = W_ROLL * neg((math.abs(r.roll or 0) - p.roll_good) / (p.roll_bad - p.roll_good)) ^ 0.9
  pen_total = pen_total + pen.roll

  -- 事件扣分：弹跳、结构擦碰、跑出跑道
  local nb = r.bounce or 0
  pen.bounce = (nb > 0) and math.min(24, 7 * nb) or 0
  local ns = (r.strikes and #r.strikes) or 0
  pen.strike = (ns > 0) and math.min(45, 26 * ns) or 0
  pen.rwy = (r.on_rwy == false) and 10 or 0
  pen_total = pen_total + pen.bounce + pen.strike + pen.rwy

  local score = 100 - pen_total
  if score < 0 then score = 0 elseif score > 100 then score = 100 end
  r.score = math.floor(score * 10 + 0.5) / 10      -- 保留 1 位小数（v1.5）
  r.pen_total = math.floor(pen_total * 10 + 0.5) / 10
  r.pen = pen
  local t, cr, cg, cb = grade_of(r.score)
  r.grade, r.gr, r.gg, r.gb = t, cr, cg, cb
end

-- ============================= 生成报告 =====================================
-- 接地那一刻的天气快照：能见度、云底（AGL）、云量、降雨、颠簸、QNH、外界温度
local function wx_snapshot(elev_m)
  local w = {}
  if dr_wx_vis ~= nil then w.vis_sm = dr_wx_vis end
  if dr_wx_qnh ~= nil and dr_wx_qnh > 10000 then w.qnh_hpa = dr_wx_qnh / 100 end
  if dr_wx_oat ~= nil then w.oat_c = dr_wx_oat end
  if dr_wx_rain ~= nil then w.rain_pct = dr_wx_rain * 100 end
  if wx_cover then
    local best = 0
    for k = 0, 2 do
      local c = wx_cover[k] or 0
      if c > best then best = c end
    end
    if best > 0 then w.cover_pct = best * 100 end
  end
  if wx_cover and wx_cloud then
    local base = nil
    for k = 0, 2 do
      local c = wx_cover[k] or 0
      local b = wx_cloud[k] or 0
      if c >= 0.05 and b > 0 and (base == nil or b < base) then base = b end
    end
    if base and elev_m then
      base = base - elev_m                      -- 云底按 AGL（离地）
      if base < 0 then base = 0 end
    end
    if base then w.ceil_ft = base * 3.28084 end
  end
  if wx_turb then
    local tm = 0
    for k = 0, 12 do
      local t = wx_turb[k] or 0
      if t > tm then tm = t end
    end
    w.turb = tm
  end
  return w
end

local function build_report(t_hit, phase)
  local i_air = idx_back(1)          -- 接地前最后一帧
  local i_now = idx_back(0)          -- 接地帧
  local t_air = bt[i_air]
  local t_td  = (t_air + bt[i_now]) * 0.5      -- 亚帧插值

  -- 接地下降率：用 local_vy（机体在本地坐标系的真实垂直速度，米/秒），
  -- 不用 vh_ind_fpm —— 那是气压 VSI，有阻尼和滞后，落地瞬间读数会偏小。
  -- 前景 0.08 s 均值只为去抖，不跨进拉平段，避免把接地点之前的减速率也算进去。
  local vy_raw = win_avg(blvy, t_td - 0.08, t_td, true)
  if vy_raw and math.abs(vy_raw) < 0.12 then vy_raw = nil end   -- dataref 不可用时别把 0 当真
  local vs_geo = win_fit(bel, t_td - 0.55, t_td, true)
  local vs_geo_fpm = vs_geo and (vs_geo * 196.85) or nil
  local vs_inst = win_avg(bvs, t_td - 0.08, t_td, true)
  local vs_fpm = (vy_raw and (vy_raw * vy_up_sign * 196.85)) or vs_geo_fpm or vs_inst or bvs[i_air]

  -- 姿态：接地前 0.12 s 均值（去毛刺）
  local pitch = win_avg(bpit, t_td - 0.12, t_td, true) or bpit[i_air]
  local roll  = win_avg(brol, t_td - 0.12, t_td, true) or brol[i_air]
  local prate = bpr[i_air]

  local g_td = bgm[i_air] or bg[i_air]
  local g_peak = math.max(g_td, bgm[i_now] or bg[i_now])

  -- 50 ft 处的下降率（取穿过 15 m AGL 那一帧的 local_vy，即时值，不含后面的拉平段）
  local i50 = nil
  for k = 2, cnt - 1 do
    local i = idx_back(k)
    if bon[i] == 0 and bagl[i] >= 15.0 then
      i50 = i
      break
    end
  end
  local vs_50 = nil
  if i50 then
    local vy50 = blvy[i50]
    if vy50 and math.abs(vy50) >= 0.12 then
      vs_50 = vy50 * vy_up_sign * 196.85
    else
      local dt50 = t_td - bt[i50]
      if dt50 > 0.3 then vs_50 = (bel[i_now] - bel[i50]) / dt50 * 196.85 end
    end
  end

  local vs_max = win_min(bvs, t_td - 10, t_td)

  local lat, lon = blat[i_now], blon[i_now]
  local elev = bel[i_now]
  local hdg = bhdg[i_air]
  local gs_kt = bgs[i_air] * 1.943844
  local ias = bias[i_air]
  local tas_kt = dr_tas * 1.943844
  local wdir, wspd_kt = dr_wdir, dr_wspd * 1.943844

  local rwy, n_icao, n_km = nearest_runway(lat, lon, hdg)

  local wx = wx_snapshot(elev)

  local r = {
    t_td = t_td,
    t_air = t_air,
    lat = lat, lon = lon, elev = elev, hdg = hdg,
    vs_fpm = vs_fpm, vs_geo = vs_geo, vs_inst = vs_inst, vs_50 = vs_50, vs_max = vs_max,
    g_td = g_td, g_peak = g_peak, g_imp = g_peak,
    wx = wx,
    gear_rebound = 0,
    pitch = pitch, roll = roll, prate = prate,
    gs_kt = gs_kt, ias_kt = ias, tas_kt = tas_kt,
    wdir = wdir, wspd_kt = wspd_kt,
    weight_t = dr_wt / 1000.0, fuel_t = dr_fuel / 1000.0,
    bounce = 0,
    bounces = {},
    strikes = {},
    bounce_max_vs = 0,
    bounce_max_g = 0,
    agl_td = agl_filt,        -- 接地瞬间的机身离地高：弹跳只算相对它的抬升
    phase = phase or "LANDING",
    nose_delay = nil,
    time_str = os.date("%H:%M:%S"),
    date_str = os.date("%Y-%m-%d"),
    iso = iso_now(),
    sim_local = fmt_hms(dr_ltime),
    sim_zulu = fmt_hms(dr_zulu),
    acf = PLANE_ICAO or "????",
    tail = PLANE_TAILNUMBER or "",
    dt_mean = 0,
    visible = true,
    cancelled = false,
    kept = false,
    saved = false,
    show_until = t_now + cfg.popup_seconds,
    rwy = rwy,
    near_icao = n_icao,
    near_km = n_km,
  }

  -- 采样间隔与帧率（用于验证采样精度，也写进日志）
  if cnt > 20 then
    local span = bt[i_now] - bt[idx_back(20)]
    if span > 0 then r.dt_mean = span / 20 end
  end

  if rwy then
    r.icao = rwy.icao
    r.rwy_name = rwy.rwy
    r.off = rwy.off
    if math.abs(r.off) < 0.05 then r.off = 0 end
    r.dist = rwy.dist
    r.remain = rwy.remain
    r.rwy_len = rwy.len
    r.rwy_wid = rwy.wid
    r.surf = rwy.surf
    r.rwy_hdg = rwy.hdg
    r.xw = r.wspd_kt * math.sin(math.rad(wdir - rwy.hdg))   -- >0 = 左侧来风
    r.hw = r.wspd_kt * math.cos(math.rad(wdir - rwy.hdg))   -- >0 = 顶风
    -- 是否落在跑道铺筑面内（横向偏移在半宽内 + 纵向在跑道长度内）
    r.on_rwy = (math.abs(r.off) <= (rwy.wid or 0) * 0.5 + 2.0)
      and (rwy.dist >= -2.0) and (rwy.dist <= (rwy.len or 0) + 2.0)
  else
    r.xw = nil
    r.hw = nil
    r.on_rwy = nil
  end

  compute_score(r)
  return r
end

-- ============================= 落地事件 =====================================
local write_report          -- 前置声明：on_touchdown 需要先把上一条落盘
local ev_block              -- 前置声明：事件块排版（主记录写完后紧跟事件）

local function on_touchdown(phase)
  if R and R.visible and not R.cancelled and not R.saved then
    write_report(R)         -- 上一次弹窗还没走完倒计时就又落地：先落盘，不丢记录
  end
  R = build_report(t_now, phase or "LANDING")
  cooldown = t_now + 3.0
  takeoff_mode = false
  log(string.format("touchdown vs=%.0f fpm g=%.2f score=%.1f phase=%s",
    R.vs_fpm, R.g_peak, R.score, R.phase))
end

local function reset_session()
  cnt = 0
  sh = 0
  air_since = nil
  air_peak = 0
  air_base = nil
  on_prev = false
  R = nil
  cooldown = 0
  wheel_off_since = nil
  wheel_peak = 0
  air_phys = false
end

-- ============================= 日志写入 =====================================
local function open_out(name, mode)
  local f = io.open("Output/" .. name, mode)
  if f then return f end
  f = io.open(SCRIPT_DIRECTORY .. name, mode)
  return f
end

local function surf_name(code)
  code = tostring(code or "")
  local map = {
    ["1"] = "ASPH", ["2"] = "CONC", ["3"] = "TURF", ["4"] = "DIRT",
    ["5"] = "GRVL", ["12"] = "LAKE", ["13"] = "WATER", ["14"] = "SNOW",
  }
  return map[code] or ("SURF " .. code)
end

local function side_text(v)
  if not v then return "-" end
  if math.abs(v) < 0.05 then v = 0 end
  if v >= 0 then return string.format("%.1fm L", v) end
  return string.format("%.1fm R", -v)
end

local function num(v, dec)
  if v == nil then return "" end
  return string.format("%." .. dec .. "f", v)
end

local function on_rwy_text(v)
  if v == nil then return "UNKNOWN" end
  return v and "YES" or "NO"
end

local function side_enum(v)
  if v == nil then return "" end
  if math.abs(v) < 0.5 then return "CENTER" end
  return (v > 0) and "LEFT" or "RIGHT"
end

local CSV_HEAD = "timestamp_iso,sim_local_time,sim_zulu_time,airport_icao,runway_id," ..
  "runway_heading_deg,runway_length_m,runway_width_m,runway_surface,on_runway," ..
  "offset_m,offset_side,touchdown_zone_m,remaining_m,nearest_airport," ..
  "nearest_airport_dist_km,sink_rate_fpm," ..
  "sink_rate_50ft_fpm,sink_rate_max_10s_fpm,g_touchdown,g_peak,pitch_deg,roll_deg," ..
  "pitch_rate_dps,heading_deg,gs_kt,ias_kt,tas_kt,wind_dir_deg,wind_speed_kt," ..
  "crosswind_kt,headwind_kt,lat_deg,lon_deg,elevation_ft,weight_t,fuel_t," ..
  "wx_visibility_sm,wx_ceiling_ft,wx_cloud_cover_pct,wx_rain_pct,wx_turbulence," ..
  "wx_qnh_hpa,wx_oat_c," ..
  "bounce_count,bounce_max_vs_fpm,bounce_max_g,gear_rebound_count,strike_count,strike_types," ..
  "contact_phase,aircraft_class,nosegear_delay_s,sample_hz,sample_interval_ms," ..
  "score,grade,aircraft_icao,aircraft_tail,plugin_version\n"

-- 表头不一致（旧版文件）时先归档，避免新旧列混进同一张表
local function csv_ready()
  local f = open_out("LandingReport.csv", "r")
  if f then
    local first = f:read("*l") or ""
    f:close()
    if first == (CSV_HEAD:gsub("\n", "")) then return end
    os.rename("Output/LandingReport.csv",
      "Output/LandingReport_legacy_" .. os.date("%Y%m%d_%H%M%S") .. ".csv")
  end
  local w = open_out("LandingReport.csv", "w")
  if w then
    w:write(CSV_HEAD)
    w:close()
  end
end

write_report = function(r)
  if r.demo then return end
  r.saved = true

  local surface = r.surf and surf_name(r.surf) or ""
  local onrwy = on_rwy_text(r.on_rwy)
  local side = side_enum(r.off)
  local hz = (r.dt_mean and r.dt_mean > 0) and num(1 / r.dt_mean, 0) or ""
  local bounce = tostring(r.bounce or 0)
  local elev_ft = num(r.elev and r.elev * 3.28084, 0)
  local ns = (r.strikes and #r.strikes) or 0
  local stypes = ""
  if r.strikes then
    local t = {}
    for i = 1, #r.strikes do t[#t + 1] = r.strikes[i].type end
    if #t > 0 then stypes = table.concat(t, "|") end
  end

  -- ---------- TXT：严格 key=value 英文块，一行一个字段 ----------
  local lines = {
    "# ==== LandingReport v" .. LR_VERSION .. " record begin ====",
    "timestamp_iso=" .. (r.iso or ""),
    "sim_local_time=" .. (r.sim_local or ""),
    "sim_zulu_time=" .. (r.sim_zulu or ""),
    "airport_icao=" .. (r.icao or ""),
    "runway_id=" .. (r.rwy_name or ""),
    "runway_heading_deg=" .. num(r.rwy_hdg, 0),
    "runway_length_m=" .. num(r.rwy_len, 0),
    "runway_width_m=" .. num(r.rwy_wid, 0),
    "runway_surface=" .. surface,
    "on_runway=" .. onrwy,
    "offset_m=" .. num(r.off, 1),
    "offset_side=" .. side,
    "touchdown_zone_m=" .. num(r.dist, 0),
    "remaining_m=" .. num(r.remain, 0),
    "nearest_airport=" .. (r.near_icao or ""),
    "nearest_airport_dist_km=" .. num(r.near_km, 2),
    "sink_rate_fpm=" .. num(r.vs_fpm, 0),
    "sink_rate_50ft_fpm=" .. num(r.vs_50, 0),
    "sink_rate_max_10s_fpm=" .. num(r.vs_max, 0),
    "g_touchdown=" .. num(r.g_td, 2),
    "g_peak=" .. num(r.g_peak, 2),
    "pitch_deg=" .. num(r.pitch, 1),
    "roll_deg=" .. num(r.roll, 1),
    "pitch_rate_dps=" .. num(r.prate, 1),
    "heading_deg=" .. num(r.hdg, 0),
    "gs_kt=" .. num(r.gs_kt, 0),
    "ias_kt=" .. num(r.ias_kt, 0),
    "tas_kt=" .. num(r.tas_kt, 0),
    "wind_dir_deg=" .. num(r.wdir, 0),
    "wind_speed_kt=" .. num(r.wspd_kt, 0),
    "crosswind_kt=" .. num(r.xw, 1),
    "headwind_kt=" .. num(r.hw, 1),
    "wx_visibility_sm=" .. num(r.wx and r.wx.vis_sm, 1),
    "wx_ceiling_ft=" .. num(r.wx and r.wx.ceil_ft, 0),
    "wx_cloud_cover_pct=" .. num(r.wx and r.wx.cover_pct, 0),
    "wx_rain_pct=" .. num(r.wx and r.wx.rain_pct, 0),
    "wx_turbulence=" .. num(r.wx and r.wx.turb, 1),
    "wx_qnh_hpa=" .. num(r.wx and r.wx.qnh_hpa, 0),
    "wx_oat_c=" .. num(r.wx and r.wx.oat_c, 1),
    "lat_deg=" .. num(r.lat, 6),
    "lon_deg=" .. num(r.lon, 6),
    "elevation_ft=" .. elev_ft,
    "weight_t=" .. num(r.weight_t, 2),
    "fuel_t=" .. num(r.fuel_t, 2),
    "bounce_count=" .. bounce,
    "bounce_max_vs_fpm=" .. num(r.bounce_max_vs, 0),
    "bounce_max_g=" .. num(r.bounce_max_g, 2),
    "gear_rebound_count=" .. tostring(r.gear_rebound or 0),
    "strike_count=" .. tostring(ns),
    "strike_types=" .. stypes,
    "contact_phase=" .. (r.phase or "LANDING"),
    "aircraft_class=" .. (r.acf_class or ""),
    "nosegear_delay_s=" .. num(r.nose_delay, 1),
    "sample_hz=" .. hz,
    "sample_interval_ms=" .. num((r.dt_mean or 0) * 1000, 1),
    "score=" .. num(r.score, 1),
    "score_pen_sink=" .. num(r.pen and r.pen.sink, 1),
    "score_pen_g=" .. num(r.pen and r.pen.g, 1),
    "score_pen_offset=" .. num(r.pen and r.pen.off, 1),
    "score_pen_tdz=" .. num(r.pen and r.pen.tdz, 1),
    "score_pen_pitch=" .. num(r.pen and r.pen.pitch, 1),
    "score_pen_roll=" .. num(r.pen and r.pen.roll, 1),
    "score_pen_bounce=" .. num(r.pen and r.pen.bounce, 1),
    "score_pen_strike=" .. num(r.pen and r.pen.strike, 1),
    "score_pen_rwy=" .. num(r.pen and r.pen.rwy, 1),
    "score_pen_total=" .. num(r.pen_total, 1),
    "grade=" .. (r.grade or ""),
    "aircraft_icao=" .. (r.acf or ""),
    "aircraft_tail=" .. (r.tail or ""),
    "plugin_version=" .. LR_VERSION,
    "# ==== record end ====",
  }

  if cfg.save_txt then
    local f = open_out("LandingReport.txt", "a")
    if f then
      f:write(table.concat(lines, "\n") .. "\n\n")
      -- 主记录之后紧跟本次着陆的事件块（弹跳/擦碰），保证阅读顺序
      local pend = r.pending_events
      if pend then
        for i = 1, #pend do
          f:write(table.concat(pend[i], "\n") .. "\n\n")
        end
      end
      f:close()
    else
      log("LandingReport: cannot write LandingReport.txt")
    end
  end

  -- ---------- CSV：固定列序、无内嵌逗号、缺失值为空 ----------
  if cfg.save_csv then
    csv_ready()
    local csv = table.concat({
      r.iso or "", r.sim_local or "", r.sim_zulu or "",
      r.icao or "", r.rwy_name or "",
      num(r.rwy_hdg, 0), num(r.rwy_len, 0), num(r.rwy_wid, 0), surface,
      onrwy, num(r.off, 1), side, num(r.dist, 0), num(r.remain, 0),
      r.near_icao or "", num(r.near_km, 2),
      num(r.vs_fpm, 0), num(r.vs_50, 0), num(r.vs_max, 0),
      num(r.g_td, 2), num(r.g_peak, 2),
      num(r.pitch, 1), num(r.roll, 1), num(r.prate, 1), num(r.hdg, 0),
      num(r.gs_kt, 0), num(r.ias_kt, 0), num(r.tas_kt, 0),
      num(r.wdir, 0), num(r.wspd_kt, 0), num(r.xw, 1), num(r.hw, 1),
      num(r.lat, 6), num(r.lon, 6), elev_ft,
      num(r.weight_t, 2), num(r.fuel_t, 2),
      num(r.wx and r.wx.vis_sm, 1), num(r.wx and r.wx.ceil_ft, 0),
      num(r.wx and r.wx.cover_pct, 0), num(r.wx and r.wx.rain_pct, 0),
      num(r.wx and r.wx.turb, 1), num(r.wx and r.wx.qnh_hpa, 0),
      num(r.wx and r.wx.oat_c, 1),
      bounce,
      num(r.bounce_max_vs, 0), num(r.bounce_max_g, 2), tostring(r.gear_rebound or 0),
      tostring(ns), stypes,
      r.phase or "LANDING", r.acf_class or "",
      num(r.nose_delay, 1),
      hz, num((r.dt_mean or 0) * 1000, 1),
      tostring(r.score or ""), r.grade or "", r.acf or "", r.tail or "", LR_VERSION,
    }, ",") .. "\n"
    local f = open_out("LandingReport.csv", "a")
    if f then
      f:write(csv)
      f:close()
    else
      log("LandingReport: cannot write LandingReport.csv")
    end
  end
end

-- ============================= 事件日志（弹跳/擦尾等）=========================
local EV_HEAD = "timestamp_iso,landing_timestamp_iso,event_type,event_index,phase," ..
  "t_from_touchdown_s,vs_fpm,g,offset_m,touchdown_zone_m,agl_peak_m,agl_rise_m,air_time_s," ..
  "gs_kt,pitch_deg,roll_deg,lat_deg,lon_deg,contact_force_n,contact_speed_ms," ..
  "contact_x_m,contact_y_m,contact_z_m\n"

local function events_ready()
  local f = open_out("LandingReport_events.csv", "r")
  if f then
    local first = f:read("*l") or ""
    f:close()
    if first == (EV_HEAD:gsub("\n", "")) then return end
    os.rename("Output/LandingReport_events.csv",
      "Output/LandingReport_events_legacy_" .. os.date("%Y%m%d_%H%M%S") .. ".csv")
  end
  local w = open_out("LandingReport_events.csv", "w")
  if w then
    w:write(EV_HEAD)
    w:close()
  end
end

ev_block = function(ev)
  return {
    "# ==== Event v" .. LR_VERSION .. " begin ====",
    "timestamp_iso=" .. (ev.iso or ""),
    "landing_timestamp_iso=" .. (ev.parent_iso or ""),
    "event_type=" .. (ev.type or ""),
    "event_index=" .. tostring(ev.index or ""),
    "phase=" .. (ev.phase or ""),
    "t_from_touchdown_s=" .. num(ev.t_since, 2),
    "vs_fpm=" .. num(ev.vs, 0),
    "g=" .. num(ev.g, 2),
    "offset_m=" .. num(ev.off, 1),
    "touchdown_zone_m=" .. num(ev.tdz, 0),
    "agl_peak_m=" .. num(ev.agl_peak, 1),
    "agl_rise_m=" .. num(ev.agl_rise, 2),
    "air_time_s=" .. num(ev.air_time, 2),
    "gs_kt=" .. num(ev.gs, 0),
    "pitch_deg=" .. num(ev.pitch, 1),
    "roll_deg=" .. num(ev.roll, 1),
    "lat_deg=" .. num(ev.lat, 6),
    "lon_deg=" .. num(ev.lon, 6),
    "contact_force_n=" .. num(ev.force, 0),
    "contact_speed_ms=" .. num(ev.speed, 2),
    "contact_x_m=" .. num(ev.x, 2),
    "contact_y_m=" .. num(ev.y, 2),
    "contact_z_m=" .. num(ev.z, 2),
    "# ==== event end ====",
  }
end

local function write_event(ev)
  if not ev then return end

  local lines = ev_block(ev)
  local p = ev.parent

  -- 事件先缓存到父报告里：这样 TXT 里一定是"主记录块 → 事件块"的顺序，
  -- 而不是事件先写、主记录 40 s 后才补在下面。
  if p and not p.saved and not p.cancelled then
    p.pending_events = p.pending_events or {}
    p.pending_events[#p.pending_events + 1] = lines
  elseif cfg.save_txt then
    local f = open_out("LandingReport.txt", "a")
    if f then
      f:write(table.concat(lines, "\n") .. "\n\n")
      f:close()
    end
  end

  if cfg.save_csv then
    events_ready()
    local csv = table.concat({
      ev.iso or "", ev.parent_iso or "", ev.type or "", tostring(ev.index or ""),
      ev.phase or "", num(ev.t_since, 2), num(ev.vs, 0), num(ev.g, 2),
      num(ev.off, 1), num(ev.tdz, 0), num(ev.agl_peak, 1), num(ev.agl_rise, 2), num(ev.air_time, 2),
      num(ev.gs, 0), num(ev.pitch, 1), num(ev.roll, 1),
      num(ev.lat, 6), num(ev.lon, 6),
      num(ev.force, 0), num(ev.speed, 2),
      num(ev.x, 2), num(ev.y, 2), num(ev.z, 2),
    }, ",") .. "\n"
    local f = open_out("LandingReport_events.csv", "a")
    if f then
      f:write(csv)
      f:close()
    end
  end
end

-- 说明：v1.4 起不再做"起飞阶段"判定。只要离过地再接地就出报告，
-- 不用油门/刹车/自动刹车位/加速这些构型条件（它们在慢车落地、带油门落地、
-- C172 这类慢速接地、以及起飞后长时间大油门巡航时都会误杀正常落地）。
-- 唯一的护栏是 cfg.touch_min_airtime：离地不足 0.4 s 的轮子抖动不算落地。

-- ============================= 弹跳登记 =====================================
local function sink_from_agl(t0)
  local vy = win_avg(blvy, t0 - 0.08, t0, true)
  if vy and math.abs(vy) >= 0.12 then return vy * vy_up_sign * 196.85 end
  local s = win_fit(bagl, t0 - 0.35, t0 - 0.02, true)
  return (s and s * 196.85) or 0
end

local function register_bounce(parent, t_hit, air_time, agl_peak, rise, vs_in)
  local i_now = idx_back(0)
  local i_air = idx_back(1)
  local vs = vs_in or sink_from_agl(t_hit)
  local g = math.max(bgm[i_air] or 0, bgm[i_now] or 0)
  local lat, lon = blat[i_now], blon[i_now]
  local hdg = bhdg[i_air]
  local pit = win_avg(bpit, t_hit - 0.12, t_hit, true) or dr_pit
  local rol = win_avg(brol, t_hit - 0.12, t_hit, true) or dr_rol
  local rwy = nearest_runway(lat, lon, hdg)

  local rec = {
    t_hit = t_hit, t_since = t_hit - parent.t_td,
    vs = vs, g = g, pitch = pit, roll = rol,
    air_time = air_time, agl_peak = agl_peak, agl_rise = rise,
    gs = dr_gs * 1.943844, lat = lat, lon = lon,
    off = rwy and rwy.off or nil,
    tdz = rwy and rwy.dist or nil,
    phase = parent.phase, iso = iso_now(), parent_iso = parent.iso,
    index = #parent.bounces + 1, type = "BOUNCE",
    parent = parent,
  }
  parent.bounces[#parent.bounces + 1] = rec
  parent.bounce = #parent.bounces
  parent.bounce_max_vs = math.min(parent.bounce_max_vs or 0, vs)
  parent.bounce_max_g = math.max(parent.bounce_max_g or 0, g)
  parent.agl_after_peak = 0
  compute_score(parent)
  write_event(rec)
  log(string.format("bounce #%d vs=%.0f fpm g=%.2f rise=%.2fm air=%.2fs t=%.1fs",
    parent.bounce, vs, g, rise or 0, air_time, rec.t_since))
end

-- ============================= 单轮回弹（不是弹跳）==========================
-- 整个飞机没离地（还有轮子压着），只是某一侧主起落架被抬起又落回：
-- 这不是弹跳，也不该按"整机砸地"扣过载分，但要留一条事件，方便复盘。
local function register_gear_rebound(parent, t_hit, gear_i, t_off)
  parent.gear_rebound = (parent.gear_rebound or 0) + 1
  local i_now = idx_back(0)
  local g = math.max(bgm[i_now] or 0, bg[i_now] or 0)
  local rec = {
    t_hit = t_hit, t_since = t_hit - parent.t_td,
    vs = sink_from_agl(t_hit), g = g,
    -- 这一刻飞机已经在地面（bon=1），所以不能用 only_air 过滤，否则取不到姿态
    pitch = win_avg(bpit, t_hit - 0.12, t_hit, false),
    roll = win_avg(brol, t_hit - 0.12, t_hit, false),
    air_time = t_hit - (t_off or t_hit), agl_peak = nil, agl_rise = nil,
    gs = dr_gs * 1.943844, lat = blat[i_now], lon = blon[i_now],
    off = parent.off, tdz = parent.dist,
    phase = parent.phase, iso = iso_now(), parent_iso = parent.iso,
    index = parent.gear_rebound, type = "GEAR_REBOUND",
    x = (gear_xn and gear_xn[gear_i]) or nil,
    parent = parent,
  }
  write_event(rec)
  log(string.format("gear rebound #%d g=%.2f t=+%.2fs gear=%d unloaded=%.2fs",
    parent.gear_rebound, g, rec.t_since, gear_i, rec.air_time))
end

local function scan_gear_rebound(t_now)
  if not R or R.saved or R.cancelled then return end
  if t_now < R.t_td + 0.20 or t_now > R.t_td + cfg.bounce_window then return end
  for k = 0, 9 do
    local f = gear_ratio[k] or 0
    if f > 0.12 then
      if gear_seen[k] and not gear_loaded[k] then
        local off = gear_off_t[k]
        if off and (t_now - off) >= 0.10 then
          register_gear_rebound(R, t_now, k, off)
        end
      end
      gear_loaded[k] = true
      gear_seen[k] = true
      gear_off_t[k] = nil
    elseif f < 0.04 then
      if gear_loaded[k] then
        gear_loaded[k] = false
        gear_off_t[k] = t_now
      elseif gear_seen[k] and not gear_off_t[k] then
        gear_off_t[k] = t_now
      end
    end
  end
end

-- ============================= 结构擦碰（擦尾/翼尖/异物）====================
local mis_prev = {}
local mis_ready = false
local strike_cd = 0

local function scan_strikes()
  if not mis_active then return end
  local hit_i, hit_f, hit_s = nil, 0, 0
  for i = 0, 9 do
    local act = mis_active[i] or 0
    if act ~= 0 and (mis_prev[i] or 0) == 0 then
      local f = (mis_force and mis_force[i]) or 0
      local sp = (mis_speed and mis_speed[i]) or 0
      local wat = (mis_water and mis_water[i]) or 0
      if (not hit_i) and f > 100 and math.abs(sp) > 0.8 and wat == 0 then
        hit_i, hit_f, hit_s = i, f, math.abs(sp)
      end
    end
    mis_prev[i] = act
  end
  if not mis_ready then                    -- 第一帧只记录初始状态，不产生事件
    mis_ready = true
    return
  end
  if not hit_i then return end
  if (dr_gs or 0) * 1.943844 < 5 then return end
  if t_now < strike_cd then return end

  local cx = (mis_x and mis_x[hit_i]) or 0
  local cy = (mis_y and mis_y[hit_i]) or 0
  local cz = (mis_z and mis_z[hit_i]) or 0
  local pit = dr_pit or 0
  local rol = dr_rol or 0

  -- 分类前先用几何过滤：贴着起落架位置的 misc 点属于正常接地噪声
  gear_init()
  local ax = math.abs(cx)
  local any_gear = false
  for i = 0, 9 do
    if (gear_ong and (gear_ong[i] or 0) ~= 0) then any_gear = true break end
  end

  local etype
  if ax <= 1.6 and pit > 6.5 then
    etype = "TAIL_STRIKE"                       -- 机尾中线附近且抬头大
  elseif ax > gear_xlim + 1.6 then
    if math.abs(rol) >= 2.0 then etype = "WINGTIP_STRIKE"
    elseif not any_gear then etype = "STRUCTURAL_CONTACT" end
  end
  if not etype then return end                  -- 起落架/腹部附近的接触：忽略
  strike_cd = t_now + 2.0

  local parent = R
  local ev = {
    type = etype, iso = iso_now(),
    parent_iso = (parent and parent.iso) or "",
    phase = (parent and parent.phase) or "NO_REPORT",
    t_since = parent and (t_now - parent.t_td) or nil,
    vs = sink_from_agl(t_now),
    g = dr_gf, pitch = pit, roll = dr_rol,
    agl_peak = air_peak, air_time = air_since and (t_now - air_since) or nil,
    gs = (dr_gs or 0) * 1.943844,
    lat = dr_lat, lon = dr_lon,
    off = parent and parent.off or nil,
    tdz = parent and parent.dist or nil,
    force = hit_f, speed = hit_s, x = cx, y = cy, z = cz,
    index = parent and (#parent.strikes + 1) or 1,
    parent = parent,
  }
  if parent then
    parent.strikes[#parent.strikes + 1] = ev
    compute_score(parent)
  end
  write_event(ev)
  log(string.format("strike %s force=%.0fN pitch=%.1f phase=%s", etype, hit_f, pit, ev.phase))
end

-- ============================= 收尾 =========================================
local function finalize_report()
  if R and not R.cancelled and not R.saved then write_report(R) end
  R = nil
end

-- ============================= 主循环 =======================================
function lr_main_loop()
  local paused = (dr_pause ~= 0) or (dr_replay ~= 0)
  if paused then
    clock_tick(true)          -- 冻结时钟：弹窗计时暂停
    return
  end

  clock_tick(false)

  if not RW and dr_agl > 150 then load_index() end

  local lat, lon, el = dr_lat, dr_lon, dr_el
  -- 瞬移/加载检测：位置或高度跳变就清空本次会话
  if last_lat and (math.abs(lat - last_lat) > 0.02 or math.abs(lon - last_lon) > 0.02
      or math.abs(el - last_el) > 1500) then
    reset_session()
  end
  last_lat, last_lon, last_el = lat, lon, el

  -- 采样
  sh = sh + 1
  if sh > NBUF then sh = 1 end
  if cnt < NBUF then cnt = cnt + 1 end
  local i = sh
  -- 过载：原始 gforce_normal 走 3 点中值。真实飞机记录的是加速度计峰值，
  -- 只滤掉单帧毛刺，不能把整个冲击都滤平（EMA 0.09 s 会把 3~5 帧的冲击削掉 6~7 成）。
  g_win[1], g_win[2], g_win[3] = g_win[2], g_win[3], dr_gf
  g_filt = median3(g_win, g_sort)
  agl_win[1], agl_win[2], agl_win[3] = agl_win[2], agl_win[3], dr_agl
  agl_filt = median3(agl_win, agl_sort)
  bt[i]   = t_now
  bagl[i] = dr_agl
  bvs[i]  = dr_vs
  blvy[i] = dr_lvy
  bg[i]   = dr_gf
  bgm[i]  = g_filt
  bpit[i] = dr_pit
  brol[i] = dr_rol
  bpr[i]  = dr_prad
  bhdg[i] = dr_hdg
  bgs[i]  = dr_gs
  bias[i] = dr_ias
  blat[i] = lat
  blon[i] = lon
  bel[i]  = el
  bon[i]  = (dr_ong ~= 0) and 1 or 0

  local ong = bon[i] == 1
  local wheel_off = nil
  local gear_ok = false

  -- 物理离地判据：把每个机轮的法向载荷加起来，除以当前全重。
  -- 压在地上时接近 1.0；真离地时掉到 0。起落架压缩/回弹只是载荷变化，不会归零，
  -- 所以这一条能直接把"减震支柱伸缩"和"弹跳"分开，不依赖任何 AGL 算法。
  if gear_vfrc then
    local w_need = (dr_wt or 0) * 9.80665            -- kg -> N
    if w_need > 500 then                             -- 重量还没加载好就不用
      local wsum = 0
      for k = 0, 9 do
        local f = gear_vfrc[k] or 0
        gear_ratio[k] = f / w_need
        wsum = wsum + f
      end
      wheel_ratio = wsum / w_need
      if wheel_ratio > wheel_peak then wheel_peak = wheel_ratio end
      if wheel_peak >= 0.5 then                      -- 见过"轮子确实撑着飞机"，才信这套数据
        wheel_off = wheel_ratio < cfg.wheel_load_off
        gear_ok = true
      end
    end
  end

  if wheel_off ~= nil then
    if wheel_off then
      if not wheel_off_since then wheel_off_since = t_now end
      if t_now - wheel_off_since >= cfg.wheel_off_min then ong = false end
    else
      wheel_off_since = nil
      ong = true         -- 机轮上有载荷 = 还在地面：on_ground 标志掉一下不算离地
    end
  end

  -- local_vy 符号校准：各版本对 local 坐标 y 轴描述不一致，用 AGL 回归斜率现场判定，
  -- 只要飞机真的在升降（|斜率| > 0.15 m/s）就更新约定，落地前一定已经收敛。
  if cnt > 32 then
    local s_cal = win_fit(bagl, t_now - 0.5, t_now, true)
    if s_cal and math.abs(s_cal) > 0.15 and math.abs(dr_lvy) > 0.1 then
      vy_up_sign = (s_cal * dr_lvy >= 0) and 1 or -1
    end
  end

  -- 离地期间记录空中时长与最大 AGL，用来区分弹跳 / 复飞 / 真正的新一次落地。
  -- y_agl 是机身参考点的离地高：738 正常滑跑时就约 0.6 m，绝不能用绝对 AGL 当"抬高"。
  -- 所以离地瞬间把当时的 AGL 记成基准（air_base），抬升量一律相对这个基准算。
  if not ong then
    if air_since == nil then
      air_since = t_now
      air_peak = agl_filt
      air_base = (R and R.agl_td) or agl_filt
      air_phys = (wheel_off == true)      -- 机轮载荷归零过：这次离地是物理确认的
    end
    if agl_filt > air_peak then air_peak = agl_filt end
  end

  -- 接地后的正常滚动姿态基准：只在地面帧上慢跟踪（约 1 s 时间常数），
  -- 这样起落架压缩/回弹引起的姿态高度变化会被吸收掉，只有真正离开地面才会拉开差。
  if R and R.agl_td and ong and t_now <= R.t_td + cfg.bounce_window then
    R.agl_td = R.agl_td + 0.02 * (agl_filt - R.agl_td)
  end

  -- 单侧主起落架被抬起又落回（整体没离地）：记 GEAR_REBOUND 事件，不算弹跳、不扣过载分
  if gear_ok and ong then scan_gear_rebound(t_now) end

  -- 接地判定：离地后再次接地就出报告（不再判断起飞/油门/刹车构型）
  if ong and (not on_prev) and air_since then
    local air_time = t_now - air_since
    local agl_peak = air_peak or 0
    local t_hit = (bt[idx_back(1)] + bt[i]) * 0.5

    if R and (t_hit - R.t_td) <= cfg.bounce_window
        and air_time <= cfg.bounce_airtime and agl_peak <= cfg.bounce_agl then
      -- 同一次着陆内的再次接地：先用"抬升量 + 下降率"判断是真弹跳还是起落架回弹
      local rise = air_peak - (air_base or air_peak)
      local vs_hit = sink_from_agl(t_hit)
      local hit_down = (vs_hit <= -cfg.bounce_vs) or (rise >= 0.45)
      -- 有载荷证据时以物理为准：机轮真的卸载过 ≥0.30 s 就是弹跳（轮子确实离过地）；
      -- 没这套数据（或机模不提供）才退回"抬升 + 下降率"这套算法判据。
      if air_time >= cfg.bounce_airmin
          and ((air_phys) or (rise >= cfg.bounce_rise and hit_down)) then
        register_bounce(R, t_hit, air_time, agl_peak, rise, vs_hit)
      else
        -- 不是弹跳，但要留证据：下一轮可以直接从 FlyWithLua_Debug.txt 里核对
        log(string.format("bounce? ignored rise=%.2fm air=%.2fs vs=%.0f fpm load=%.2f base=%.2f peak=%.2f",
          rise, air_time, vs_hit, wheel_ratio or -1, air_base or -1, air_peak))
      end                       -- 更短/更低的只是起落架减震伸缩，不算弹跳
      cooldown = t_now + 1.0
    elseif air_time >= cfg.touch_min_airtime and t_now > cooldown then
      -- 只要真的离过地（≥0.4 s）又接地，就弹报告；滑行中轮子的抖动不算
      on_touchdown("LANDING")
      cooldown = t_now + 3.0
    end
  end

  -- 非起落架接触点（擦尾 / 翼尖 / 结构）：逐帧扫描上升沿
  scan_strikes()

  -- 接地后跟踪：峰值 G、前轮接地时刻、补跑道匹配
  if R then
    if t_now <= R.t_td + 1.2 and g_filt and g_filt > R.g_peak then
      R.g_peak = g_filt
    end
    -- 评分只认接地冲击（前 0.5 s）：0.5 s 之后单侧主轮抬起再落回是另一回事
    if t_now <= R.t_td + cfg.g_score_window and g_filt and g_filt > (R.g_imp or 0) then
      R.g_imp = g_filt
    end
    -- 峰值 G 跟踪结束后重算评分：初次打分时只看到接地前两帧，会系统性少扣过载分
    if (not R.scored_final) and t_now >= R.t_td + 1.2 then
      R.scored_final = true
      compute_score(R)
    end
    if (not R.nose_delay) and (t_now - R.t_td) <= 8.0 then
      gear_init()
      local nose_on = gear_ref and gear_ong and ((gear_ong[gear_ref] or 0) ~= 0)
      if (not nose_on) and dr_onga ~= 0 then nose_on = true end  -- 兜底用 onground_all
      if nose_on then R.nose_delay = t_now - R.t_td end
    end
    if not R.off and RW and R.lat and (t_now - R.t_td) <= 2.0 then
      -- 索引后加载完成的话补一次跑道匹配
      local rwy, n_icao, n_km = nearest_runway(R.lat, R.lon, R.hdg)
      R.near_icao, R.near_km = n_icao, n_km
      if rwy then
        R.rwy = rwy
        R.icao, R.rwy_name = rwy.icao, rwy.rwy
        R.off, R.dist, R.remain = rwy.off, rwy.dist, rwy.remain
        R.rwy_len, R.rwy_wid, R.surf = rwy.len, rwy.wid, rwy.surf
        R.rwy_hdg = rwy.hdg
        R.on_rwy = (math.abs(rwy.off) <= (rwy.wid or 0) * 0.5 + 2.0)
          and (R.dist >= -2.0) and (R.dist <= (rwy.len or 0) + 2.0)
        R.xw = R.wspd_kt * math.sin(math.rad(R.wdir - rwy.hdg))
        R.hw = R.wspd_kt * math.cos(math.rad(R.wdir - rwy.hdg))
        compute_score(R)
      end
    end
    if R.visible and not R.kept and t_now >= R.show_until then
      finalize_report()
    end
  end

  if ong then
    air_since = nil
    air_peak = 0
    air_base = nil
    air_phys = false
  end
  on_prev = ong
end

-- ============================= 弹窗绘制 =====================================
local BTN = {
  close  = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
  keep   = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
  cancel = { x1 = 0, y1 = 0, x2 = 0, y2 = 0 },
}

-- ============================= 文字绘制 =====================================
local function txt(x, y, str, size)
  if size == 18 then
    draw_string_Helvetica_18(x, y, str)
  elseif size == 12 then
    draw_string_Helvetica_12(x, y, str)
  else
    draw_string_Helvetica_10(x, y, str)
  end
end

-- 伪粗体：FlyWithLua 只有 Helvetica 10/12/18 三档、没有粗体，
-- 所以把同一串错开 0.6 px 再画一遍，视觉上等于加粗一个像素。
local BOLD_DX = 0.6
local function txtb(x, y, str, size)
  txt(x, y, str, size)
  txt(x + BOLD_DX, y, str, size)
end

local function twidth(str, size)
  local font = (size == 18) and "Helvetica_18" or (size == 12) and "Helvetica_12" or "Helvetica_10"
  return measure_string(str or "", font)
end

local function right_text(xr, y, str, size, bold)
  local x = xr - twidth(str, size)
  if bold then txtb(x, y, str, size) else txt(x, y, str, size) end
end

local function side_en(v)
  if not v or math.abs(v) < 0.5 then return "" end
  return (v > 0) and "L" or "R"
end

function lr_draw()
  if not R or not R.visible then return end
  if XPLMSetGraphicsState then XPLMSetGraphicsState(0, 0, 0, 1, 1, 0, 0) end

  local s = math.min(1.5, math.max(0.8, SCREEN_HIGHT / 1080))
  local W, H = cfg.panel_w * s, cfg.panel_h * s
  local mx, my = cfg.margin * s, cfg.margin * s
  local x0 = mx + math.max(0, SCREEN_WIDTH - W - mx * 2) * cfg.anchor_x
  local y0 = my + math.max(0, SCREEN_HIGHT - H - my * 2) * cfg.anchor_y
  local yT = y0 + H
  local pad = 18 * s
  local function py(v) return yT - v * s end
  local function TT(x, v, str, size) txt(x, py(v), str, size) end
  local function TB(x, v, str, size) txtb(x, py(v), str, size) end

  -- 背景 / 边框 / 评价色条
  graphics.set_color(0.02, 0.03, 0.05, cfg.bg_alpha)
  graphics.draw_rectangle(x0, y0, x0 + W, yT)
  graphics.set_color(1, 1, 1, 0.20)
  graphics.set_width(1)
  graphics.draw_line(x0, y0, x0 + W, y0)
  graphics.draw_line(x0, yT, x0 + W, yT)
  graphics.draw_line(x0, y0, x0, yT)
  graphics.draw_line(x0 + W, y0, x0 + W, yT)
  graphics.set_color(R.gr, R.gg, R.gb, 1)
  graphics.draw_rectangle(x0, y0 + 4 * s, x0 + 7 * s, yT - 4 * s)

  -- 标题行（粗体）
  graphics.set_color(0.85, 0.88, 0.92, 1)
  TB(x0 + pad, 24, "LANDING REPORT", 12)

  local csz = 15 * s
  local cxx, cyy = x0 + W - pad - csz, py(28)
  BTN.close.x1, BTN.close.y1 = cxx - 4 * s, cyy - 4 * s
  BTN.close.x2, BTN.close.y2 = cxx + csz + 4 * s, cyy + csz + 4 * s
  graphics.set_color(1, 1, 1, 0.12)
  graphics.draw_rectangle(cxx, cyy, cxx + csz, cyy + csz)
  graphics.set_color(0.78, 0.82, 0.88, 0.90)
  graphics.draw_line(cxx + 4 * s, cyy + 4 * s, cxx + csz - 4 * s, cyy + csz - 4 * s)
  graphics.draw_line(cxx + 4 * s, cyy + csz - 4 * s, cxx + csz - 4 * s, cyy + 4 * s)

  local ttw = measure_string(R.time_str, "Helvetica_12")
  graphics.set_color(0.58, 0.62, 0.68, 1)
  TT(cxx - 10 * s - ttw, 24, R.time_str, 12)

  -- 机场 / 跑道 / 机型
  local line2 = string.format("%s   %s   RWY %s   %s  %s",
    R.icao or "----", R.rwy and (R.rwy.name or "") or "", R.rwy_name or "--",
    R.acf or "", R.tail or "")
  graphics.set_color(0.70, 0.75, 0.82, 1)
  if measure_string(line2, "Helvetica_12") > W - pad * 2 then
    line2 = string.format("%s   RWY %s   %s %s", R.icao or "----", R.rwy_name or "--",
      R.acf or "", R.tail or "")
  end
  TT(x0 + pad, 44, line2, 12)

  -- 两个关键参数：下降率 / 峰值过载
  local vs_txt = string.format("%.0f", R.vs_fpm)
  local g_txt = string.format("%.2f", R.g_peak)
  graphics.set_color(R.gr, R.gg, R.gb, 1)
  TT(x0 + pad, 84, vs_txt, 18)
  graphics.set_color(0.55, 0.60, 0.67, 1)
  TT(x0 + pad + measure_string(vs_txt, "Helvetica_18") + 6 * s, 84, "FPM", 10)
  TB(x0 + pad, 99, "SINK RATE", 10)

  graphics.set_color(1, 1, 1, 1)
  TT(x0 + 286 * s, 84, g_txt, 18)
  graphics.set_color(0.55, 0.60, 0.67, 1)
  TT(x0 + 286 * s + measure_string(g_txt, "Helvetica_18") + 6 * s, 84, "G", 10)
  TB(x0 + 286 * s, 99, "PEAK LOAD", 10)

  -- 等级 + 分数
  graphics.set_color(R.gr, R.gg, R.gb, 1)
  TB(x0 + pad, 122, R.grade or "", 12)
  local score_txt = string.format("%.1f", R.score or 0)
  local rest = "/100"
  local rw2 = measure_string(rest, "Helvetica_12")
  graphics.set_color(R.gr, R.gg, R.gb, 1)
  TT(x0 + W - pad - rw2 - 5 * s - measure_string(score_txt, "Helvetica_18"),
    122, score_txt, 18)
  graphics.set_color(0.55, 0.60, 0.67, 1)
  TT(x0 + W - pad - rw2, 122, rest, 12)

  -- 跑道内外 / 擦碰
  local tag, tgr, tgg, tgb
  if R.on_rwy == nil then
    if R.near_icao then
      tag = string.format("NO RWY DATA   %s %.1f km", R.near_icao, R.near_km or 0)
    else
      tag = "NO RWY DATA"
    end
    tgr, tgg, tgb = 0.55, 0.58, 0.64
  elseif R.on_rwy then
    tag, tgr, tgg, tgb = "ON RWY", 0.35, 0.88, 0.48
  else
    tag, tgr, tgg, tgb = "OFF RWY", 1, 0.42, 0.35
  end
  graphics.set_color(tgr, tgg, tgb, 1)
  TT(x0 + pad, 143, tag, 12)

  if R.strikes and #R.strikes > 0 then
    local st = R.strikes[1].type or "CONTACT"
    if #R.strikes > 1 then st = string.format("%s x%d", st, #R.strikes) end
    st = "STRIKE " .. st
    local stw = measure_string(st, "Helvetica_10")
    graphics.set_color(1, 0.35, 0.30, 1)
    TT(x0 + W - pad - stw, 143, st, 10)
  end

  -- 分隔线
  graphics.set_color(1, 1, 1, 0.12)
  graphics.draw_line(x0 + pad, py(154), x0 + W - pad, py(154))

  -- 明细：英文标签（伪粗体）+ 数值，两列；标签列宽对齐，数值右留白
  local col_l = {
    { "PITCH/ROLL", string.format("%.1f° / %.1f°", R.pitch or 0, R.roll or 0) },
    { "RATE",       string.format("%.1f°/s", R.prate or 0) },
    { "OFFSET",     R.off and string.format("%s %.1f m", side_en(R.off), math.abs(R.off)) or "--" },
    { "TDZ",        R.dist and string.format("%.0f m", R.dist) or "--" },
    { "REMAIN",     R.remain and string.format("%.0f m", R.remain) or "--" },
    { "GS/IAS",     string.format("%.0f / %.0f kt", R.gs_kt or 0, R.ias_kt or 0) },
  }
  local hw_kind, hw_v = "HW", R.hw or 0
  if hw_v < 0 then hw_kind, hw_v = "TW", -hw_v end
  local xw_txt = R.xw and string.format("%s %.0f kt   %s %.0f kt",
    side_en(R.xw), math.abs(R.xw), hw_kind, hw_v) or "--"
  local nose = R.nose_delay and string.format("+%.1f s", R.nose_delay) or "--"
  local bounce_txt
  if (R.bounce or 0) > 0 then
    bounce_txt = string.format("%d  %.0f fpm  %.2f G  NOSE %s",
      R.bounce, R.bounce_max_vs or 0, R.bounce_max_g or 0, nose)
  else
    bounce_txt = string.format("0  NOSE %s", nose)
  end
  local col_r = {
    { "TAS",     string.format("%.0f kt", R.tas_kt or 0) },
    { "WIND",    string.format("%03.0f°/%.0f kt", R.wdir or 0, R.wspd_kt or 0) },
    { "XW/HW",   xw_txt },
    { "POS",     string.format("%.5f %.5f", R.lat or 0, R.lon or 0) },
    { "ELEV",    string.format("%.0f ft", (R.elev or 0) * 3.28084) },
    { "WT/FUEL", string.format("%.2f / %.2f t", R.weight_t or 0, R.fuel_t or 0) },
    { "BOUNCE",  bounce_txt },
  }

  local yrow, dy = 172, 19
  local lw_l, lw_r = 0, 0
  for i = 1, #col_l do lw_l = math.max(lw_l, twidth(col_l[i][1], 12)) end
  for i = 1, #col_r do lw_r = math.max(lw_r, twidth(col_r[i][1], 12)) end
  lw_l, lw_r = lw_l + 12 * s, lw_r + 12 * s

  local function draw_col(x, rows, lw)
    for i = 1, #rows do
      local y = py(yrow + (i - 1) * dy)
      graphics.set_color(0.58, 0.63, 0.70, 1)
      txtb(x, y, rows[i][1], 12)
      graphics.set_color(0.90, 0.93, 0.96, 1)
      txt(x + lw, y, rows[i][2], 12)
    end
  end
  local rx = x0 + 272 * s
  draw_col(x0 + pad, col_l, lw_l)
  draw_col(rx, col_r, lw_r)

  -- 跑道示意图：刻度 + TDZ 底色 + 大白块 + 尺寸
  if cfg.show_diagram and R.rwy then
    local dx1, dx2 = x0 + pad + 10 * s, x0 + W - pad
    local dyc = py(306)
    local dh = 26 * s
    graphics.set_color(0.10, 0.11, 0.14, 0.55)
    graphics.draw_rectangle(dx1, dyc - dh * 0.5, dx2, dyc + dh * 0.5)
    graphics.set_color(1, 1, 1, 0.35)
    graphics.set_width(1)
    graphics.draw_line(dx1, dyc - dh * 0.5, dx2, dyc - dh * 0.5)
    graphics.draw_line(dx1, dyc + dh * 0.5, dx2, dyc + dh * 0.5)

    graphics.set_color(1, 1, 1, 0.42)
    local n = 14
    for k = 0, n - 1 do
      local a = dx1 + (dx2 - dx1) * k / n
      local b = a + (dx2 - dx1) / (n * 2)
      graphics.draw_line(a, dyc, b, dyc)
    end

    local lenm = R.rwy_len or 0
    -- 瞄准点标志位置：MH5001 8.2.5 / ICAO 按可用着陆距离分档
    --   <800 m → 150 m；800~1200 → 250 m；1200~2400 → 300 m；≥2400 → 400 m
    -- 3.6 km 跑道画 300 m 会让 400 m 处的真实大白块跑到落点前面，看着像"落点偏后"。
    local aim_m = 150
    if lenm >= 2400 then aim_m = 400
    elseif lenm >= 1200 then aim_m = 300
    elseif lenm >= 800 then aim_m = 250 end
    if lenm > 1 then
      local tdz_hi = (PROFILE[R.acf_class or "narrow"] or PROFILE.narrow).tdz_hi
      local tf = math.min(1.0, tdz_hi / lenm)
      graphics.set_color(1, 1, 1, 0.10)
      graphics.draw_rectangle(dx1, dyc - dh * 0.5, dx1 + (dx2 - dx1) * tf, dyc + dh * 0.5)

      local step = 500
      if lenm < 1200 then step = 100 elseif lenm < 2500 then step = 250 end
      while lenm / step > 12 do step = step * 2 end
      graphics.set_color(1, 1, 1, 0.28)
      for m = step, lenm - step * 0.25, step do
        local tx = dx1 + (dx2 - dx1) * (m / lenm)
        graphics.draw_line(tx, dyc - dh * 0.5, tx, dyc - dh * 0.5 + 4 * s)
      end

      -- 接地带标志：自入口 150 m 起每 150 m 一对，条数 3/2/1 递减，
      -- 与瞄准点相距 50 m 以内的那几对省略（MH5001 8.2.6）
      if aim_m < lenm then
        local ax = dx1 + (dx2 - dx1) * (aim_m / lenm)
        local bw = math.max(5 * s, math.min(12 * s, (dx2 - dx1) * 45 / lenm))
        graphics.set_color(1, 1, 1, 0.92)
        local pair_m, bars = 150, 3
        local last_pair = math.min(900, lenm * 0.4)
        while pair_m <= last_pair do
          if math.abs(pair_m - aim_m) > 50 then
            local bx = dx1 + (dx2 - dx1) * (pair_m / lenm)
            for _, sgn in ipairs({ 1, -1 }) do
              for k = 0, bars - 1 do
                local yy = dyc + sgn * (dh * 0.20 + k * 3.2 * s)
                graphics.draw_rectangle(bx, yy - 0.6 * s, bx + bw * 0.6, yy + 0.6 * s)
              end
            end
          end
          pair_m = pair_m + 150
          bars = math.max(1, bars - 1)
        end
        -- 大白块（瞄准点）
        for _, sgn in ipairs({ 1, -1 }) do
          local cy2 = dyc + sgn * dh * 0.30
          graphics.draw_rectangle(ax - bw * 0.5, cy2 - 1.8 * s, ax + bw * 0.5, cy2 + 1.8 * s)
        end
      end
    end

    -- 入口标记与跑道头编号（编号放条上方，避免与下方信息打架）
    graphics.set_color(1, 1, 1, 0.75)
    graphics.draw_line(dx1, dyc - dh * 0.5, dx1, dyc + dh * 0.5)
    graphics.set_color(0.72, 0.76, 0.84, 1)
    TT(dx1, 291, R.rwy and R.rwy.a or "", 10)
    local btxt = R.rwy and R.rwy.b or ""
    TT(dx2 - measure_string(btxt, "Helvetica_10"), 291, btxt, 10)

    -- 接地点
    local frac = 0
    if R.rwy_len and R.rwy_len > 1 then frac = R.dist / R.rwy_len end
    if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
    local px = dx1 + (dx2 - dx1) * frac
    local offpx = 0
    if R.off and R.rwy_wid and R.rwy_wid > 1 then
      offpx = R.off / R.rwy_wid * dh
      if offpx > dh * 0.6 then offpx = dh * 0.6 elseif offpx < -dh * 0.6 then offpx = -dh * 0.6 end
    end
    graphics.set_color(R.gr, R.gg, R.gb, 1)
    graphics.set_width(2)
    graphics.draw_line(px, dyc - dh * 0.62, px, dyc + dh * 0.62)
    graphics.draw_filled_circle(px, dyc + offpx, 4 * s)
    graphics.set_width(1)

    if lenm > 1 then
      local lbl = string.format("RWY %.0f x %.0f m", lenm, R.rwy_wid or 0)
      graphics.set_color(0.68, 0.73, 0.80, 1)
      TT(x0 + W - pad - measure_string(lbl, "Helvetica_10"), 336, lbl, 10)
      local aim_gap = (R.dist or 0) - aim_m
      local aim_lbl = string.format("AIM %.0f m   %+.0f m", aim_m, aim_gap)
      TT(x0 + pad, 336, aim_lbl, 10)
    end
  end

  -- 底部：状态 + 按钮
  local foot, fgr, fgg, fgb
  if R.cancelled then
    foot, fgr, fgg, fgb = "DISCARDED - NOT SAVED", 1, 0.45, 0.35
  elseif R.kept then
    foot, fgr, fgg, fgb = "KEPT - SAVE ON CLOSE", 0.55, 0.80, 1
  else
    foot, fgr, fgg, fgb = string.format("AUTO SAVE IN %d s",
      math.max(0, math.ceil(R.show_until - t_now))), 0.65, 0.70, 0.78
  end
  graphics.set_color(fgr, fgg, fgb, 1)
  TT(x0 + pad, 392, foot, 12)

  local bh = 24 * s
  local by1 = py(376)

  local function draw_btn(b, label, br, bgc, bb, enabled)
    graphics.set_color(0.14, 0.16, 0.20, 0.55)
    graphics.draw_rectangle(b.x1, by1, b.x2, by1 + bh)
    graphics.set_color(br, bgc, bb, enabled and 0.95 or 0.35)
    graphics.set_width(1)
    graphics.draw_line(b.x1, by1, b.x2, by1)
    graphics.draw_line(b.x1, by1 + bh, b.x2, by1 + bh)
    graphics.draw_line(b.x1, by1, b.x1, by1 + bh)
    graphics.draw_line(b.x2, by1, b.x2, by1 + bh)
    graphics.set_color(br, bgc, bb, enabled and 1 or 0.4)
    local lw = measure_string(label, "Helvetica_12")
    txt(b.x1 + ((b.x2 - b.x1) - lw) * 0.5, by1 + 8 * s, label, 12)
  end

  BTN.cancel.x1, BTN.cancel.x2 = x0 + 388 * s, x0 + 518 * s
  BTN.cancel.y1, BTN.cancel.y2 = by1, by1 + bh
  BTN.keep.x1, BTN.keep.x2 = x0 + 292 * s, x0 + 380 * s
  BTN.keep.y1, BTN.keep.y2 = by1, by1 + bh
  draw_btn(BTN.cancel, "DISCARD", 0.95, 0.62, 0.30, true)
  draw_btn(BTN.keep, "KEEP", 0.45, 0.70, 0.95, not R.kept)
end

-- ============================= 鼠标 / 退出 ==================================
local function inside(b, mx, my)
  return b and mx >= b.x1 and mx <= b.x2 and my >= b.y1 and my <= b.y2
end

function lr_mouse()
  if MOUSE_STATUS ~= "down" then return end
  if not R or not R.visible then return end
  local mx, my = MOUSE_X, MOUSE_Y

  if inside(BTN.close, mx, my) then
    -- 叉号：提前关闭（未取消且未保存则落盘）
    if not R.cancelled and not R.saved then write_report(R) end
    R = nil
    RESUME_MOUSE_CLICK = true
  elseif inside(BTN.keep, mx, my) then
    -- 保留：冻结倒计时，面板一直显示；关闭时再写入
    R.kept = true
    RESUME_MOUSE_CLICK = true
  elseif inside(BTN.cancel, mx, my) then
    if not R.cancelled then
      R.cancelled = true
      R.kept = false
      R.show_until = t_now + 1.5
    end
    RESUME_MOUSE_CLICK = true
  end
end

function lr_exit()
  if R and R.visible and not R.cancelled and not R.saved then
    write_report(R)
  end
  R = nil
end

-- ============================= 演示（不飞行也能看弹窗）======================
function lr_demo()
  local fake = {
    t_td = t_now,
    lat = 31.7482, lon = 118.8710, elev = 14.0, hdg = 62,
    vs_fpm = -162, vs_geo = -162, vs_inst = -170, vs_50 = -410, vs_max = -760,
    g_td = 1.24, g_peak = 1.28,
    pitch = 4.2, roll = 0.7, prate = -1.2,
    gs_kt = 132, ias_kt = 128, tas_kt = 133,
    wdir = 320, wspd_kt = 8,
    weight_t = 62.4, fuel_t = 5.2,
    bounce = 0, bounces = {}, strikes = {}, bounce_max_vs = 0, bounce_max_g = 0,
    phase = "LANDING",
    nose_delay = 1.2,
    time_str = os.date("%H:%M:%S"), date_str = os.date("%Y-%m-%d"),
    sim_local = fmt_hms(dr_ltime), sim_zulu = fmt_hms(dr_zulu),
    acf = PLANE_ICAO or "B738", tail = PLANE_TAILNUMBER or "B-1234",
    visible = true, cancelled = false, kept = false, demo = true,
    iso = iso_now(),
    show_until = t_now + cfg.popup_seconds, dt_mean = 0.0167,
    rwy = { icao = "ZSNJ", name = "Nanjing Lukou Intl", rwy = "06", a = "06", b = "24",
            len = 3598, wid = 45, dist = 780, off = 2.3, remain = 2818, hdg = 62 },
    icao = "ZSNJ", rwy_name = "06", off = 2.3, dist = 780, remain = 2818,
    rwy_len = 3598, rwy_wid = 45, rwy_hdg = 62, surf = "1", on_rwy = true,
  }
  fake.xw = fake.wspd_kt * math.sin(math.rad(fake.wdir - 62))
  fake.hw = fake.wspd_kt * math.cos(math.rad(fake.wdir - 62))
  compute_score(fake)
  R = fake
end

function lr_demo_stop()
  R = nil
end

-- ============================= 注册 =========================================
load_index()          -- 启动就把跑道索引读进来，不再依赖爬升到 150 m 才加载
do_every_frame("lr_main_loop()")
do_every_draw("lr_draw()")
do_on_mouse_click("lr_mouse()")
do_on_exit("lr_exit()")

add_macro("LandingReport: 演示弹窗", "lr_demo()", "lr_demo_stop()", "deactivate")




