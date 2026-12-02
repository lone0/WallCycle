# WallCycle — Cross-Platform Desktop Wallpaper Manager + OpenGL 3.3 Shader Engine (Lazarus / FPC)


https://github.com/user-attachments/assets/75315b4a-9389-4e44-b50f-3c20facc01c6


Native desktop application written in **Object Pascal (Free Pascal 3.2+ / Lazarus 3.x)** to run an automatic wallpaper slideshow from local folders and **WallHaven.cc**, featuring a **60 FPS OpenGL 3.3 Core GLSL Shader Transition Engine**, a **real-time Date & Time overlay**, **multi-monitor support**, **Smart Pause**, **Favorites & Blacklist**, and a **perceived-luminance filter (ITU-R BT.709)** to protect desktop icon readability.


This project is partially coded using Goggle Studio AI Gemini (Shaders and OpenGL code)

## Key Features

1. **OpenGL 3.3 Core GPU Shader Engine + Classic OS Backend Fallback**:
   - Dedicated background OpenGL 3.3 render thread (`uLiveWallpaper.pas`, `uShaderEngine.pas`) driving a **Wayland `zwlr_layer_shell_v1` BACKGROUND layer** (`uWaylandLayer.pas`, EGL + non-variadic `wl_proxy_marshal_array*`, compatible with **GTK2 / Qt5 / Qt6** main-thread LCL UI) and **Windows `WorkerW`** (`uWinWallpaper.pas`).
   - All **15 GLSL `#version 330 core` shaders** are embedded directly inside `uShaderEngine.pas` (with optional external `shaders/` folder overrides): **Crossfade**, **Wipe**, **Slide Left**, **Slide Right**, **Expand from Center**, **Film Burn**, **Natural Wave**, **Rain Melt**, **Ink Dissolve**, **Prism Wipe**, **Earthquake Collapse**, **Puzzle Build**, **Kaleido Prism**, **Bioluminescent Spores**, and **Shattered Glass** (customizable via a per-effect checklist supporting immediate switch, fixed single effect, sequential cycle, or **Randomize**).
   - Automatic transparent fallback to classic OS backends (`gsettings`, `qdbus`, `xfconf-query`, `awww`, `swww`, `hyprpaper`, `swaymsg`, `feh`, `nitrogen`, `SystemParametersInfoW`) whenever `zwlr_layer_shell_v1` or OpenGL 3.3 is unavailable (e.g., GNOME Wayland without the companion extension, or X11) or unchecked in **System & Logs**.
2. **Multi-Folder Slideshow, Real History & Multi-Monitor Support**:
   - Mix multiple local folders and WallHaven.cc feeds; navigate exact **Previous Wallpaper** history.
   - **Primary (Mirror)**, **Per-Monitor (Distinct)**, and **Span All Displays** modes with aspect-ratio cover fit and real-time **Date & Time overlay** rendered cleanly before GPU texture upload.
3. **Smart Pause, Favorites, Blacklist & Luminance Filter (ITU-R BT.709)**:
   - Automatic Smart Pause on fullscreen games/apps or battery power; permanent `wh:<id>` & path blacklist; one-click Favorites copy; pixel-level + left 24% icon-zone darkness filter.
4. **Tray Icon, Single Instance & CLI Flags (`TUniqueInstance`)**:
   - CLI control via `--next`, `--previous`, `--pause`, `--resume`, `--toggle-pause`, `--favorite`, `--blacklist`, `--apply`, `--fetch`, `--info`, `--show`, `--minimized`, `--quit`.
5. **Native Windows Screensaver (`WallCycle.scr`)**:
   - Full support for Windows screensaver switches (`/s` fullscreen, `/p <HWND>` mini-monitor preview, `/c` dedicated settings dialog) reusing your configured sources, all 15 OpenGL 3.3 shaders, real-time clock/date overlay, luminance filter, and blacklist without touching your desktop wallpaper settings.


https://github.com/user-attachments/assets/9e37effa-c845-46a4-9ab8-65b7ffe840bf


Other transition not covered on desktop recording

## Windows Screensaver (`WallCycle.scr`)

The Windows Inno Setup installer deploys `WallCycle.scr` alongside `WallCycle.exe` and offers an optional task to register WallCycle as your active Windows screensaver.

- **Manual installation**: Copy or rename `WallCycle.exe` to `WallCycle.scr`, then right-click `WallCycle.scr` and choose **Install** (or copy it into `C:\Windows\System32`).
- **Dedicated Screensaver Timer (`/c`)**: Clicking **Settings** in Windows Screen Saver Settings opens a compact dialog that configures **only** the screensaver image-change interval in seconds (`screensaverIntervalSeconds`), leaving all desktop wallpaper settings intact.
- **Quick test from terminal**: Run `WallCycle.exe /s` (or `WallCycle.exe --screensaver`) to preview fullscreen mode, or `WallCycle.exe /c` to open the screensaver timer dialog.

## Tested Environments (Full Transitions)

- **Linux**: **Umbriel**, **Niri**, **KDE Plasma**, **Budgie**, **COSMIC**
- **Windows**: **Windows 10 / 11**
- **GNOME / Ubuntu (Mutter Wayland)**:
  - **Without extension**: native single-shot GNOME `gsettings` crossfade fallback (Mutter does not implement `zwlr_layer_shell_v1`).
  - **With bundled GNOME Shell Extension** (`gnome-extension/wallcycle@nightranger73.github.io`): **full 60 FPS OpenGL 3.3 GLSL shader transitions** via Mutter `xdg_toplevel` layered directly above `Main.layoutManager._backgroundGroup` inside `global.window_group`.

## Full OpenGL Shaders on GNOME / Ubuntu (Mutter Wayland)

GNOME Mutter intentionally omits the `zwlr_layer_shell_v1` Wayland protocol. To unlock all **15 OpenGL 3.3 GLSL shaders** on GNOME 45–51, install and enable the bundled companion GNOME Shell extension:

1. **Copy the extension folder**:
```bash
mkdir -p ~/.local/share/gnome-shell/extensions
cp -r gnome-extension/wallcycle@nightranger73.github.io ~/.local/share/gnome-shell/extensions/
```

2. **Log out and log back in** — this step is **required on Wayland before enabling** because GNOME Shell only scans `~/.local/share/gnome-shell/extensions/` at session startup (otherwise `gnome-extensions enable` reports that the extension does not exist).

3. **Enable the extension** and restart WallCycle with **OpenGL 3.3 Live Engine** checked:
```bash
gnome-extensions enable wallcycle@nightranger73.github.io
```

WallCycle automatically checks `gnome-extensions` at startup:
- If `wallcycle@nightranger73.github.io` is enabled, it attaches its OpenGL 3.3 surface behind desktop icons and hides it from the GNOME Overview.
- If `wallcycle@nightranger73.github.io` is installed but disabled—or if third-party video-only wallpaper extensions such as **Hanabi** (`hanabi-extension@jeffshee.github.io`) or **Hidamari** (`hidamari@jeffshee.github.io`) are detected—WallCycle logs the detected status in **System & Logs** and falls back cleanly to GNOME's native crossfade until the WallCycle extension is enabled.

## Building

### Lazarus Prerequisites
- Install **UniqueInstance** (`uniqueinstance_package`) via *Package -> Online Package Manager (OPM)* in Lazarus.

### From Lazarus IDE or Terminal (`lazbuild`)
```bash
# Linux (GTK2 / Qt5 / Qt6)
lazbuild --build-mode=Release WallCycle.lpi

# Windows
lazbuild --build-mode=Release WallCycle.lpi
```

### Runtime Dependencies (Linux & Windows)
- **OpenGL Live Engine on Wayland**: `libwayland-client0`, `libwayland-egl1`, `libegl1` (dynamically loaded via `dynlibs` only when `WAYLAND_DISPLAY` is active).
- **HTTPS for WallHaven**: `curl` (`curl.exe` is built into Windows 10/11).
- **Fallback compositor backend**: `gsettings`, `qdbus6`/`qdbus`, `xfconf-query`, `awww`, `hyprpaper`, `swaymsg`, `feh`.

## Building & Running on ARM / Raspberry Pi

WallCycle compiles cleanly on ARM Linux without x86-specific flags (`WallCycle.lpi` targets `lib/$(TargetCPU)-$(TargetOS)` and `uWaylandLayer.pas` uses non-variadic `wl_proxy_marshal_array*` calls that are ABI-safe on `aarch64`).

### Architecture & Packaging Notes
- **64-bit ARM (`aarch64` — Raspberry Pi 3 / 4 / 5 with 64-bit OS)**: Supported directly. On **Arch Linux ARM / Manjaro ARM**, the `PKGBUILD` already declares `arch=('x86_64' 'aarch64')` and builds with `fpc`, `lazarus-qt6`, and `qt6pas` via `makepkg -si`.
- **32-bit ARM (`armv7h`)**: Add `'armv7h'` to `arch=()` in `PKGBUILD`, or compile directly with `lazbuild`.
- **Raspberry Pi OS 64-bit (Debian-based)**: Install `fpc lazarus lcl-qt5 libqt5pas-dev git` (or `lcl-gtk2`), build `uniqueinstance_package.lpk`, then run `lazbuild --widgetset=qt5 --build-mode=Release -B WallCycle.lpi`.
- **Low-RAM boards (1–2 GB)**: Keep swap enabled during compilation, as FPC Release smart-linking (`-O3` / `-XX`) can briefly spike memory usage.

### GPU & OpenGL 3.3 Behavior on Raspberry Pi
- **Raspberry Pi 4 / 5 (Mesa `v3d`)**: VideoCore VI/VII exposes up to **OpenGL 3.1** natively (not OpenGL 3.3 Core). By default, WallCycle detects this cleanly at startup and falls back automatically to the classic desktop backend (`awww`, `swww`, `gsettings`, `feh`, etc.).
- **Testing GLSL Shaders on Pi 4 / 5 (Wayland `labwc`, `wayfire`, `sway`)**: Compositors that expose `zwlr_layer_shell_v1` (including Raspberry Pi OS's default `labwc`) can run the OpenGL shader engine via Mesa's version override:
```bash
MESA_GL_VERSION_OVERRIDE=3.3 wallcycle
```
- **Raspberry Pi 3 and older (Mesa `vc4`)**: Limited to OpenGL 2.1; use a classic OS wallpaper backend (you can uncheck **OpenGL 3.3 Live Engine** in **System & Logs** to skip OpenGL probing at startup).
