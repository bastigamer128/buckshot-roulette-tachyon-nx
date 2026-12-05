<p align="center">
  <img src="assets/banner.jpg" alt="Buckshot Roulette NX — Tachyon's Laboratory Switch Edition" width="100%" />
</p>

<h1 align="center">Buckshot Roulette NX — Tachyon's Laboratory</h1>

<p align="center">
  <strong>Custom Switch PCK builder &amp; performance patches to run the <em>Tachyon's Laboratory (Uma Musume)</em> mod on Nintendo Switch</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Platform-Nintendo%20Switch%20(CFW)-E60012?style=for-the-badge&logo=nintendoswitch&logoColor=white" alt="Nintendo Switch" />
  <img src="https://img.shields.io/badge/Engine-Godot%204.1.1%20(deko3d)-478CBF?style=for-the-badge&logo=godotengine&logoColor=white" alt="Godot 4.1.1" />
  <img src="https://img.shields.io/badge/Mod-Tachyon's%20Lab%20v1.1.0-FF4FA3?style=for-the-badge" alt="Tachyon's Laboratory" />
  <img src="https://img.shields.io/badge/FPS-20%20Stock%20%7C%2030%20OC-2EA043?style=for-the-badge" alt="FPS" />
  <img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue?style=for-the-badge" alt="GPL-3.0-or-later" />
</p>

---

> [!IMPORTANT]
> **Legal / Copyright Notice:** This repository **does NOT include any original game or mod files** (`.exe`, `.pck`, models, textures, or voice lines). You must own a legitimate Steam copy of *Buckshot Roulette* and download *Tachyon's Laboratory* directly from Nexus Mods.

---

## What does this repository do?

The upstream Switch port **[HolyJoey/buckshot-roulette-nx](https://github.com/HolyJoey/buckshot-roulette-nx)** only reads the `.pck` embedded inside `Buckshot Roulette.exe` and ignores loose-folder PC mods.  
This project extends `tools/make_switch_pck.py` with a `--mod-dir` flag to merge **[Tachyon's Laboratory](https://www.nexusmods.com/buckshotroulette/mods/6)** into the Switch `.pck` and fix the CPU/GPU bottlenecks encountered on Switch hardware.

### Measured Performance on Nintendo Switch

| Configuration | Unpatched | With this builder |
| :--- | :---: | :---: |
| **Stock Clocks (no OC)** | ~11 FPS | **~20 FPS stable** |
| **Overclocked** | ~16 FPS | **30 FPS stable** |

---

## Automatic Switch Optimizations

| Patched file | Root cause on Switch | Applied fix |
| :--- | :--- | :--- |
| `uma_springs.gd` | Pure-GDScript `O(N²)` bone solver took **~40–49 ms/frame** on CPU | Initializes spring rest poses on the first frame and skips per-frame simulation |
| `env_patch.gd` / `env_ambient.gd` | **23 active lights** across all 3 rooms at once and **6 shadow maps** | Disables extra shadows on `TLabLights` and culls lights outside the camera's current room |
| `main_patch.gd` / `ending_dawn.gd` | Additional `OmniLight3D` / `DirectionalLight3D` shadow casters | Disables `shadow_enabled` to avoid expensive per-frame cubemap/shadow passes |
| `uma_rig.gd` / `cafe_kick.gd` | `uma_outline.gdshader` (`next_pass`) doubled character vertex/draw-call cost | Skips the second inverted-hull outline pass |
| `grade.gd` | Replaced `posterization`, preventing `NxCompat.gd` from merging filters | Keeps environment saturation and lets `NxCompat.gd` merge `BackBufferCopy` passes |
| `catalyst_swirl.gdshader` | `pow()` with a possibly negative base returned `NaN` on Switch (`uam`/`deko3d`) | Replaces `pow(x, 2.0)` with `x * x` |
| `tachyon_lab/loader.gd` | Looked for a loose `tachyon_lab.pck` next to the executable | Loads mod assets directly from the merged main `.pck` |
| `menu_patch.gd` | — | Appends `mod switch port v1.1 basti128` next to the mod version in the main menu |

---

## Requirements & Setup

### Requirements
- Nintendo Switch running CFW (**Atmosphère**).
- A legitimate Steam copy of **Buckshot Roulette** ([Steam](https://store.steampowered.com/app/2835570/Buckshot_Roulette/), PC version `2.2.x`).
- The **Tachyon's Laboratory** mod downloaded from [Nexus Mods](https://www.nexusmods.com/buckshotroulette/mods/6) and extracted.
- The `buckshot_roulette.nro` binary from [buckshot-roulette-nx Releases](https://github.com/HolyJoey/buckshot-roulette-nx/releases/latest) (or generated via its [web builder](https://holyjoey.github.io/buckshot-roulette-nx/)).
- **Python 3** (and `Pillow` if using `--icon-nro`).

### Building the `.pck`

**Easiest way (Web Builder — no installation required):**
Open the **[Web Builder](https://bastigamer128.github.io/buckshot-roulette-tachyon-nx/)** in your browser, select `Buckshot Roulette.exe` and your extracted `Buckshot Roulette_windows` mod folder, and download your Switch `.pck` (or full `.zip` if you also pick `buckshot_roulette.nro`). Everything runs locally in your browser; nothing is uploaded.

**Offline script (Windows):**
1. Double-click `build_mod_pack.bat` (or drag and drop your extracted `Buckshot Roulette_windows` mod folder onto it).
2. It auto-detects your Steam `Buckshot Roulette.exe` (and `buckshot_roulette.nro` if placed in `out/` or next to the `.bat`) and outputs `out/buckshot_roulette.pck`.

**Manual command (PowerShell / CLI):**

```powershell
python tools/make_switch_pck.py `
  "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe" `
  "out/buckshot_roulette.pck" `
  --mod-dir "PATH_TO_MOD\Buckshot Roulette_windows" `
  --icon-nro "PATH_TO_YOUR\buckshot_roulette.nro"
```

### Installing on Switch
1. Copy `buckshot_roulette.nro` and `out/buckshot_roulette.pck` to `sdmc:/switch/buckshot_roulette/`.
2. Open the **Homebrew Menu by holding `R` while launching any game** (avoid Applet mode so the game has full RAM access) and launch **Buckshot Roulette**.

> [!TIP]
> The first launch will show *"Preparing shaders"* for ~2 minutes. For extra headroom without overclocking, press **`+` → GRAPHICS** and lower **3D render scale** to `70 %`–`80 %` or enable **Dynamic resolution**.

---

<details>
<summary><strong>Repository Structure</strong></summary>

```text
buckshot-roulette-tachyon-nx/
├── assets/
│   └── banner.jpg                  # Repository hero banner
├── docs/                           # GitHub Pages web builder (index.html, app.js, manifest.json)
├── patch/
│   ├── nx/                         # Switch port scripts (NxMenu, NxCompat, etc.)
│   └── steam_stub/                 # Offline Steam stub & UDP networking for Switch
├── tools/
│   ├── make_switch_pck.py          # Modified builder with --mod-dir & Switch perf patches
│   ├── pcklib.py                   # Godot 4 PCK reader/writer
│   └── nro_icon.py                 # NRO icon injector
├── build_mod_pack.bat              # One-click Windows pack builder
├── LICENSES/                       # Third-party licenses (Godot, deko3d, libnx, uam)
├── LICENSE.md                      # GPL-3.0-or-later license
└── README.md
```

</details>

---

## Special Thanks & Acknowledgements

This project only exists thanks to the incredible work of the original creators:

- **[HolyJoey](https://github.com/HolyJoey)** — For creating **[buckshot-roulette-nx](https://github.com/HolyJoey/buckshot-roulette-nx)** and its custom `deko3d` Godot 4.1.1 Switch renderer, making it possible to run *Buckshot Roulette* natively on the Nintendo Switch.
- **[PetracoreProxy](https://www.nexusmods.com/buckshotroulette/mods/6)** — For creating **[Tachyon's Laboratory](https://www.nexusmods.com/buckshotroulette/mods/6)**, an amazingly detailed *Uma Musume* total-conversion mod with custom models, animations, props, and Japanese voice acting.
- **[Mike Klubnika](https://store.steampowered.com/app/2835570/Buckshot_Roulette/)** — For creating **Buckshot Roulette**.

---

## License & Maintainer

- **Upstream Switch port (`buckshot-roulette-nx`):** Licensed under **GPL-3.0-or-later** ([LICENSE.md](LICENSE.md) · [LICENSES/](LICENSES/)).
- **`--mod-dir` integration & Switch performance patches:** `basti128` (built with assistance from Antigravity (AI))
