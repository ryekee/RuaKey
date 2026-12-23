# RuaKey 美术资源

`artwork/` 保存项目使用的源文件。已生成的 App 和官网资源随源码保存，日常编译无需重绘图标。

| 用途 | 输入 | 更新方法 |
| --- | --- | --- |
| 设计规范 | [DESIGN.md](DESIGN.md)、[tokens.css](tokens.css) | 与 `RuaKey/UI/Theme/` 同步维护 |
| 品牌与键帽 | `icon/pixel-r.svg`、`icon/keycap-*.png` | 用 librsvg 和 `node scripts/render-brand.mjs` 将像素 R 印在三款空白键帽上，再执行 `python3 site/build.py` |
| 备用图标 | `icon/*.origin.png`、`icon/ruakey-appicon-typeR.png` | `python3 scripts/process-app-icon-alternates.py`，需要 Pillow。只更新 3D 时使用 `--only-3d` |
| 界面和图表图标 | `icons/art.json` | 先执行 `python3 artwork/icons/export.py`，再执行 `python3 artwork/icons/motion.py` |
| 白柴 | `shiba/shibaCompanionCartoonPoses.png` | XcodeGen 直接打包此图。模型和离线运行库的生成指令见 `shiba/` 内脚本 |
| 官网 | `fonts/DepartureMono-Regular.otf`、`gif/cat2.gif` | `python3 site/build.py`。字体许可见 `RuaKey/Resources/Licenses/DepartureMono-OFL.txt` |

图标清单按图集顺序保存，多个名字可共用同一格。静态图集使用 librsvg。动效采样另需 Chrome 和本地 Kubai Icons 的两套渲染脚本，默认从 `~/.agents/skills/kubai-icons` 读取，可通过 `KUBAI_ICONS_DIR` 和 `CHROME` 指定位置。渲染工具不打进 App。图标上游声明见 [icons/LICENSE](icons/LICENSE)。
