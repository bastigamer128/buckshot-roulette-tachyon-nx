# Buckshot Roulette NX — Tachyon's Laboratory Patch

Builder modificado de **[HolyJoey/buckshot-roulette-nx](https://github.com/HolyJoey/buckshot-roulette-nx)** para integrar el mod **[Tachyon's Laboratory (Uma Musume Reskin)](https://www.nexusmods.com/buckshotroulette/mods/6)** de **PetracoreProxy** en Nintendo Switch, junto con parches de rendimiento específicos para la consola y una carátula personalizada para **CardsNX**.

> **Aviso legal / Derechos de autor**
> Este repositorio **NO incluye archivos del juego original ni del mod** (`.exe`, `.pck`, modelos, texturas ni audio). Debes aportar tu propia copia legítima de *Buckshot Roulette* en Steam y descargar el mod directamente desde Nexus Mods.

---

## Qué hace este builder (`--mod-dir`)

1. **Fusión de paquetes (`.pck` + `override.cfg`):** incorpora los archivos de `tachyon_lab.pck` y `loader.gd` dentro de `buckshot_roulette.pck`, fusionando `[autoload]` sin sobrescribir la configuración de `deko3d`/GLES3 de Switch.
2. **Carga integrada en memoria:** parcha `tachyon_lab/loader.gd` para usar los recursos ya empaquetados sin requerir carpetas externas.
3. **Fix de shader para Switch (`catalyst_swirl.gdshader`):** reemplaza `pow(..., 2.0)` de posible base negativa por multiplicación directa para evitar `NaN` en la GPU de Switch (`uam`/`deko3d`).
4. **Optimizaciones de rendimiento en Switch:**
   - **`uma_springs.gd`:** inicializa los huesos secundarios en el primer frame y omite el solver `O(N²)` por frame (principal cuello de botella en CPU: ~40–49 ms/frame menos).
   - **Luces y sombras (`env_patch.gd`, `env_ambient.gd`, `main_patch.gd`, `ending_dawn.gd`):** desactiva sombras extra en luces añadidas por el mod y oculta las luces de las habitaciones donde no está la cámara.
   - **Doble pasada (`uma_rig.gd`, `cafe_kick.gd`):** desactiva `uma_outline.gdshader` (`next_pass`) para reducir a la mitad los vértices y *draw calls* de los personajes.
   - **Post-procesado (`grade.gd`):** permite que `NxCompat.gd` fusione `vignette` + `posterization` en un solo `BackBufferCopy`.
5. **Etiqueta en el menú (`menu_patch.gd`):** muestra `mod switch port v1.1 basti128` junto a la versión del mod en el menú principal.

*(Medido en Nintendo Switch: de ~11 FPS sin overclock pasa a ~20 FPS estables sin overclock y 30 FPS estables con overclock).*

---

## Requisitos

- Nintendo Switch con CFW (Atmosphère).
- Copia original de **Buckshot Roulette** en Steam (versión PC 2.2.x).
- El mod **Tachyon's Laboratory** descargado desde [Nexus Mods](https://www.nexusmods.com/buckshotroulette/mods/6) y extraído en una carpeta.
- El binario `buckshot_roulette.nro` desde los [Releases de buckshot-roulette-nx](https://github.com/HolyJoey/buckshot-roulette-nx/releases/latest) (o generado con su [builder web](https://holyjoey.github.io/buckshot-roulette-nx/)).
- **Python 3** (y `Pillow` si usas `--icon-nro`).

---

## Uso

Ejecuta `tools/make_switch_pck.py` apuntando a tu `Buckshot Roulette.exe` de Steam y a la carpeta extraída del mod (`Buckshot Roulette_windows`):

```powershell
python tools/make_switch_pck.py `
  "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe" `
  "out/buckshot_roulette.pck" `
  --mod-dir "RUTA_AL_MOD\Buckshot Roulette_windows" `
  --icon-nro "RUTA_A_TU\buckshot_roulette.nro"
```

### Instalación en la Switch
1. Copia `buckshot_roulette.nro` y `out/buckshot_roulette.pck` a `sdmc:/switch/buckshot_roulette/`.
2. *(Opcional)* Para usar la carátula personalizada en **CardsNX**, copia [assets/buckshot_tachyon_card.jpg](assets/buckshot_tachyon_card.jpg) a `sdmc:/config/CardsNX/my-pictures/`.
3. Abre el **Homebrew Menu manteniendo `R` sobre cualquier juego** (para evitar el modo Applet y disponer de toda la RAM) e inicia **Buckshot Roulette**.

---

## Créditos y Licencias

- **Buckshot Roulette:** © [Mike Klubnika](https://store.steampowered.com/app/2835570/Buckshot_Roulette/)
- **Port a Nintendo Switch (`buckshot-roulette-nx`):** [HolyJoey](https://github.com/HolyJoey/buckshot-roulette-nx) — Licenciado bajo **GPL-3.0-or-later** (ver [LICENSE.md](LICENSE.md) y [LICENSES/](LICENSES/)).
- **Mod *Tachyon's Laboratory*:** [PetracoreProxy en Nexus Mods](https://www.nexusmods.com/buckshotroulette/mods/6)
- **Adaptación `--mod-dir`, parches de rendimiento en Switch y tarjeta CardsNX:** `basti128`
