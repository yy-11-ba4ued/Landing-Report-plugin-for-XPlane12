<!-- README.zh-CN.md — 中文说明；字段字典见 docs/LogSpec.txt -->

# LandingReport

X-Plane 11/12 的着陆报告插件，用 FlyWithLua NG 脚本实现。逐帧采样、每次着陆写一条
`key=value` 记录，并在屏幕上显示下降率、峰值载荷、接地点、跑道示意图和评分。

![着陆报告面板](docs/preview.png)

多数着陆率插件靠定时器每秒取几次值，接地数据会随帧率漂移。LandingReport 在
`do_every_frame` 里跑，维护最近几秒的环形缓冲，用「最后一帧空中 + 第一帧接地」插值出
真正的接地时刻；同一份缓冲也用于弹跳判定，所以弹跳是一次着陆加一条事件，而不是两次
互不相关的落地。

## 主要功能

- **逐帧采样 + 亚帧接地**：不用 `do_often`，连续落地不累积漂移。
- **FOQA 口径的接地值**：下降率用 `sim/flightmodel/position/local_vy`（真实垂直速度），
  不用有阻尼滞后的气压 VSI；接地 G 取 `gforce_normal` 经 3 点中值滤波后的峰值（丢掉单帧毛刺、
  保留真实冲击幅值），并跟踪接地后 1.2 s。
- **跑道识别**：跑道号、磁向、长度、道面、中线偏移、接地区距离、剩余跑道，来自本地
  生成的跑道索引；索引在脚本启动时就加载，短航线全程不超 150 m 也有示意图。
- **离地判定直接看机轮载荷**：把每个机轮的法向载荷（`tire_vertical_force_n_mtr`）加起来除以全重，
  压在地上约 1.0、真离地才到 0；减震支柱压缩/回弹只改变数值，不会归零。轮子上还有载荷就
  强制按在地面，`on_ground` 标志抖一下不算离地。
- **弹跳判据**：首次接地后 35 s 内、空中 0.30–10 s、离地峰值 ≤ 8 m，且机轮确实卸载过
  ≥ 0.30 s。机模不提供载荷数据时退回几何判据（相对滚动姿态抬升 ≥ 0.25 m + 再次接地
  下降率 ≥ 100 fpm）。
- **擦尾/翼尖/结构触地**：读 `misc/contact`，按起落架几何过滤，避免第三方机模的轮子
  接触点被误报成翼尖擦地。
- **单侧主轮抬起再落回**（整体没离地，只有一侧卸载）记为 `GEAR_REBOUND` 事件，不算弹跳；
  过载评分只看接地后 0.5 s，所以那一下单轮冲击不会被当成整机砸地。
- **把天气和时间写进报告**：接地时的能见度、云底、云量、降雨、颠簸、QNH、外界温度，
  加上模拟器本地时间与 Zulu 时间，事后可以完整复现。
- **只写一份日志**：`Output/LandingReport.txt`；CSV 保留但默认关闭。弹跳/擦碰事件块
  紧跟在主记录后面。
- **55 秒弹窗**（模拟时间），`KEEP` 冻结、`DISCARD` 丢弃、点 x 关闭即保存。
- **纯英文界面**，只用 FlyWithLua 内置的 10/12/18 px 字体，伪粗体靠错位重绘，不加载
  外部字库或贴图。

## 安装

1. 把 `LandingReport.lua` 放到：

   ```
   <X-Plane>/Resources/plugins/FlyWithLua/Scripts/LandingReport.lua
   ```

2. 用本机 X-Plane 生成一次跑道索引（Python 3，无第三方依赖）：

   ```
   python tools/build_runway_index.py "<X-Plane 根目录>"
   ```

   会在当前目录生成 `LandingReport_data/RunwayIndex.txt`，把整个文件夹拷到脚本旁边：

   ```
   <X-Plane>/Resources/plugins/FlyWithLua/Scripts/LandingReport_data/RunwayIndex.txt
   ```

   索引由 Laminar 的地景数据生成，**不随仓库分发**，每个用户自己生成。

3. FlyWithLua 菜单里 **Reload Lua Scripts**。建议停用其他着陆率插件（`LandingRate.lua`、
   XGS 等），避免多个弹窗叠加。

没有索引也能用：`airport_icao=` 为空，但会给出最近机场和距离
（`nearest_airport` / `nearest_airport_dist_km`），只是没有跑道示意图和接地区距离。

## 日志与字段

每次着陆一个块：

```
# ==== LandingReport v1.11 record begin ====
airport_icao=ZSNJ
runway_id=07
sink_rate_fpm=-88
sink_rate_50ft_fpm=-695
g_peak=1.11
touchdown_zone_m=624
score=92.0
grade=GOOD LANDING
...
# ==== record end ====
```

弹跳/单轮回弹/擦碰事件跟在后面，格式为 `# ==== Event v1.11 begin ====`，23 个字段。

两个容易误读的字段：

- `sink_rate_fpm`：接地前最后 80 ms 的平均垂直速度，**评分用这个**。
- `sink_rate_50ft_fpm`：穿过 15 m（约 50 ft）AGL 那一瞬的垂直速度。737 这类飞机从
  50 ft 才开始拉平，此刻 600–800 fpm 是正常的，**只记录、不参与评分**。

完整字段字典见 [`docs/LogSpec.txt`](docs/LogSpec.txt)。

## 评分

100 分起扣：下降率 30、峰值载荷 24、中线偏移 12、接地区 12、俯仰 10、滚转 6；
弹跳每次 −7（最多 −24），擦碰每次 −26（最多 −45），冲出跑道 −10。

`ideal` 取正常航班真实接地水平，`hard` 对齐波音检查门槛（737 约 600 fpm / 2.1 G），按机型类别取值：

| 类别 | 代表机型 | 下降率 ideal / hard (fpm) | G ideal / hard | 接地区 good → hard (m) |
|---|---|---|---|---|
| heavy | A330/A350/B747/B777/B787 | 150 / 700 | 1.22 / 2.10 | 650 / 1300 |
| narrow | A320 系、B737 | 140 / 620 | 1.20 / 2.00 | 550 / 1150 |
| regional | CRJ、E-Jet、ATR | 135 / 620 | 1.18 / 1.95 | 520 / 1100 |
| bizjet | Citation、Global、Gulfstream | 120 / 580 | 1.15 / 1.85 | 480 / 1000 |
| ga | C172、PA-28、DA40 | 180 / 800 | 1.25 / 2.20 | 550 / 1300 |

瞄准点在 2400 m 及以上跑道为 400 m、1200~2400 m 为 300 m（MH 5001 / ICAO），737 落在 550 m 以内都算正常、不扣分；超过才开始扣，1150 m 才扣满。

等级：≥96 `SMOOTH`、≥86 `GOOD`、≥74 `ACCEPTABLE`、≥62 `FIRM`、≥46 `HARD`，再低为
`CRASH`。机型类别先看 ICAO 代码，取不到时按最大着陆重量分档。

## 弹跳判据

离地状态是**量出来的**，不是猜的：把每个机轮的法向载荷（`tire_vertical_force_n_mtr`）加起来，
除以当前全重。压在地上约 1.0，真离地才掉到 0；减震支柱压缩/回弹只改变数值、不会归零。
只要轮子上还有载荷就强制按"在地面"处理，`on_ground` 标志抖一下不算离地；载荷比例低于
`wheel_load_off`（5%）并持续 `wheel_off_min`（0.10 s）才算离地。

同时满足以下条件才算同一次着陆的弹跳：

| 条件 | 取值 |
|---|---|
| 距上次接地时间 | ≤ 35 s |
| 空中时间 | 0.30 – 10 s |
| 离地峰值 | ≤ 8 m |
| 机轮确实卸载 | 是（有载荷数据时） |

机模不提供载荷数据时退回几何判据：相对滚动姿态抬升 ≥ 0.25 m **且**再次接地下降率
≥ 100 fpm（或抬升 ≥ 0.45 m 兜底）。抬升是相对接地后正常滚动姿态算的（地面帧上慢滤波跟踪），
因为 `y_agl` 量的是机身参考点，737 正常滑跑时它本身就约 0.6 m。被筛掉的候选会写进
`FlyWithLua_Debug.txt`（`bounce? ignored rise=... air=... vs=... load=...`），不计数。

只有一侧主起落架卸载（低于 4% 全重、持续 ≥ 0.10 s）而其他轮子仍压着地面时，记
`GEAR_REBOUND` 事件：`gear_rebound_count` +1，不算弹跳、不扣分——过载项只用接地后
`g_score_window`（0.5 s）内的峰值。

## 配置

全部在脚本顶部的 `cfg` 表里：

| 键 | 默认 | 含义 |
|---|---|---|
| `popup_seconds` | 55 | 弹窗停留（模拟秒） |
| `panel_w` / `panel_h` | 520 / 404 | 1080p 下面板尺寸 |
| `anchor_x` / `anchor_y` | 0.0 / 0.0 | 0=左/下，1=右/上 |
| `bg_alpha` | 0.55 | 背景不透明度 |
| `save_txt` | true | 写 `Output/LandingReport.txt` |
| `save_csv` | false | 同时写 CSV |
| `bounce_window` | 35 | 同一次着陆的时间窗 |
| `bounce_airtime` | 10.0 | 弹跳最大空中时间 |
| `bounce_agl` | 8.0 | 弹跳最大离地峰值（m） |
| `wheel_load_off` | 0.05 | 机轮载荷/全重低于此值算离地 |
| `wheel_off_min` | 0.10 | 离地需持续的时间（s） |
| `bounce_rise` | 0.25 | 相对滚动姿态的最小抬升（m），仅兜底 |
| `bounce_vs` | 100 | 再次接地的最小下降率（fpm），仅兜底 |
| `bounce_airmin` | 0.30 | 弹跳最小空中时间 |
| `g_score_window` | 0.50 | 评分只用接地后这段时间的过载（s） |
| `touch_min_airtime` | 0.40 | 生成新报告的最小离地时间 |

## 开发与测试

不需要装 Lua，测试用 [lupa](https://pypi.org/project/lupa/) 模拟 FlyWithLua API：

```
pip install lupa
python tests/test_landingreport.py
```

九个离线场景（保存、丢弃、KEEP、弹跳、起飞擦尾、评分回归、接触点过滤、落偏、C172
带油门落地），绘图调用做严格类型检查。测试用 `tests/testdata` 里的 ZSNJ 两行索引；
要跑完整索引，把环境变量 `LR_INDEX_DIR` 指向真实的 `Scripts` 目录。

不启动 X-Plane 重画面板：

```
pip install lupa pillow
python tools/render_panel.py
```

## 兼容性与限制

- X-Plane 11/12 + FlyWithLua NG 2.7+；Lua 本身跨平台，主要在 Windows 上验证。
- `local_vy` 的符号在飞行中自动校准，兼容不同 local 坐标约定；离线验证通过，Zibo 737
  等第三方机模尚未在真机复测。
- 不同机模的 `misc/contact` 索引不同，起落架几何过滤按默认/Zibo 类起落架调过，特殊
  起落架可能需要微调。
- 评分是训练参考，不是飞行标准工具。

## 许可证

GNU GPL v3.0 或更高版本，见 [LICENSE](LICENSE)。跑道索引由用户本机 X-Plane 数据生成，不包含在本仓库中。
