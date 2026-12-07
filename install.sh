#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_BIN="$HOME/.local/bin"
STATE_DIR="$HOME/.config/bigdatadesk"
LEGACY_STATE_DIR="$HOME/.config/glassdesk"
BACKUP_DIR="$HOME/.local/share/bigdatadesk/backup-initial"
MANIFEST_FILE="$STATE_DIR/install-manifest.json"
PLUGINS_DIR="$HOME/.local/share/plasma/wallpapers"
VIDEO_PLUGIN_ID="luisbocanegra.smart.video.wallpaper.reborn"

SKIP_DEPS=0
DO_UPDATE=0
DO_UNINSTALL=0
REFRESH_ICONS=0

for arg in "$@"; do
  case "$arg" in
    --skip-deps) SKIP_DEPS=1 ;;
    --update) DO_UPDATE=1 ;;
    --uninstall) DO_UNINSTALL=1 ;;
    --refresh-icons) REFRESH_ICONS=1 ;;
    -h|--help)
      cat <<EOF
Uso: ./install.sh [OPCIONES]

Instalador y actualizador idempotente de BigDataDesk para KDE Plasma 6.
Si ya está instalado, actualiza binarios, perfiles y reglas en su lugar sin duplicar entradas.

Opciones:
  --update          Ejecuta 'git pull --ff-only' antes de actualizar la instalación
  --skip-deps       Omite la instalación de dependencias con dnf/pacman
  --refresh-icons   Re-descarga los paquetes de iconos Neonyt-Dark-Icons y Sweet-Red
  --uninstall       Desinstala BigDataDesk y opcionalmente restaura el respaldo inicial
  -h, --help        Muestra esta ayuda
EOF
      exit 0
      ;;
    *)
      echo "Opción desconocida: $arg (usa --help)" >&2
      exit 1
      ;;
  esac
done

if [ "${EUID:-$(id -u)}" -eq 0 ]; then
  echo "No ejecutes este script como root ni con sudo; pedirá sudo solo cuando sea necesario." >&2
  exit 1
fi

log() { printf '\033[1;34m[BigDataDesk]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[Aviso]\033[0m %s\n' "$*" >&2; }

qdbus_cmd() {
  command -v qdbus-qt6 2>/dev/null || command -v qdbus6 2>/dev/null || command -v qdbus 2>/dev/null || true
}

resolve_video_dir() {
  local es_dir="$HOME/Vídeos/Fondos"
  local xdg_v=""
  if command -v xdg-user-dir >/dev/null 2>&1; then
    xdg_v="$(xdg-user-dir VIDEOS 2>/dev/null || true)"
  fi
  if [ -n "$xdg_v" ] && [ "$xdg_v" != "$HOME" ]; then
    local cand="$xdg_v/Fondos"
    if [ -d "$cand" ] || [ ! -d "$es_dir" ]; then
      printf '%s\n' "$cand"
      return
    fi
  fi
  if [ -d "$es_dir" ]; then
    printf '%s\n' "$es_dir"
  else
    printf '%s\n' "$HOME/Videos/Fondos"
  fi
}

stop_running_services() {
  systemctl --user stop glassdesk-tray-live.service 2>/dev/null || true
  systemctl --user stop bigdatadesk-tray-live.service 2>/dev/null || true
  pkill -x glassdesk-tray 2>/dev/null || true
  pkill -x bigdatadesk-tray 2>/dev/null || true
  if [ "${BIGDATADESK_KEEP_POPUP:-0}" != "1" ]; then
    pkill -f "/bin/glassdesk-popup$" 2>/dev/null || true
    pkill -f "/bin/bigdatadesk-popup$" 2>/dev/null || true
  fi
  rm -f "${XDG_RUNTIME_DIR:-/tmp}/glassdesk-tray.sock" "${XDG_RUNTIME_DIR:-/tmp}/bigdatadesk-tray.sock"
  sleep 0.2
}

cleanup_legacy_identities() {
  # Eliminar binarios, autostart y esquemas anteriores (GlassDesk / Omarchy) sin duplicar
  rm -f "$LOCAL_BIN/glassdesk" "$LOCAL_BIN/glassdesk-popup" "$LOCAL_BIN/glassdesk-tray"
  rm -f "$HOME/.config/autostart/glassdesk-tray.desktop"
  rm -f "$HOME/.local/share/color-schemes/Omarchy"*.colors "$HOME/.local/share/color-schemes/GlassDesk"*.colors
  rm -f "$HOME/.local/share/org.gnome.Ptyxis/palettes/Omarchy "*.palette "$HOME/.local/share/org.gnome.Ptyxis/palettes/GlassDesk "*.palette
  rm -f "$HOME/.local/share/konsole/GlassDesk.profile" "$HOME/.local/share/konsole/GlassDesk.colorscheme"

  if [ -d "$LEGACY_STATE_DIR" ] && [ -f "$LEGACY_STATE_DIR/state.json" ] && [ ! -f "$STATE_DIR/state.json" ]; then
    mkdir -p "$STATE_DIR"
    cp -f "$LEGACY_STATE_DIR/state.json" "$STATE_DIR/state.json"
  fi
  rm -rf "$LEGACY_STATE_DIR"

  if [ -f "$HOME/.config/kwinrulesrc" ]; then
    python3 - <<'PY'
import configparser, os
path = os.path.expanduser("~/.config/kwinrulesrc")
cp = configparser.ConfigParser(interpolation=None)
cp.optionxform = str
cp.read(path, encoding="utf-8")
changed = False
if cp.has_section("glassdesk-kde-apps"):
    cp.remove_section("glassdesk-kde-apps")
    changed = True
if cp.has_section("General"):
    raw = cp.get("General", "Order", fallback="") or cp.get("General", "rules", fallback="")
    rules = [r.strip() for r in raw.split(",") if r.strip() and r.strip() != "glassdesk-kde-apps"]
    cp.set("General", "count", str(len(rules)))
    cp.set("General", "rules", ",".join(rules))
    cp.set("General", "Order", ",".join(rules))
    changed = True
if changed:
    with open(path, "w", encoding="utf-8") as f:
        cp.write(f, space_around_delimiters=False)
PY
  fi
}

do_uninstall() {
  log "Deteniendo procesos activos..."
  stop_running_services

  log "Eliminando binarios y autostart..."
  rm -f "$LOCAL_BIN/bigdatadesk" "$LOCAL_BIN/bigdatadesk-popup" "$LOCAL_BIN/bigdatadesk-tray"
  rm -f "$HOME/.config/autostart/bigdatadesk-tray.desktop"
  rm -f "$HOME/.local/share/applications/bigdatadesk.desktop"
  rm -f "$HOME/.local/share/color-schemes/BigDataDesk"*.colors
  rm -f "$HOME/.local/share/org.gnome.Ptyxis/palettes/BigDataDesk "*.palette
  rm -f "$HOME/.local/share/konsole/BigDataDesk.profile" "$HOME/.local/share/konsole/BigDataDesk.colorscheme"
  cleanup_legacy_identities

  if [ -f "$HOME/.config/kwinrulesrc" ]; then
    python3 - <<'PY'
import configparser, os
path = os.path.expanduser("~/.config/kwinrulesrc")
cp = configparser.ConfigParser(interpolation=None)
cp.optionxform = str
cp.read(path, encoding="utf-8")
if cp.has_section("bigdatadesk-kde-apps"):
    cp.remove_section("bigdatadesk-kde-apps")
if cp.has_section("General"):
    raw = cp.get("General", "Order", fallback="") or cp.get("General", "rules", fallback="")
    rules = [r.strip() for r in raw.split(",") if r.strip() and r.strip() != "bigdatadesk-kde-apps"]
    cp.set("General", "count", str(len(rules)))
    cp.set("General", "rules", ",".join(rules))
    cp.set("General", "Order", ",".join(rules))
with open(path, "w", encoding="utf-8") as f:
    cp.write(f, space_around_delimiters=False)
PY
  fi

  if [ -d "$BACKUP_DIR" ]; then
    log "Restaurando configuración inicial respaldada en $BACKUP_DIR..."
    for rel in ".config/darklyrc" ".config/gtk-3.0/gtk.css" ".config/gtk-4.0/gtk.css" ".config/konsolerc"; do
      if [ -f "$BACKUP_DIR/$rel" ]; then
        cp -f "$BACKUP_DIR/$rel" "$HOME/$rel"
      fi
    done
  fi

  local qb
  qb="$(qdbus_cmd)"
  if [ -n "$qb" ]; then
    "$qb" org.kde.KWin /KWin org.kde.KWin.reconfigure 2>/dev/null || true
  fi
  rm -f "$MANIFEST_FILE"
  log "Desinstalación completada. Tus carpetas de fondos NO fueron eliminadas."
}

if [ "$DO_UNINSTALL" -eq 1 ]; then
  do_uninstall
  exit 0
fi

if [ "$DO_UPDATE" -eq 1 ] && [ -d "$REPO_DIR/.git" ]; then
  log "Actualizando repositorio con git pull --ff-only..."
  git -C "$REPO_DIR" pull --ff-only
fi

backup_initial_once() {
  if [ -d "$BACKUP_DIR" ]; then
    return
  fi
  log "Creando respaldo único previo en $BACKUP_DIR..."
  mkdir -p "$BACKUP_DIR/.config/gtk-3.0" "$BACKUP_DIR/.config/gtk-4.0"
  for rel in ".config/darklyrc" ".config/kwinrulesrc" ".config/kwinrc" ".config/konsolerc" ".config/gtk-3.0/gtk.css" ".config/gtk-4.0/gtk.css"; do
    if [ -f "$HOME/$rel" ]; then
      cp -a "$HOME/$rel" "$BACKUP_DIR/$rel"
    fi
  done
}

install_dependencies() {
  if [ "$SKIP_DEPS" -eq 1 ]; then
    log "Omitiendo dependencias del sistema (--skip-deps)."
    return
  fi

  if command -v dnf >/dev/null 2>&1; then
    log "Detectado Fedora / dnf. Instalando dependencias..."
    if ! dnf copr list --enabled 2>/dev/null | grep -q "deltacopy/darkly"; then
      sudo dnf copr enable -y deltacopy/darkly
    fi
    if ! dnf copr list --enabled 2>/dev/null | grep -q "infinality/kwin-effects-better-blur-dx"; then
      sudo dnf copr enable -y infinality/kwin-effects-better-blur-dx
    fi
    local pkgs=(
      darkly
      kwin-effects-better-blur-dx
      jetbrains-mono-fonts
      python3-pyside6
      qt6-qttools
      xdg-user-dirs
      dbus-tools
      git
      curl
    )
    if ! command -v cargo >/dev/null 2>&1; then
      pkgs+=(cargo rust)
    fi
    sudo dnf install -y "${pkgs[@]}"
    sudo dnf install -y darkly-qt6 2>/dev/null || true

  elif command -v pacman >/dev/null 2>&1; then
    log "Detectado Arch / CachyOS / pacman. Instalando dependencias base..."
    local base_pkgs=(
      pyside6
      qt6-tools
      ttf-jetbrains-mono
      xdg-user-dirs
      dbus
      git
      curl
    )
    if ! command -v cargo >/dev/null 2>&1; then
      base_pkgs+=(rust)
    fi
    sudo pacman -S --needed --noconfirm "${base_pkgs[@]}"

    local aur_helper=""
    if command -v paru >/dev/null 2>&1; then
      aur_helper="paru"
    elif command -v yay >/dev/null 2>&1; then
      aur_helper="yay"
    fi

    local need_aur=()
    pacman -Qq darkly >/dev/null 2>&1 || pacman -Qq darkly-bin >/dev/null 2>&1 || need_aur+=(darkly)
    pacman -Qq kwin-effects-better-blur-dx >/dev/null 2>&1 || pacman -Qq kwin-effects-better-blur-dx-git >/dev/null 2>&1 || need_aur+=(kwin-effects-better-blur-dx)

    if [ "${#need_aur[@]}" -gt 0 ]; then
      if [ -n "$aur_helper" ]; then
        log "Instalando paquetes AUR (${need_aur[*]}) con $aur_helper..."
        "$aur_helper" -S --needed --noconfirm "${need_aur[@]}" || warn "Revisa si prefieres darkly-bin o kwin-effects-better-blur-dx-git en AUR."
      else
        warn "Faltan paquetes AUR (${need_aur[*]}) y no se encontró paru ni yay. Instálalos manualmente tras terminar."
      fi
    fi
  else
    warn "Gestor de paquetes no soportado automáticamente. Instala manualmente: Darkly, kwin-effects-better-blur-dx, PySide6, qt6-tools (qdbus6), JetBrains Mono, git, curl y Rust/cargo."
  fi
}

install_icons() {
  local icons_dir="$HOME/.local/share/icons"
  mkdir -p "$icons_dir"

  if [ "$REFRESH_ICONS" -eq 1 ] || [ ! -d "$icons_dir/Neonyt-Dark-Icons" ]; then
    log "Descargando Neonyt-Dark-Icons desde KDE Store..."
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    local ocs_xml
    ocs_xml="$(curl -sL "https://api.kde-look.org/ocs/v1/content/data/1463720" || true)"
    local dl_url
    dl_url="$(printf '%s' "$ocs_xml" | python3 -c 'import sys,re; m=re.search(r"<downloadlink1>([^<]+)</downloadlink1>", sys.stdin.read()); print(m.group(1) if m else "")')"
    if [ -n "$dl_url" ] && curl -fSL "$dl_url" -o "$tmp_dir/neonyt.tar.gz"; then
      rm -rf "$icons_dir/Neonyt-Dark-Icons"
      tar -xzf "$tmp_dir/neonyt.tar.gz" -C "$icons_dir"
    else
      warn "No se pudo descargar Neonyt-Dark-Icons automáticamente; se usará el tema actual/breeze-dark como respaldo."
    fi
    rm -rf "$tmp_dir"
  fi

  if [ "$REFRESH_ICONS" -eq 1 ] || [ ! -d "$icons_dir/Sweet-Red" ] || [ ! -d "$icons_dir/Sweet-Red-Filled" ]; then
    log "Descargando carpetas Sweet-Red desde EliverLara/Sweet-folders..."
    local tmp_sw
    tmp_sw="$(mktemp -d)"
    if git clone --depth 1 https://github.com/EliverLara/Sweet-folders.git "$tmp_sw/Sweet-folders"; then
      for var in Sweet-Red Sweet-Red-Filled; do
        if [ -d "$tmp_sw/Sweet-folders/$var" ]; then
          rm -rf "$icons_dir/$var"
          cp -a "$tmp_sw/Sweet-folders/$var" "$icons_dir/$var"
          if [ -f "$icons_dir/$var/index.theme" ]; then
            sed -i 's/^Inherits=.*/Inherits=Neonyt-Dark-Icons,breeze-dark,hicolor/' "$icons_dir/$var/index.theme"
          fi
        fi
      done
    else
      warn "No se pudo clonar EliverLara/Sweet-folders."
    fi
    rm -rf "$tmp_sw"
  fi
}

install_video_wallpaper_plugin() {
  mkdir -p "$PLUGINS_DIR"
  local dest="$PLUGINS_DIR/$VIDEO_PLUGIN_ID"
  if [ ! -d "$dest" ]; then
    log "Instalando Smart Video Wallpaper Reborn..."
    local tmp_vw
    tmp_vw="$(mktemp -d)"
    if git clone --depth 1 https://github.com/luisbocanegra/plasma-smart-video-wallpaper-reborn.git "$tmp_vw/svw"; then
      cp -a "$tmp_vw/svw/package" "$dest"
    else
      warn "No se pudo descargar Smart Video Wallpaper Reborn."
    fi
    rm -rf "$tmp_vw"
  fi

  if [ -f "$dest/contents/bin/gdbus_get_signal.sh" ]; then
    chmod +x "$dest/contents/bin/gdbus_get_signal.sh"
  fi
  python3 "$REPO_DIR/patches/patch_smart_video_wallpaper.py"
}

main() {
  backup_initial_once
  install_dependencies

  log "Deteniendo instancias previas de BigDataDesk (sin duplicados)..."
  stop_running_services
  cleanup_legacy_identities

  log "Compilando e instalando binarios en $LOCAL_BIN..."
  mkdir -p "$LOCAL_BIN" "$STATE_DIR"
  install -m 755 "$REPO_DIR/src/bigdatadesk" "$LOCAL_BIN/bigdatadesk"
  install -m 755 "$REPO_DIR/src/bigdatadesk-popup" "$LOCAL_BIN/bigdatadesk-popup"

  if command -v cargo >/dev/null 2>&1; then
    cargo build --release \
      --manifest-path "$REPO_DIR/src/bigdatadesk-tray/Cargo.toml" \
      --target-dir "$HOME/.cache/bigdatadesk-target"
    install -m 755 "$HOME/.cache/bigdatadesk-target/release/bigdatadesk-tray" "$LOCAL_BIN/bigdatadesk-tray"
  else
    warn "cargo no disponible; no se pudo compilar bigdatadesk-tray."
  fi

  log "Instalando autostart en $HOME/.config/autostart/bigdatadesk-tray.desktop..."
  mkdir -p "$HOME/.config/autostart"
  cat > "$HOME/.config/autostart/bigdatadesk-tray.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=BigDataDesk
Comment=Selector rápido de temas, acentos, transparencia y fondos para KDE
Exec=$LOCAL_BIN/bigdatadesk-tray
Icon=preferences-desktop-color
Terminal=false
Categories=Settings;DesktopSettings;
X-KDE-autostart-phase=2
OnlyShowIn=KDE;
EOF

  log "Instalando lanzador de menú en $HOME/.local/share/applications/bigdatadesk.desktop..."
  mkdir -p "$HOME/.local/share/applications"
  cat > "$HOME/.local/share/applications/bigdatadesk.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=BigDataDesk
Comment=Selector rápido de temas, acentos, transparencia y fondos para KDE
Exec=sh -c 'pgrep -f "/bin/bigdatadesk-tray$" >/dev/null || nohup "$LOCAL_BIN/bigdatadesk-tray" </dev/null >/dev/null 2>&1 & exec "$LOCAL_BIN/bigdatadesk-popup"'
Icon=preferences-desktop-color
Terminal=false
Categories=Settings;DesktopSettings;
StartupNotify=false
OnlyShowIn=KDE;
EOF

  log "Instalando esquemas de color, paletas y perfil de Konsole..."
  mkdir -p "$HOME/.local/share/color-schemes" \
           "$HOME/.local/share/org.gnome.Ptyxis/palettes" \
           "$HOME/.local/share/konsole"
  cp -f "$REPO_DIR/profiles/color-schemes/"*.colors "$HOME/.local/share/color-schemes/"
  cp -f "$REPO_DIR/profiles/ptyxis-palettes/"*.palette "$HOME/.local/share/org.gnome.Ptyxis/palettes/"
  cp -f "$REPO_DIR/profiles/konsole/BigDataDesk.profile" "$HOME/.local/share/konsole/"
  cp -f "$REPO_DIR/profiles/konsole/BigDataDesk.colorscheme" "$HOME/.local/share/konsole/"
  if command -v kwriteconfig6 >/dev/null 2>&1; then
    kwriteconfig6 --file konsolerc --group "Desktop Entry" --key DefaultProfile "BigDataDesk.profile"
  fi

  log "Aplicando configuración de Darkly, Better Blur DX y GTK..."
  mkdir -p "$HOME/.config/gtk-3.0/assets" "$HOME/.config/gtk-4.0"
  cp -f "$REPO_DIR/profiles/config/darklyrc" "$HOME/.config/darklyrc"
  cp -f "$REPO_DIR/profiles/gtk-3.0/gtk.css" "$HOME/.config/gtk-3.0/gtk.css"
  cp -f "$REPO_DIR/profiles/gtk-3.0/window_decorations.css" "$HOME/.config/gtk-3.0/window_decorations.css"
  cp -f "$REPO_DIR/profiles/gtk-3.0/assets/"*.svg "$HOME/.config/gtk-3.0/assets/"
  cp -f "$REPO_DIR/profiles/gtk-4.0/gtk.css" "$HOME/.config/gtk-4.0/gtk.css"

  if [ -f /usr/share/icons/hicolor/scalable/apps/nordvpn-tray-white.svg ]; then
    mkdir -p "$HOME/.local/share/icons/hicolor/scalable/apps"
    cp -f /usr/share/icons/hicolor/scalable/apps/nordvpn-tray-white.svg \
      "$HOME/.local/share/icons/hicolor/scalable/apps/nordvpn-tray-black.svg"
  fi

  if command -v kwriteconfig6 >/dev/null 2>&1; then
    kwriteconfig6 --file kwinrc --group "org.kde.kdecoration2" --key library "org.kde.darkly"
    kwriteconfig6 --file kwinrc --group "org.kde.kdecoration2" --key theme "Darkly"
    kwriteconfig6 --file kwinrc --group "Plugins" --key better_blur_dxEnabled "true"
    kwriteconfig6 --file kwinrc --group "Plugins" --key blurEnabled "false"
    kwriteconfig6 --file kwinrc --group "Plugins" --key diminactiveEnabled "false"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key BlurDecorations "true"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key BlurDocks "true"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key BlurMatching "true"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key BlurMenus "true"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key BlurNonMatching "false"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key WindowClasses $'org.gnome.Ptyxis\nptyxis\n/.*[Pp]tyxis.*/\norg.kde.dolphin\ndolphin\norg.kde.konsole\nkonsole\nsystemsettings\norg.kde.systemsettings\norg.kde.ark\norg.kde.kcalc\norg.kde.spectacle'
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key BlurStrength "14"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key CornerRadius "8"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key NoiseStrength "4"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key ForceContrastParams "true"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key Brightness "82"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key Contrast "65"
    kwriteconfig6 --file kwinrc --group "Effect-better-blur-dx" --key Saturation "115"
  fi

  if command -v flatpak >/dev/null 2>&1; then
    log "Aplicando permisos GTK/Iconos a Flatpak..."
    flatpak override --user \
      --filesystem=xdg-config/gtk-3.0:ro \
      --filesystem=xdg-config/gtk-4.0:ro \
      --filesystem=xdg-data/icons:ro || true
  fi

  install_icons
  install_video_wallpaper_plugin

  local video_dir
  video_dir="$(resolve_video_dir)"
  local static_dir="$HOME/.local/share/wallpapers/Fondos"
  mkdir -p "$video_dir/Vertical" "$static_dir/Vertical"
  if [ ! -f "$video_dir/README.txt" ]; then
    cat > "$video_dir/README.txt" <<EOF
Coloca aquí tus fondos de video (.mp4 / .webm / .mkv).
Los videos verticales para monitores en vertical van dentro de: Vertical/
EOF
  fi
  if [ ! -f "$static_dir/README.txt" ]; then
    cat > "$static_dir/README.txt" <<EOF
Coloca aquí tus imágenes estáticas (.webp / .png / .jpg), opcionalmente en subcarpetas por tema.
Las imágenes verticales para monitores en vertical van dentro de: Vertical/
EOF
  fi

  # Preservar estado previo en actualizaciones o inicializar valores por defecto
  local cur_theme="ethereal"
  local cur_opacity="90"
  local cur_blur="14"
  local cur_protect="on"
  local cur_icons="Neonyt-Dark-Icons"
  if [ -f "$STATE_DIR/state.json" ]; then
    cur_theme="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("theme","ethereal"))' "$STATE_DIR/state.json" 2>/dev/null || echo ethereal)"
    cur_opacity="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); t=d.get("transparency","glass"); print(d.get("opacity", 100 if t=="reading" else 90))' "$STATE_DIR/state.json" 2>/dev/null || echo 90)"
    cur_blur="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("blur",14))' "$STATE_DIR/state.json" 2>/dev/null || echo 14)"
    cur_protect="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("on" if d.get("protect_text", True) else "off")' "$STATE_DIR/state.json" 2>/dev/null || echo on)"
    cur_icons="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("icons","Neonyt-Dark-Icons"))' "$STATE_DIR/state.json" 2>/dev/null || echo Neonyt-Dark-Icons)"
  fi

  local qb
  qb="$(qdbus_cmd)"
  if [ -n "$qb" ]; then
    "$qb" org.kde.KWin /Effects org.kde.kwin.Effects.unloadEffect diminactive 2>/dev/null || true
  fi

  log "Aplicando estado activo (tema=$cur_theme, opacidad=${cur_opacity}%, blur=$cur_blur, protect_text=$cur_protect)..."
  "$LOCAL_BIN/bigdatadesk" theme "$cur_theme" || true
  "$LOCAL_BIN/bigdatadesk" blur "$cur_blur" || true
  "$LOCAL_BIN/bigdatadesk" protect-text "$cur_protect" || true
  "$LOCAL_BIN/bigdatadesk" opacity "$cur_opacity" || true
  if [ -d "$HOME/.local/share/icons/$cur_icons" ]; then
    "$LOCAL_BIN/bigdatadesk" icons "$cur_icons" || true
  fi

  python3 - "$MANIFEST_FILE" "$REPO_DIR" <<'PY'
import datetime, json, subprocess, sys
manifest_path, repo_dir = sys.argv[1], sys.argv[2]
commit = ""
commit_date = ""
try:
    commit = subprocess.check_output(["git", "-C", repo_dir, "rev-parse", "--short", "HEAD"], text=True).strip()
    commit_date = subprocess.check_output(["git", "-C", repo_dir, "show", "-s", "--format=%cs", "HEAD"], text=True).strip()
except Exception:
    pass
data = {
    "repo_dir": repo_dir,
    "installed_commit": commit,
    "installed_commit_date": commit_date,
    "updated_at": datetime.datetime.now().astimezone().isoformat(),
}
with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PY

  if [ -x "$LOCAL_BIN/bigdatadesk-tray" ] && { [ -n "${WAYLAND_DISPLAY:-}" ] || [ -n "${DISPLAY:-}" ]; }; then
    log "Iniciando bigdatadesk-tray en segundo plano..."
    if command -v systemd-run >/dev/null 2>&1 && systemctl --user is-active default.target >/dev/null 2>&1; then
      systemctl --user stop bigdatadesk-tray-live.service >/dev/null 2>&1 || true
      systemd-run --user --quiet --collect --unit=bigdatadesk-tray-live "$LOCAL_BIN/bigdatadesk-tray"
    else
      nohup "$LOCAL_BIN/bigdatadesk-tray" </dev/null >/dev/null 2>&1 &
    fi
  fi

  log "¡Instalación / actualización de BigDataDesk completada!"
  log "Videos: $video_dir | Estáticos: $static_dir"
}

main "$@"
