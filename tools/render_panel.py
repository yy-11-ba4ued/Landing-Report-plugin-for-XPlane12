#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Replay the Lua draw calls with PIL to check the real panel layout."""

import io
import math
import os
from PIL import Image, ImageDraw, ImageFont
from lupa import LuaRuntime

HERE = os.path.dirname(os.path.abspath(__file__))
LUA = os.path.join(HERE, "..", "LandingReport.lua")

W, H = 1920, 1080
S = 2


def load_font(size):
    for path in (
        r"C:\Windows\Fonts\arial.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
    ):
        if os.path.isfile(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


f10 = load_font(10)
f12 = load_font(12)
f18 = load_font(18)

calls = []

rt = LuaRuntime(unpack_returned_tuples=True)
rt.execute(r'''
function dataref() end
function dataref_table(ref) return setmetatable({}, {__index=function() return 0 end}) end
function do_every_frame() end
function do_every_draw() end
function do_on_mouse_click() end
function do_on_exit() end
function add_macro() end
function logMsg() end
SCRIPT_DIRECTORY = "@DIR@"
DIRECTORY_SEPARATOR = "\\"
PLANE_ICAO = "B738"
PLANE_TAILNUMBER = "ZB738"
SCREEN_WIDTH = 1920
SCREEN_HIGHT = 1080
MOUSE_X = 0
MOUSE_Y = 0
MOUSE_STATUS = "up"
'''.replace("@DIR@", HERE.replace("\\", "/") + "/"))

# 图形层：记录调用
rec = []
g = rt.globals()
rt.execute("graphics = {}; package.loaded['graphics'] = graphics")
gr = g.graphics
state = {"r": 1, "g": 1, "b": 1, "a": 1, "w": 1}
def _col(*a):
    vals = list(a)
    if len(vals) == 1 and vals[0] is not None:
        vals = [1, 1, 1, 1]
    rgba = [float(v) if v is not None else 1.0 for v in (vals + [1, 1, 1])[:4]]
    state.update(r=rgba[0], g=rgba[1], b=rgba[2], a=rgba[3])
gr.set_color = _col
def _rect(x1, y1, x2, y2):
    rec.append(("rect", x1, y1, x2, y2, state["r"], state["g"], state["b"], state["a"]))
def _line(x1, y1, x2, y2):
    rec.append(("line", x1, y1, x2, y2, state["r"], state["g"], state["b"], state["a"], state["w"]))
def _circle(x, y, r):
    rec.append(("circle", x, y, r, state["r"], state["g"], state["b"], state["a"]))
gr.draw_rectangle = _rect
gr.draw_line = _line
gr.draw_filled_circle = _circle
def _w(v):
    state["w"] = v
gr.set_width = _w

def _draw_text(x, y, s, size):
    rec.append(("text", x, y, s, size, state["r"], state["g"], state["b"], state["a"]))
g.draw_string_Helvetica_10 = lambda x, y, s: _draw_text(x, y, s, 10)
g.draw_string_Helvetica_12 = lambda x, y, s: _draw_text(x, y, s, 12)
g.draw_string_Helvetica_18 = lambda x, y, s: _draw_text(x, y, s, 18)
g.measure_string = lambda s, font="Helvetica_12": (f18 if font.endswith("18") else (f10 if font.endswith("10") else f12)).getlength(s)
g.XPLMSetGraphicsState = lambda *a: None

src = io.open(LUA, "r", encoding="utf-8").read()
rt.execute(src)
g.lr_demo()
g.lr_draw()

img = Image.new("RGB", (W, H), (26, 70, 110))
d = ImageDraw.Draw(img, "RGBA")

def flip(y):
    return H - y

for c in rec:
    if c[0] == "rect":
        _, x1, y1, x2, y2, r, gg, b, a = c
        d.rectangle([x1, flip(y2), x2, flip(y1)], fill=(int(r*255), int(gg*255), int(b*255), int(a*255)))
    elif c[0] == "line":
        _, x1, y1, x2, y2, r, gg, b, a, w = c
        d.line([x1, flip(y1), x2, flip(y2)], fill=(int(r*255), int(gg*255), int(b*255), int(a*255)), width=max(1, int(w)))
    elif c[0] == "circle":
        _, x, y, rad, r, gg, b, a = c
        d.ellipse([x-rad, flip(y)-rad, x+rad, flip(y)+rad], fill=(int(r*255), int(gg*255), int(b*255), int(a*255)))
    else:
        _, x, y, s, size, r, gg, b, a = c
        font = f18 if size == 18 else (f10 if size == 10 else f12)
        d.text((x, flip(y)), s, font=font, fill=(int(r*255), int(gg*255), int(b*255), int(a*255)), anchor="ls")

img.resize((W*S, H*S), Image.LANCZOS).save("preview_panel_live.png")
print("rendered", len(rec), "calls")


