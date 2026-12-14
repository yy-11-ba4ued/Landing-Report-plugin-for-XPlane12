#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""离线验证 LandingReport.lua：用 lupa 模拟 FlyWithLua 的 API + 一段 ZSNJ 着陆数据。"""

import io
import math
import os
import shutil
import sys
import tempfile

import lupa
from lupa import LuaRuntime

HERE = os.path.dirname(os.path.abspath(__file__))
_LUA_CANDIDATES = [
    os.path.join(HERE, "LandingReport.lua"),
    os.path.join(HERE, "..", "LandingReport.lua"),
]
LUA_FILE = next((p for p in _LUA_CANDIDATES if os.path.isfile(p)), _LUA_CANDIDATES[-1])
# Folder that contains LandingReport_data/RunwayIndex.txt.
# Default: the trimmed fixture shipped with the tests (ZSNJ only).
# Point LR_INDEX_DIR at a real FlyWithLua/Scripts folder to use the full index.
IDX_DIR = os.environ.get("LR_INDEX_DIR", os.path.join(HERE, "testdata"))

BOOT = r"""
loadstring = load
package.loaded["graphics"] = {
  set_color=function() end, set_width=function() end,
  draw_line=function() end, draw_rectangle=function() end,
  draw_triangle=function() end, draw_circle=function() end,
  draw_filled_circle=function() end,
}
function require(m) return package.loaded[m] end
graphics = package.loaded["graphics"]
-- 按 FlyWithLua 真实签名 (x, y, "string") 做严格类型检查，顺序写错会直接报错
local function _str12(x, y, s)
  assert(type(x) == "number" and type(y) == "number" and type(s) == "string",
    "draw_string_Helvetica_12 expects (x, y, string), got " .. type(x) .. "," .. type(y) .. "," .. type(s))
end
draw_string_Helvetica_10 = _str12
draw_string_Helvetica_12 = _str12
draw_string_Helvetica_18 = _str12
measure_string = function(s) return #tostring(s) * 6 end
function dataref(var, name, access) _G[var] = 0 end

MIS = {}
function dataref_table(name)
  if MIS[name] == nil then MIS[name] = {} end
  return MIS[name]
end
function set_contact(i, act, force, spd, x, y, z)
  MIS["sim/flightmodel2/misc/contact/active"][i] = act or 0
  MIS["sim/flightmodel2/misc/contact/force"][i] = force or 0
  MIS["sim/flightmodel2/misc/contact/speed"][i] = spd or 0
  MIS["sim/flightmodel2/misc/contact/x"][i] = x or 0
  MIS["sim/flightmodel2/misc/contact/y"][i] = y or 0
  MIS["sim/flightmodel2/misc/contact/z"][i] = z or 0
end
function set_gear(i, gtype, gx)
  MIS["sim/aircraft/parts/acf_gear_type"][i] = gtype or 0
  MIS["sim/aircraft/parts/acf_gear_xnodef"][i] = gx or 0
end
function set_gear_ong(i, v)
  MIS["sim/flightmodel2/gear/on_ground"][i] = v or 0
end
-- 单个机轮的载荷占比（用于"一侧主轮被抬起"的场景）
function set_gear_one(i, ratio, weight_kg)
  local w = (weight_kg or 62400.0) * 9.80665
  MIS["sim/flightmodel2/gear/tire_vertical_force_n_mtr"][i] = (ratio or 0.0) * w
end
-- 机轮法向载荷：ratio = 全部机轮载荷之和 / 全重（1.0=完全压在地上，0=真离地）
function set_gear_load(ratio, weight_kg)
  local w = (weight_kg or 62400.0) * 9.80665
  local v = ((ratio or 0.0) * w) / 2.0
  for i = 0, 9 do MIS["sim/flightmodel2/gear/tire_vertical_force_n_mtr"][i] = 0.0 end
  MIS["sim/flightmodel2/gear/tire_vertical_force_n_mtr"][0] = v
  MIS["sim/flightmodel2/gear/tire_vertical_force_n_mtr"][1] = v
end
function do_every_frame(s) LR_FRAME = assert(loadstring(s)) end
function do_every_draw(s)   LR_DRAW  = assert(loadstring(s)) end
function do_on_mouse_click(s) LR_CLICK = assert(loadstring(s)) end
function do_on_exit(s)      LR_EXIT  = assert(loadstring(s)) end
function add_macro() end
function logMsg(s) print(s) end
SCRIPT_DIRECTORY = "@IDXDIR@"
DIRECTORY_SEPARATOR = "\\"
PLANE_ICAO = "B738"
PLANE_TAILNUMBER = "B-1234"
SCREEN_WIDTH = 1920
SCREEN_HIGHT = 1080
MOUSE_X = 0
MOUSE_Y = 0
MOUSE_STATUS = "up"
"""


def run_scenario(rt, click_cancel=False, click_keep=False, click_close=False, n_landings=1,
                 sink=3.0, gpk=1.28, td_shift_m=0.0):
    g = rt.globals()
    T = [0.0]
    lat0, lon0 = 31.73357249, 118.84587828
    hdg = 58.0
    brg = math.radians(hdg)
    d_along = 780.0
    dlat = d_along * math.cos(brg) / 110574.0
    dlon = d_along * math.sin(brg) / (111320.0 * math.cos(math.radians(lat0)))
    lat_td, lon_td = lat0 + dlat, lon0 + dlon
    if td_shift_m:
        lat_td += td_shift_m * math.cos(brg) / 110574.0
        lon_td += td_shift_m * math.sin(brg) / (111320.0 * math.cos(math.radians(lat0)))
    alt_m = 14.3 * 0.3048
    vs_fpm = -sink * 196.85

    def tick(**kw):
        T[0] += 1 / 60.0
        g.dr_rtime = T[0]
        for k, v in kw.items():
            setattr(g, k, v)
        g.LR_FRAME()

    # ---- 1. 高空巡航，触发跑道索引加载 ----
    for _ in range(240):
        tick(dr_agl=300.0, dr_el=alt_m + 300.0, dr_ong=0, dr_onga=0, dr_vs=-600, dr_lvy=0.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_gs=70, dr_ias=130, dr_tas=67,
             dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_pit=3.0, dr_rol=0.0, dr_prad=0.0, dr_gf=1.0)
    print("cruise frames done")

    def approach_and_land(tag):
        agl = 55.0
        while agl > 0.8:
            agl -= sink / 60.0
            tick(dr_agl=max(agl, 0.4),
                 dr_el=alt_m + max(agl, 0.0),
                 dr_lat=lat_td - agl * 0.02 * math.cos(brg),
                 dr_lon=lon_td - agl * 0.02 * math.sin(brg),
                 dr_vs=vs_fpm, dr_lvy=-sink, dr_gs=68.0, dr_tas=67.0, dr_wt=62400.0, dr_fuel=5200.0,
                 dr_wdir=320.0, dr_wspd=4.1, dr_hdg=hdg, dr_ias=130,
                 dr_pit=4.2, dr_rol=0.6, dr_prad=-1.2, dr_gf=1.05,
                 dr_ong=0, dr_onga=0)
        tick(dr_agl=0.4, dr_el=alt_m, dr_lat=lat_td, dr_lon=lon_td, dr_vs=vs_fpm, dr_lvy=0.0,
             dr_gf=gpk, dr_ong=1, dr_onga=0)
        for k in range(120):            # 接地后 2 s：前轮接地、G 峰值
            tick(dr_agl=0.4, dr_lvy=0.0, dr_gf=gpk + 0.02 * math.sin(k / 8.0), dr_ong=1,
                 dr_onga=1 if k > 60 else 0)
        print("landing done:", tag)

    for i in range(n_landings):
        approach_and_land(i + 1)
        if i == 0:
            g.LR_DRAW()                 # 检查绘制代码没有 nil 错误
        if click_cancel and i == n_landings - 1:
            g.MOUSE_STATUS = "down"
            g.MOUSE_X = 453          # 左下角面板内 [不保存/DISCARD] 按钮中心
            g.MOUSE_Y = 54
            g.LR_CLICK()
            g.MOUSE_STATUS = "up"

        if click_keep and i == n_landings - 1:
            g.MOUSE_STATUS = "down"
            g.MOUSE_X = 336          # [保留/KEEP]
            g.MOUSE_Y = 54
            g.LR_CLICK()
            g.MOUSE_STATUS = "up"
            for _ in range(5000):    # 83 s：超过 55 s 倒计时，确认 KEEP 冻结后不会自动保存
                tick(dr_ong=1)
            g.LR_DRAW()
            if click_close:
                g.MOUSE_STATUS = "down"
                g.MOUSE_X = 510      # 右上角 x
                g.MOUSE_Y = 396
                g.LR_CLICK()
                g.MOUSE_STATUS = "up"
                for _ in range(10):
                    tick(dr_ong=1)
        else:
            for _ in range(3600):    # 跑满 60 s（> 55 s 倒计时），让弹窗自动保存
                tick(dr_ong=1)
        if i < n_landings - 1:
            agl = 0.4                   # 爬升到 55 m 准备下一次落地
            while agl < 55.0:
                agl += 5.0 / 60.0
                tick(dr_agl=agl, dr_el=alt_m + agl, dr_vs=1000, dr_lvy=5.0, dr_ong=0, dr_onga=0)
    return T[0]


def new_runtime(icao="B738", tail="B-1234"):
    rt = LuaRuntime(unpack_returned_tuples=True)
    boot = BOOT.replace("@IDXDIR@", IDX_DIR.replace("\\", "/") + "/")
    boot = boot.replace('PLANE_ICAO = "B738"', 'PLANE_ICAO = "%s"' % icao)
    boot = boot.replace('PLANE_TAILNUMBER = "B-1234"', 'PLANE_TAILNUMBER = "%s"' % tail)
    rt.execute(boot)
    src = io.open(LUA_FILE, "r", encoding="utf-8").read()
    ok, err = rt.eval("function(src) return pcall(loadstring, src) end")(src)
    if not ok:
        print("SYNTAX ERROR:", err)
        sys.exit(1)
    rt.execute(src)
    g = rt.globals()
    g.LR_CFG.save_csv = True      # 测试要读 CSV 断言；插件默认只写 TXT
    # 默认：怠速油门、无刹车、自动刹车 OFF(1)、最大重量 70 t
    g.dr_thr, g.dr_flap, g.dr_brake, g.dr_abrk, g.dr_mmax = 0.12, 0.35, 0.0, 1.0, 70000.0
    # 起落架几何按 B738 摆（前轮 x≈0，主轮 ±4.6），用于几何过滤与擦碰分类
    g.set_gear(0, 1, 0.0)
    g.set_gear(1, 1, -4.6)
    g.set_gear(2, 1, 4.6)
    return rt


def fresh_dir(tag):
    work = tempfile.mkdtemp(prefix="lr_%s_" % tag)
    os.makedirs(os.path.join(work, "Output"), exist_ok=True)
    os.chdir(work)
    return work


def _base_pos():
    """ZSNJ RWY06 接地点的地理位置与航向（供各场景复用）"""
    lat0, lon0 = 31.73357249, 118.84587828
    hdg = 58.0
    brg = math.radians(hdg)
    d_along = 780.0
    dlat = d_along * math.cos(brg) / 110574.0
    dlon = d_along * math.sin(brg) / (111320.0 * math.cos(math.radians(lat0)))
    return lat0 + dlat, lon0 + dlon, 14.3 * 0.3048, hdg, brg


def _ticker(g):
    T = [0.0]

    def tick(**kw):
        T[0] += 1 / 60.0
        g.dr_rtime = T[0]
        for k, v in kw.items():
            setattr(g, k, v)
        g.LR_FRAME()
    return tick, T


def run_bounce(rt):
    """落地后 0.4 s 弹起 1.5 m、0.6 s 后以 -350 fpm 二次接地，验证弹跳计数与事件日志"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    for _ in range(240):          # 高空巡航，触发跑道索引加载
        tick(dr_agl=300.0, dr_el=alt_m + 300.0, dr_ong=0, dr_onga=0, dr_vs=-600, dr_lvy=0.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_gs=70, dr_ias=130, dr_tas=67,
             dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_pit=3.0, dr_rol=0.0, dr_prad=0.0, dr_gf=1.0)

    agl = 55.0                     # 五边下降到接地
    while agl > 0.8:
        agl -= 3.0 / 60.0
        tick(dr_agl=max(agl, 0.4), dr_el=alt_m + max(agl, 0.0), dr_vs=-591, dr_lvy=-3.0, dr_gs=68.0,
             dr_tas=67.0, dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_hdg=hdg, dr_ias=130, dr_pit=4.2, dr_rol=0.6, dr_prad=-1.2, dr_gf=1.05,
             dr_ong=0, dr_onga=0)
    tick(dr_agl=0.4, dr_el=alt_m, dr_vs=-591, dr_lvy=0.0, dr_gf=1.28, dr_ong=1, dr_onga=0)
    for _ in range(24):            # 首接地稳定 0.4 s
        tick(dr_agl=0.4, dr_el=alt_m, dr_vs=-591, dr_lvy=0.0, dr_gf=1.28, dr_ong=1, dr_onga=0,
             dr_gs=66.0)
    for k in range(6):             # 减震支柱伸缩：0.15 m / 0.1 s，不应计弹跳
        tick(dr_agl=0.55, dr_el=alt_m + 0.15, dr_ong=0, dr_onga=0,
             dr_vs=0, dr_lvy=1.5, dr_pit=4.0, dr_gf=1.05, dr_gs=66.0)
    tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=1, dr_vs=0, dr_lvy=0.0, dr_gf=1.10, dr_gs=66.0)
    for k in range(12):            # 弹起：0.2 s 升到 1.9 m AGL
        h = 1.5 * (k + 1) / 12.0
        tick(dr_agl=0.4 + h, dr_el=alt_m + 0.4 + h, dr_ong=0, dr_onga=0,
             dr_vs=300, dr_lvy=7.5, dr_pit=4.0, dr_gf=1.10, dr_gs=66.0)
    nfall = 50                     # 以 -1.78 m/s（-350 fpm）落回
    for k in range(nfall):
        h = 1.5 * (1 - (k + 1) / nfall)
        tick(dr_agl=0.4 + h, dr_el=alt_m + 0.4 + h, dr_ong=0, dr_onga=0,
             dr_vs=-350, dr_lvy=-1.8, dr_pit=4.0, dr_gf=1.10, dr_gs=66.0)
    tick(dr_agl=0.4, dr_el=alt_m, dr_vs=-350, dr_lvy=0.0, dr_gf=1.35, dr_ong=1, dr_onga=0, dr_gs=65.0)
    for _ in range(3600):          # 滑跑 60 s，超过 55 s 倒计时让弹窗自动落盘
        tick(dr_agl=0.4, dr_el=alt_m, dr_vs=0, dr_lvy=0.0, dr_gf=1.0, dr_ong=1, dr_onga=1, dr_gs=60.0)
    print("bounce scenario done")


def run_gear_flicker(rt):
    """737 场景：y_agl 静止滑跑时就约 0.6 m（机身参考点离地高）。
    落地后 on_ground 掉 0.72 s、AGL 一直在 0.6 m 上下、垂直速度≈0 ——
    这是减震支柱回弹，不是弹跳，不能计数、也不能另开一条报告。"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    for _ in range(240):
        tick(dr_agl=300.0, dr_el=alt_m + 300.0, dr_ong=0, dr_onga=0, dr_vs=-600, dr_lvy=0.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_gs=70, dr_ias=130, dr_tas=67,
             dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_pit=3.0, dr_rol=0.0, dr_prad=0.0, dr_gf=1.0)

    agl = 55.0
    while agl > 1.0:
        agl -= 3.0 / 60.0
        tick(dr_agl=max(agl, 1.0), dr_el=alt_m + max(agl, 0.0), dr_vs=-591, dr_lvy=-3.0,
             dr_gs=68.0, dr_tas=67.0, dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_hdg=hdg, dr_ias=130, dr_pit=4.2, dr_rol=0.6, dr_prad=-1.2, dr_gf=1.05,
             dr_ong=0, dr_onga=0)
    # 接地：738 的 y_agl 基准就是 0.6 m
    tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=-591, dr_lvy=0.0, dr_gf=1.28, dr_ong=1, dr_onga=0)
    for _ in range(36):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.10, dr_ong=1, dr_onga=0,
             dr_gs=66.0)
    # 起落架回弹：on_ground 掉 0.72 s，AGL 只在 0.58~0.66 抖，垂直速度≈0，
    # 但机轮载荷一直顶着全重（轮子根本没离地）
    g.set_gear_load(1.0)
    for k in range(43):
        j = 0.0 if k % 2 else 0.04
        tick(dr_agl=0.60 + j, dr_el=alt_m + 0.6 + j, dr_ong=0, dr_onga=0,
             dr_vs=0, dr_lvy=0.0, dr_pit=4.0, dr_gf=1.02, dr_gs=66.0)
    tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.02, dr_ong=1, dr_onga=1,
         dr_gs=66.0)
    for _ in range(3600):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.0, dr_ong=1, dr_onga=1,
             dr_gs=60.0)
    print("gear flicker scenario done")


def run_gear_unload(rt):
    """物理判据：机轮载荷真的归零 0.5 s（轮子离地），但 AGL 只抬高 0.1 m、垂直速度很小。
    这种"算不出高度但轮子确实离地"的跳起必须算弹跳，不能被抬升阈值漏掉。"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    for _ in range(240):
        tick(dr_agl=300.0, dr_el=alt_m + 300.0, dr_ong=0, dr_onga=0, dr_vs=-600, dr_lvy=0.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_gs=70, dr_ias=130, dr_tas=67,
             dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_pit=3.0, dr_rol=0.0, dr_prad=0.0, dr_gf=1.0)

    agl = 55.0
    while agl > 1.0:
        agl -= 3.0 / 60.0
        tick(dr_agl=max(agl, 1.0), dr_el=alt_m + max(agl, 0.0), dr_vs=-591, dr_lvy=-3.0,
             dr_gs=68.0, dr_tas=67.0, dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_hdg=hdg, dr_ias=130, dr_pit=4.2, dr_rol=0.6, dr_prad=-1.2, dr_gf=1.05,
             dr_ong=0, dr_onga=0)

    g.set_gear_load(1.0)
    tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=-591, dr_lvy=0.0, dr_gf=1.28, dr_ong=1, dr_onga=0)
    for _ in range(36):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.10, dr_ong=1, dr_onga=0,
             dr_gs=66.0)

    # 轮子真的离地 0.5 s：载荷归零，AGL 只多 0.1 m
    g.set_gear_load(0.0)
    for k in range(30):
        tick(dr_agl=0.6 + (0.1 if k in (12, 13, 14) else 0.02), dr_el=alt_m + 0.7,
             dr_ong=0, dr_onga=0, dr_vs=-20, dr_lvy=-0.1, dr_pit=4.0, dr_gf=1.05, dr_gs=66.0)
    g.set_gear_load(1.0)
    tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=-20, dr_lvy=0.0, dr_gf=1.20, dr_ong=1, dr_onga=1,
         dr_gs=66.0)
    for _ in range(3600):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.0, dr_ong=1, dr_onga=1,
             dr_gs=60.0)
    print("gear unload scenario done")


def run_gear_rebound(rt):
    """右侧主起落架单独被抬起再落回，左主轮一直压着：整体没离地 →
    记 GEAR_REBOUND 事件、不算弹跳，且那一下 1.5 G 不能当"整机砸地"扣过载分。"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    for _ in range(240):
        tick(dr_agl=300.0, dr_el=alt_m + 300.0, dr_ong=0, dr_onga=0, dr_vs=-600, dr_lvy=0.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_gs=70, dr_ias=130, dr_tas=67,
             dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=199.0, dr_wspd=4.6,
             dr_pit=3.0, dr_rol=0.0, dr_prad=0.0, dr_gf=1.0)

    agl = 55.0
    while agl > 1.0:
        agl -= 3.0 / 60.0
        tick(dr_agl=max(agl, 1.0), dr_el=alt_m + max(agl, 0.0), dr_vs=-591, dr_lvy=-3.0,
             dr_gs=68.0, dr_tas=67.0, dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=199.0, dr_wspd=4.6,
             dr_hdg=hdg, dr_ias=130, dr_pit=4.2, dr_rol=0.6, dr_prad=-1.2, dr_gf=1.05,
             dr_ong=0, dr_onga=0)

    g.set_gear_load(1.0)
    tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=-591, dr_lvy=0.0, dr_gf=1.12, dr_ong=1, dr_onga=0)
    for _ in range(30):                       # 接地后 0.5 s 稳定（两轮各半）
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.10, dr_ong=1, dr_onga=0,
             dr_gs=66.0)

    # 右主轮（index 0）抬起 0.3 s，左主轮仍压着 —— 整机没离地
    g.set_gear_one(0, 0.0)
    for _ in range(18):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.02, dr_ong=1, dr_onga=0,
             dr_gs=66.0)
    # 落回：这一下真有冲击（1.5 G），但它只是单轮再接地
    g.set_gear_one(0, 0.5)
    for k in range(3):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.50, dr_ong=1, dr_onga=1,
             dr_gs=66.0)
    for _ in range(3600):
        tick(dr_agl=0.6, dr_el=alt_m + 0.6, dr_vs=0, dr_lvy=0.0, dr_gf=1.0, dr_ong=1, dr_onga=1,
             dr_gs=60.0)
    print("gear rebound scenario done")


def run_takeoff(rt):
    """起飞滑跑 + 抬轮擦尾 + 中断起飞落回跑道：必须只记事件、不生成着陆报告"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    for _ in range(120):           # 停机坪
        tick(dr_agl=0.4, dr_el=alt_m, dr_vs=0, dr_ong=1, dr_onga=1, dr_gs=8.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_ias=10, dr_tas=10,
             dr_wt=62400.0, dr_fuel=5200.0, dr_gf=1.0, dr_pit=0.5, dr_rol=0.0, dr_prad=0.0)

    g.dr_thr = 0.95                # 起飞推力，加速到 42 m/s
    for k in range(900):
        v = 42.0 * min(1.0, k / 780.0)
        tick(dr_agl=0.4, dr_el=alt_m, dr_vs=0, dr_ong=1, dr_onga=1, dr_gs=v,
             dr_ias=v * 1.9438, dr_tas=v * 1.9438, dr_gf=1.0, dr_pit=0.5, dr_rol=0.0)

    for k in range(60):            # 抬轮离地到 6.4 m
        h = 6.0 * min(1.0, k / 50.0)
        tick(dr_agl=0.4 + h, dr_el=alt_m + 0.4 + h, dr_vs=1200, dr_ong=0, dr_onga=0,
             dr_gs=42.0, dr_ias=81, dr_tas=81, dr_gf=1.0, dr_pit=9.0, dr_rol=0.0)

    for _ in range(6):             # 抬轮瞬间擦尾（misc body 3，|x|=0.2 m，900 N）
        g.set_contact(3, 1, 900.0, 4.0, 0.2, 0.0, -9.0)
        tick(dr_agl=6.4, dr_el=alt_m + 6.4, dr_vs=1200, dr_ong=0, dr_onga=0,
             dr_gs=42.0, dr_pit=9.0, dr_gf=1.0)
    g.set_contact(3, 0, 0.0, 0.0, 0.0, 0.0, 0.0)

    tick(dr_agl=0.4, dr_el=alt_m, dr_vs=-120, dr_gf=1.1, dr_ong=1, dr_onga=0, dr_gs=41.0)
    for _ in range(120):           # 落回跑道滑跑
        tick(dr_agl=0.4, dr_el=alt_m, dr_vs=-120, dr_gf=1.1, dr_ong=1, dr_onga=1, dr_gs=40.0)

    g.dr_thr = 0.05                # 收油门，等弹窗周期过去
    for _ in range(3600):
        tick(dr_agl=0.4, dr_el=alt_m, dr_vs=0, dr_gf=1.0, dr_ong=1, dr_onga=1, dr_gs=25.0)
    print("takeoff scenario done")


def run_strike_filter(rt):
    """B738 落地滑跑时 misc 点在起落架带内来回 active（必须被过滤），随后真翼尖擦地（必须保留）"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    for _ in range(240):
        tick(dr_agl=300.0, dr_el=alt_m + 300.0, dr_ong=0, dr_onga=0, dr_vs=-600, dr_lvy=0.0,
             dr_lat=lat_td, dr_lon=lon_td, dr_hdg=hdg, dr_gs=70, dr_ias=130, dr_tas=67,
             dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_pit=3.0, dr_rol=0.0, dr_prad=0.0, dr_gf=1.0)
    agl = 55.0
    while agl > 0.8:
        agl -= 3.0 / 60.0
        tick(dr_agl=max(agl, 0.4), dr_el=alt_m + max(agl, 0.0), dr_vs=-591, dr_lvy=-3.0, dr_gs=68.0,
             dr_tas=67.0, dr_wt=62400.0, dr_fuel=5200.0, dr_wdir=320.0, dr_wspd=4.1,
             dr_hdg=hdg, dr_ias=130, dr_pit=4.2, dr_rol=0.6, dr_prad=-1.2, dr_gf=1.05,
             dr_ong=0, dr_onga=0)
    tick(dr_agl=0.4, dr_el=alt_m, dr_vs=-591, dr_gf=1.28, dr_ong=1, dr_onga=0)

    for i in range(3):              # 主轮接地：misc 点 x=-5.01 反复 active（Zibo 类机模常见）
        g.set_contact(4, 1, 120000.0, 5.0, -5.01, -2.56, -4.31)
        tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=1, dr_gs=60.0,
             dr_pit=0.5, dr_rol=-0.2, dr_gf=1.0)
        g.set_contact(4, 0, 0.0, 0.0, 0.0, 0.0, 0.0)
        for _ in range(40):
            tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=1, dr_gs=58.0,
                 dr_pit=0.5, dr_rol=-0.2, dr_gf=1.0)

    g.set_gear_ong(0, 0)            # 真翼尖：离地、坡度 6°
    g.set_gear_ong(1, 0)
    g.set_gear_ong(2, 0)
    g.set_contact(5, 1, 30000.0, 2.0, 16.0, 0.2, -1.0)
    tick(dr_agl=1.2, dr_el=alt_m + 1.2, dr_ong=0, dr_onga=0, dr_gs=80.0,
         dr_pit=3.0, dr_rol=6.0, dr_gf=1.2, dr_vs=-200)
    g.set_contact(5, 0, 0.0, 0.0, 0.0, 0.0, 0.0)
    for _ in range(3600):
        tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=1, dr_gs=40.0,
             dr_pit=0.5, dr_rol=0.0, dr_gf=1.0)
    print("strike filter scenario done")


def run_c172_power_landing(rt):
    """C172：起飞后长时间大油门巡航，最后带油门（50%）以 52 kt、-68 fpm 接地 —— 必须出报告"""
    g = rt.globals()
    tick, _ = _ticker(g)
    lat_td, lon_td, alt_m, hdg, brg = _base_pos()

    g.dr_thr = 0.95
    for k in range(600):                    # 起飞滑跑 0 → 45 kt
        v = 23.0 * min(1.0, k / 560.0)
        tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=1, dr_gs=v,
             dr_ias=v * 1.9438, dr_tas=v * 1.9438, dr_gf=1.0,
             dr_pit=1.0, dr_rol=0.0, dr_prad=0.0, dr_lat=lat_td, dr_lon=lon_td,
             dr_hdg=hdg, dr_wt=1000.0, dr_fuel=160.0, dr_wdir=0, dr_wspd=0)
    g.dr_thr = 0.85
    for k in range(90):                     # 爬升到 30 m
        h = 30.0 * min(1.0, k / 70.0)
        tick(dr_agl=0.4 + h, dr_el=alt_m + 0.4 + h, dr_ong=0, dr_onga=0, dr_gs=26.0,
             dr_vs=800, dr_pit=6.0, dr_gf=1.2)
    g.dr_thr = 0.65
    for _ in range(600):                    # 10 s 大油门巡航
        tick(dr_agl=30.0, dr_el=alt_m + 30.0, dr_ong=0, dr_onga=0, dr_gs=26.0,
             dr_vs=0, dr_pit=4.0, dr_gf=1.0)
    g.dr_thr = 0.50                        # 收一点油门但不收光
    agl = 30.0
    while agl > 0.4:                       # 以 -68 fpm 下沉
        agl -= 0.345 / 60.0
        tick(dr_agl=agl, dr_el=alt_m + agl, dr_ong=0, dr_onga=0, dr_gs=26.0,
             dr_vs=-68, dr_pit=4.5, dr_gf=1.05)
    tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=0, dr_gs=26.0, dr_vs=-68,
         dr_gf=1.36, dr_pit=5.6, dr_rol=0.7)
    g.dr_thr = 0.2
    for _ in range(3600):
        tick(dr_agl=0.4, dr_el=alt_m, dr_ong=1, dr_onga=1, dr_gs=18.0,
             dr_vs=0, dr_pit=1.0, dr_gf=1.0)
    print("c172 power landing scenario done")


def main():
    print("syntax check + scenario A (save) ...")
    work = fresh_dir("A")
    rt = new_runtime()
    print("script loaded:", rt.globals().LR_FRAME is not None)
    run_scenario(rt, n_landings=3)

    log = os.path.join(work, "Output", "LandingReport.txt")
    print("\n--- LandingReport.txt ---")
    print(io.open(log, "r", encoding="utf-8").read() if os.path.exists(log) else "!! txt not written")

    csv = os.path.join(work, "Output", "LandingReport.csv")
    print("--- LandingReport.csv ---")
    print(io.open(csv, "r", encoding="utf-8").read() if os.path.exists(csv) else "!! csv not written")

    print("syntax check + scenario B (cancel) ...")
    work_b = fresh_dir("B")
    rt_b = new_runtime()
    run_scenario(rt_b, click_cancel=True)
    log_b = os.path.join(work_b, "Output", "LandingReport.txt")
    print("cancel scenario wrote log? ->", os.path.exists(log_b))
    assert not os.path.exists(log_b), "cancel 后不应写日志"

    print("demo macro ...")
    rt_b.globals().lr_demo()
    rt_b.globals().LR_DRAW()
    print("demo draw ok")

    print("scenario C (keep -> 83s no auto save -> x close) ...")
    work_c = fresh_dir("C")
    rt_c = new_runtime()
    run_scenario(rt_c, click_keep=True, click_close=True)
    log_c = os.path.join(work_c, "Output", "LandingReport.txt")
    txt_c = io.open(log_c, "r", encoding="utf-8").read() if os.path.exists(log_c) else ""
    print("records after close:", txt_c.count("record begin"))
    assert txt_c.count("record begin") == 1, "KEEP 后应只写一条"
    csv_c = os.path.join(work_c, "Output", "LandingReport.csv")
    rows = io.open(csv_c, "r", encoding="utf-8").read().strip().split("\n") if os.path.exists(csv_c) else []
    print("csv lines:", len(rows), "cols head/data:", len(rows[0].split(",")) if rows else 0,
          len(rows[1].split(",")) if len(rows) > 1 else 0)
    assert rows and len(rows[0].split(",")) == len(rows[1].split(",")), "CSV 表头与数据列数不一致"
    print("scenario C ok")

    print("scenario D (bounce) ...")
    work_d = fresh_dir("D")
    rt_d = new_runtime()
    run_bounce(rt_d)
    log_d = os.path.join(work_d, "Output", "LandingReport.txt")
    txt_d = io.open(log_d, "r", encoding="utf-8").read() if os.path.exists(log_d) else ""
    print("records:", txt_d.count("record begin"), "| bounce_count=1 ?",
          "bounce_count=1" in txt_d, "| strike_count=0 ?", "strike_count=0" in txt_d)
    import re
    m = re.search(r"bounce_max_vs_fpm=(-?\d+)", txt_d)
    mg = re.search(r"bounce_max_g=(\d+\.\d+)", txt_d)
    print("bounce_max_vs_fpm =", m.group(1) if m else "?", "bounce_max_g =", mg.group(1) if mg else "?")
    assert txt_d.count("record begin") == 1, "弹跳不应另开一条着陆记录"
    assert "bounce_count=1" in txt_d, "应检测到 1 次弹跳"
    assert m and -430 <= int(m.group(1)) <= -250, "弹跳下降率记录异常"

    ev_d = os.path.join(work_d, "Output", "LandingReport_events.csv")
    evrows = io.open(ev_d, "r", encoding="utf-8").read().strip().split("\n") if os.path.exists(ev_d) else []
    print("events csv:", len(evrows), "rows; header cols", len(evrows[0].split(",")) if evrows else 0)
    assert len(evrows) == 2 and "BOUNCE" in evrows[1], "弹跳事件应写入 events.csv"
    assert len(evrows[0].split(",")) == len(evrows[1].split(",")), "events 表头/数据列数不一致"
    csv_d = io.open(os.path.join(work_d, "Output", "LandingReport.csv"), "r",
                    encoding="utf-8").read().strip().split("\n")
    print("main csv cols:", len(csv_d[0].split(",")), len(csv_d[1].split(",")))
    assert len(csv_d[0].split(",")) == len(csv_d[1].split(","))
    print("scenario D ok")

    print("scenario E (takeoff contact + tail strike) ...")
    work_e = fresh_dir("E")
    rt_e = new_runtime()
    run_takeoff(rt_e)
    log_e = os.path.join(work_e, "Output", "LandingReport.txt")
    txt_e = io.open(log_e, "r", encoding="utf-8").read() if os.path.exists(log_e) else ""
    print("landing records in takeoff scenario:", txt_e.count("record begin"))
    assert txt_e.count("record begin") >= 1, "v1.4 起起飞阶段触地也应出报告"
    assert "TAIL_STRIKE" in txt_e or "strike" in txt_e, "擦尾事件应仍然记录"
    ev_e = os.path.join(work_e, "Output", "LandingReport_events.csv")
    txt_ev_e = io.open(ev_e, "r", encoding="utf-8").read() if os.path.exists(ev_e) else ""
    print("--- takeoff events ---")
    print(txt_ev_e)
    assert "TAIL_STRIKE" in txt_ev_e, "抬轮擦尾应被识别"
    print("scenario E ok")

    print("scenario F (-114 fpm / 1.31 G 评分回归) ...")
    work_f = fresh_dir("F")
    rt_f = new_runtime()
    run_scenario(rt_f, sink=0.58, gpk=1.31)
    txt_f = io.open(os.path.join(work_f, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read()
    mf = re.search(r"score=([\d.]+)", txt_f)
    gf = re.search(r"grade=(.+)", txt_f)
    print("score =", mf.group(1) if mf else "?", "| grade =", gf.group(1) if gf else "?")
    assert mf and float(mf.group(1)) <= 92, "软着陆不该再给 95+ 的高分"
    assert re.search(r"score_pen_total=", txt_f), "评分扣分明细应写进日志"
    print("scenario F ok")

    print("scenario G (misc 噪声过滤 vs 真翼尖) ...")
    work_g = fresh_dir("G")
    rt_g = new_runtime()
    run_strike_filter(rt_g)
    ev_g = io.open(os.path.join(work_g, "Output", "LandingReport_events.csv"),
                   "r", encoding="utf-8").read() if os.path.exists(
        os.path.join(work_g, "Output", "LandingReport_events.csv")) else ""
    print("--- strike events ---")
    print(ev_g)
    assert "WINGTIP_STRIKE,1,LANDING" in ev_g, "真翼尖应被记录"
    assert "-5.01" not in ev_g, "起落架带内的 misc 噪声不应被记录"
    txt_g = io.open(os.path.join(work_g, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read()
    print("strike_count in record:", [ln for ln in txt_g.splitlines() if "strike" in ln])
    assert "strike_count=1" in txt_g, "报告应只有 1 次擦碰"
    print("scenario G ok")

    print("scenario H (落偏：跑道外 11 km) ...")
    work_h = fresh_dir("H")
    rt_h = new_runtime()
    run_scenario(rt_h, td_shift_m=11000.0)
    txt_h = io.open(os.path.join(work_h, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read()
    lines_h = [ln for ln in txt_h.splitlines()
               if ln.startswith(("airport_icao=", "on_runway=", "nearest_airport"))]
    print("\n".join(lines_h))
    assert "nearest_airport=ZSNJ" in txt_h, "跑道外也要给出最近机场"
    print("scenario H ok")

    print("scenario J (起落架回弹 / on_ground 抖动不算弹跳) ...")
    work_j = fresh_dir("J")
    rt_j = new_runtime()
    run_gear_flicker(rt_j)
    txt_j = io.open(os.path.join(work_j, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read() if os.path.exists(
        os.path.join(work_j, "Output", "LandingReport.txt")) else ""
    print([ln for ln in txt_j.splitlines()
           if ln.startswith(("bounce_count=", "score=", "grade="))])
    ev_j = os.path.join(work_j, "Output", "LandingReport_events.csv")
    assert txt_j.count("record begin") == 1, "回弹不应另开一条着陆报告"
    assert "bounce_count=0" in txt_j, "起落架回弹不该算弹跳"
    assert not os.path.exists(ev_j), "回弹不该产生 BOUNCE 事件"
    print("scenario J ok")

    print("scenario K (机轮载荷归零 = 真弹跳，即使 AGL 只抬 0.1 m) ...")
    work_k = fresh_dir("K")
    rt_k = new_runtime()
    run_gear_unload(rt_k)
    txt_k = io.open(os.path.join(work_k, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read() if os.path.exists(
        os.path.join(work_k, "Output", "LandingReport.txt")) else ""
    print([ln for ln in txt_k.splitlines() if ln.startswith("bounce")])
    assert txt_k.count("record begin") == 1, "弹跳不应另开一次落地"
    assert "bounce_count=1" in txt_k, "机轮真的离地就必须算弹跳"
    print("scenario K ok")

    print("scenario L (单侧主轮抬起再落回 = GEAR_REBOUND，不算弹跳也不扣过载分) ...")
    work_l = fresh_dir("L")
    rt_l = new_runtime()
    run_gear_rebound(rt_l)
    txt_l = io.open(os.path.join(work_l, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read() if os.path.exists(
        os.path.join(work_l, "Output", "LandingReport.txt")) else ""
    print([ln for ln in txt_l.splitlines()
           if ln.startswith(("bounce_count=", "gear_rebound_count=", "g_peak=",
                             "score_pen_g=", "score="))])
    ev_l = os.path.join(work_l, "Output", "LandingReport_events.csv")
    txt_ev_l = io.open(ev_l, "r", encoding="utf-8").read() if os.path.exists(ev_l) else ""
    print("--- rebound events ---")
    print(txt_ev_l)
    assert txt_l.count("record begin") == 1, "单轮回弹不应另开一次落地"
    assert "bounce_count=0" in txt_l, "整体没离地就不能算弹跳"
    assert "gear_rebound_count=1" in txt_l, "应识别 1 次单轮回弹"
    assert "GEAR_REBOUND" in txt_ev_l, "回弹应写进事件表"
    mg = re.search(r"score_pen_g=([\d.]+)", txt_l)
    print("score_pen_g =", mg.group(1) if mg else "?")
    assert mg and float(mg.group(1)) <= 1.0, "单轮再接地的 1.5 G 不该当整机砸地扣分"
    print("scenario L ok")

    print("scenario I (C172 带油门 52kt 落地) ...")
    work_i = fresh_dir("I")
    rt_i = new_runtime(icao="C172", tail="N172SP")
    run_c172_power_landing(rt_i)
    txt_i = io.open(os.path.join(work_i, "Output", "LandingReport.txt"),
                    "r", encoding="utf-8").read() if os.path.exists(
        os.path.join(work_i, "Output", "LandingReport.txt")) else ""
    print("records:", txt_i.count("record begin"))
    keep = [ln for ln in txt_i.splitlines()
            if ln.startswith(("contact_phase=", "aircraft_class=", "sink_rate_fpm=",
                              "gs_kt=", "score=", "grade="))]
    print("\n".join(keep))
    assert txt_i.count("record begin") == 1, "带油门落地必须出报告"
    assert "contact_phase=LANDING" in txt_i
    assert "aircraft_class=ga" in txt_i
    ev_i = os.path.join(work_i, "Output", "LandingReport_events.csv")
    assert not os.path.exists(ev_i), "这情况不该产生 TAKEOFF_CONTACT 事件"
    print("scenario I ok")


if __name__ == "__main__":
    main()
