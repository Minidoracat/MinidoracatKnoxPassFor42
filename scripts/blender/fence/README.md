# 圍欄（fence）資產

和各款 Knox Pass 大門同款的圍欄：單格靜態 3D spriteModel（不標 Translucent，烤進 chunk 貼圖），柱子是 5 個板＋柱變體的切換（不做獨立柱物件與原版 `corner`）。數值都在 `spec.py`，其他腳本只讀它；平面前後位置由常數 `PLANE_Y`（目前 `0.57`，格緣 0.5 外移 0.07）單點控制。
遊戲端的格位、tile、entity 與 16 語名稱（含 `Moveables.json` 的 `Knox_Pass_Fence`）由 `scripts/build_fences.py` 讀這裡的 `manifest.json` 產生，再由 `scripts/build_barrier_tiles.py` 併進 MOD 的單一 `.pack` / `.tiles` / `spriteModels.txt`。

外觀 `LOOKS` 順序（不可變）：A 鐵網、B 鋼板、C 鐵欄杆、D 木板、E 中世紀厚木、F 工業黃、G 帶刺鐵絲網、ABlack 黑色鐵網。組索引＝`外觀序 × 4 + 帶刺 × 2 + (樓層 − 1)`，共 32 組，每組佔 16 格（0–4 N 變體、5–9 W 變體、10 N 佔位、11 W 佔位、12–15 空）。

## 重建

改完 `spec.py` 的 `PLANE_Y` 或任何幾何後，在 repo 根目錄用一行指令重建全部 32 組資產與 MOD 並驗證：

```bash
python scripts/blender/fence/rebuild_all.py
```

分步手動重建（在這個資料夾執行，`B="C:/Program Files/Blender Foundation/Blender 5.2/blender.exe"`）：

```bash
python spec.py                                                                        # 印 spec ok
"$B" -b --factory-startup --python build_fence.py -- all                              # 140 個 export/*.glb（原型加 -- proto）
"$B" -b --factory-startup --python verify_fence.py -- all                             # export/verify.txt 結尾 ALL OK
"$B" -b --factory-startup --python render_fence_assets.py -- all cells icons check     # 80 張 2D 圖、32 張圖示、32 張檢查圖
python assemble.py --all                                                              # 32 張 icons/*.png、manifest.json、temp/fence-proto/check_all.png
```

之後在 repo 根目錄跑 `uv run scripts/build_barrier_tiles.py`，再跑 `uv run scripts/build_barrier_tiles.py --check`。

## 產物

| 檔案 | 內容 |
|---|---|
| `export/MinidoracatKnoxPass_fence<樓層>_<外觀><R>_v<0..4>.glb` | 140 個靜態 3D 模型（v0 單格 a 柱、v1 單格兩端柱、v2 兩格左半 a 柱、v3 兩格右半無柱、v4 兩格右半 b 柱）；ABlack 共用 A 的 glb |
| `export/verify.txt` | 全部 140 個 glb 重載檢查結果、大小與三角形數 |
| `cells/<外觀><樓層><R>/<N\|W>/v<1\|0..4>.png` | 80 張 128×256 2D 圖：看得穿款（A／C／F／G）每組 N/W 各算 `v1`（32 張）；不透明款（B／D／E）1F 一般各算 v0–v4 給 cutaway（30 張），2F 與刺網版只額外算佔位 v1（18 張），cutaway 變體共用 1F 一般圖 |
| `icons/fence<樓層>_<外觀><r>.png` | 32 張 64×64 建造選單圖示 |
| `manifest.json` | 32 組 tileset、160 個 model script（ABlack 獨立掛黑色貼圖）、變體格位與 entity 資訊 |
| `../../temp/fence-proto/check_*.png` 與 `check_all.png` | 32 張「7 格直線＋L 轉角」檢查圖與 8×4 總表 |

## 要記得的事

- 貼圖沿用 `../slide/textures/`（A–D、F、G、ABlack）與 `../gate/textures/`（E），不新增貼圖檔；刺網 UV 指到同款圖集的 `hinge`（深鋼支架）與 `stone_cap`（線圈與刀片）。
- W 面和 N 面共用同一份 glb：兩者依 `PLANE_Y - 0.5` 同步平移（`spec.py face_transform`），W 面用 `rotate = (0, 90, 0)` 與 `translate = (-2 * PLANE_Y, 0, -(PLANE_Y - 0.5))` 映射到格的西緣，維持 a 端在北、b 端在南，並確保四向轉角端柱重合於 `(-PLANE_Y, -PLANE_Y)`；因幾何對 `y = PLANE_Y` 嚴格對稱，不需額外 W 面 glb。
- 柱子的水泥基座不超出柱面（`±FENCE_POST_HW`），避免圍欄蓋進大門端柱格時露出門扇底；刀片刺網使用整數 3 圈雙螺旋、每圈 6 段（每格約 340 三角形），在 `x = ±0.5` 無縫銜接。
- `gate/spec.py`、`slide/spec.py` 以路徑載入成 `S.G` 與 `S.SS`。
