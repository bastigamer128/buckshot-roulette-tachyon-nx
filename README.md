<p align="center">
  <img src="assets/banner.jpg" alt="Buckshot Roulette NX — Tachyon's Laboratory Switch Edition" width="100%" />
</p>

<h1 align="center">Buckshot Roulette NX — Tachyon's Laboratory</h1>

<p align="center">
  <strong>Builder personalizado y parches de rendimiento para ejecutar el mod <em>Tachyon's Laboratory (Uma Musume)</em> en Nintendo Switch</strong>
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
> **Aviso legal / Derechos de autor:** Este repositorio **NO incluye archivos del juego original ni del mod** (`.exe`, `.pck`, modelos, texturas ni voces). Necesitas tu propia copia legítima de *Buckshot Roulette* en Steam y descargar *Tachyon's Laboratory* directamente desde Nexus Mods.

---

## ¿Qué aporta este repositorio?

El port original **[HolyJoey/buckshot-roulette-nx](https://github.com/HolyJoey/buckshot-roulette-nx)** solo lee el `.pck` incrustado en `Buckshot Roulette.exe` e ignora los mods de carpeta suelta.  
Este proyecto extiende `tools/make_switch_pck.py` con la bandera `--mod-dir` para fusionar **[Tachyon's Laboratory](https://www.nexusmods.com/buckshotroulette/mods/6)** dentro del `.pck` de Switch y corregir los cuellos de botella de CPU/GPU en consola.

### Rendimiento medido en Nintendo Switch

| Configuración | Sin parches | Con este builder |
| :--- | :---: | :---: |
| **Reloj Stock (sin OC)** | ~11 FPS | **~20 FPS estables** |
| **Con Overclock** | ~16 FPS | **30 FPS estables** |

---

## Optimizaciones aplicadas automáticamente

| Archivo parchado | Problema original en Switch | Solución aplicada |
| :--- | :--- | :--- |
| `uma_springs.gd` | Solver `O(N²)` en GDScript puro consumía **~40–49 ms/frame** en CPU | Inicializa la pose en el primer frame y omite el recálculo por frame |
| `env_patch.gd` / `env_ambient.gd` | **23 luces activas** a la vez en las 3 habitaciones y **6 con sombras** | Desactiva sombras extra en `TLabLights` y oculta luces fuera del área de la cámara |
| `main_patch.gd` / `ending_dawn.gd` | Luces `OmniLight3D` / `DirectionalLight3D` adicionales con sombras | Desactiva `shadow_enabled` para evitar pasadas de cubemap por frame |
| `uma_rig.gd` / `cafe_kick.gd` | `uma_outline.gdshader` (`next_pass`) duplicaba los vértices de los personajes | Omite la segunda pasada de contorno |
| `grade.gd` | Reemplazaba `posterization` e impedía a `NxCompat.gd` fusionar filtros | Conserva la saturación y deja que `NxCompat.gd` fusione los `BackBufferCopy` |
| `catalyst_swirl.gdshader` | `pow()` con posible base negativa producía `NaN` en la GPU (`uam`/`deko3d`) | Reemplaza `pow(x, 2.0)` por `x * x` |
| `tachyon_lab/loader.gd` | Buscaba `tachyon_lab.pck` suelto junto al ejecutable | Carga los recursos directamente desde el `.pck` principal |
| `menu_patch.gd` | — | Añade `mod switch port v1.1 basti128` junto a la versión en el menú |

---

## Carátula personalizada para CardsNX

<table>
  <tr>
    <td width="240" align="center">
      <img src="assets/buckshot_tachyon_card.jpg" alt="Tarjeta CardsNX Buckshot Roulette x Tachyon's Laboratory" width="210" />
    </td>
    <td>
      <h3>Buckshot Roulette × Tachyon's Laboratory</h3>
      <p>Tarjeta vertical (<code>848×1264</code>, formato 2:3) incluida en <a href="assets/buckshot_tachyon_card.jpg"><code>assets/buckshot_tachyon_card.jpg</code></a>.</p>
      <p><strong>Instalación en CardsNX:</strong><br/>
      Copia el archivo a la siguiente ruta de tu microSD y selecciónalo como carátula del título:</p>
      <pre><code>sdmc:/config/CardsNX/my-pictures/buckshot_tachyon_card.jpg</code></pre>
    </td>
  </tr>
</table>

---

## Requisitos e Instalación

### Requisitos
- Nintendo Switch con CFW (**Atmosphère**).
- Copia original de **Buckshot Roulette** en [Steam](https://store.steampowered.com/app/2835570/Buckshot_Roulette/) (versión PC `2.2.x`).
- Mod **Tachyon's Laboratory** descargado desde [Nexus Mods](https://www.nexusmods.com/buckshotroulette/mods/6).
- Binario `buckshot_roulette.nro` desde los [Releases de buckshot-roulette-nx](https://github.com/HolyJoey/buckshot-roulette-nx/releases/latest) (o del [builder web](https://holyjoey.github.io/buckshot-roulette-nx/)).
- **Python 3** (y `Pillow` si usas `--icon-nro`).

### Construir el `.pck`

```powershell
python tools/make_switch_pck.py `
  "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe" `
  "out/buckshot_roulette.pck" `
  --mod-dir "RUTA_AL_MOD\Buckshot Roulette_windows" `
  --icon-nro "RUTA_A_TU\buckshot_roulette.nro"
```

### Copiar a la Switch
1. Copia `buckshot_roulette.nro` y `out/buckshot_roulette.pck` dentro de `sdmc:/switch/buckshot_roulette/`.
2. *(Opcional)* Copia `assets/buckshot_tachyon_card.jpg` a `sdmc:/config/CardsNX/my-pictures/`.
3. Abre el **Homebrew Menu manteniendo `R` sobre cualquier juego** (no en modo Applet) e inicia **Buckshot Roulette**.

> [!TIP]
> En la primera ejecución mostrará *"Preparing shaders"* durante ~2 minutos. Si quieres ganar aún más margen sin overclock, pulsa **`+` → GRAPHICS** y baja **3D render scale** a `70 %`–`80 %` o activa **Dynamic resolution**.

---

<details>
<summary><strong>Estructura del repositorio</strong></summary>

```text
buckshot-roulette-tachyon-nx/
├── assets/
│   ├── banner.jpg                  # Banner del repositorio
│   └── buckshot_tachyon_card.jpg   # Carátula vertical para CardsNX
├── patch/
│   ├── nx/                         # Scripts del port Switch (NxMenu, NxCompat, etc.)
│   └── steam_stub/                 # Stub de Steam y red UDP para Switch
├── tools/
│   ├── make_switch_pck.py          # Builder modificado con soporte --mod-dir y parches
│   ├── pcklib.py                   # Lector/escritor de paquetes Godot 4
│   └── nro_icon.py                 # Inyector de ícono para el .nro
├── LICENSES/                       # Licencias de terceros (Godot, deko3d, libnx, uam)
├── LICENSE.md                      # Licencia GPL-3.0-or-later
└── README.md
```

</details>

---

## Créditos y Licencias

- **Buckshot Roulette:** © [Mike Klubnika](https://store.steampowered.com/app/2835570/Buckshot_Roulette/)
- **Port a Nintendo Switch (`buckshot-roulette-nx`):** [HolyJoey](https://github.com/HolyJoey/buckshot-roulette-nx) — Licenciado bajo **GPL-3.0-or-later** ([LICENSE.md](LICENSE.md) · [LICENSES/](LICENSES/)).
- **Mod *Tachyon's Laboratory*:** [PetracoreProxy en Nexus Mods](https://www.nexusmods.com/buckshotroulette/mods/6)
- **Soporte `--mod-dir`, parches de rendimiento en Switch y arte CardsNX:** `basti128`
