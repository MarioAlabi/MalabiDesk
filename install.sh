#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_BIN="$HOME/.local/bin"
STATE_DIR="$HOME/.config/bigdatadesk"
LEGACY_STATE_DIR="$HOME/.config/glassdesk"
SHARE_DIR="$HOME/.local/share/bigdatadesk"
BACKUP_DIR="$SHARE_DIR/backup-initial"
INVENTORY_JSON="$BACKUP_DIR/install-inventory.json"
INVENTORY_LOG="$BACKUP_DIR/install-inventory.log"
LAST_INVENTORY_LOG="$SHARE_DIR/last-install-inventory.log"
UNINSTALL_LOG="$SHARE_DIR/last-uninstall.log"
MANIFEST_FILE="$STATE_DIR/install-manifest.json"
PLUGINS_DIR="$HOME/.local/share/plasma/wallpapers"
VIDEO_PLUGIN_ID="luisbocanegra.smart.video.wallpaper.reborn"
PANEL_PLASMOID_ID="luisbocanegra.panel.colorizer"

SKIP_DEPS=0
DO_UPDATE=0
DO_UNINSTALL=0
REFRESH_ICONS=0
UNINSTALL_RESTORE=""
UNINSTALL_REMOVE_PKGS=""
ASSUME_YES=0

for arg in "$@"; do
  case "$arg" in
    --skip-deps) SKIP_DEPS=1 ;;
    --update) DO_UPDATE=1 ;;
    --uninstall) DO_UNINSTALL=1 ;;
    --refresh-icons) REFRESH_ICONS=1 ;;
    --restore-backup) UNINSTALL_RESTORE="yes" ;;
    --no-restore) UNINSTALL_RESTORE="no" ;;
    --remove-pkgs) UNINSTALL_REMOVE_PKGS="yes" ;;
    -y|--yes) ASSUME_YES=1 ;;
    -h|--help)
      cat <<EOF
Uso: ./install.sh [OPCIONES]

Instalador y actualizador idempotente de BigDataDesk para KDE Plasma 6.
Si ya está instalado, actualiza binarios, perfiles y reglas en su lugar sin duplicar entradas.

Opciones:
  --update          Ejecuta 'git pull --ff-only' antes de actualizar la instalación
  --skip-deps       Omite la instalación de dependencias con dnf/pacman
  --refresh-icons   Re-descarga los paquetes de iconos Neonyt-Dark-Icons y Sweet-Red
  --uninstall       Desinstala BigDataDesk y pregunta si deseas volver al backup inicial
  --restore-backup  (Con --uninstall) Restaura el backup inicial sin preguntar
  --no-restore      (Con --uninstall) Desinstala solo binarios sin restaurar backup
  --remove-pkgs     (Con --uninstall) Desinstala también los paquetes que instaló BigDataDesk
  -y, --yes         Acepta las opciones por defecto sin preguntar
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
    if { [ -z "$xdg_v" ] || [ "$xdg_v" = "$HOME" ]; } && command -v xdg-user-dirs-update >/dev/null 2>&1; then
      xdg-user-dirs-update >/dev/null 2>&1 || true
      xdg_v="$(xdg-user-dir VIDEOS 2>/dev/null || true)"
    fi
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

ask_yes_no() {
  local prompt="$1"
  local default_ans="$2" # Y or N
  if [ "$ASSUME_YES" -eq 1 ]; then
    [ "$default_ans" = "Y" ]
    return
  fi
  local reply=""
  if [ -r /dev/tty ]; then
    printf '%s ' "$prompt" >/dev/tty
    IFS= read -r reply </dev/tty || reply=""
  else
    [ "$default_ans" = "Y" ]
    return
  fi
  if [ -z "$reply" ]; then
    [ "$default_ans" = "Y" ]
    return
  fi
  case "$reply" in
    s|S|si|SI|sí|SÍ|y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

capture_panel_colorizer_snapshot() {
  local out_file="$1"
  local qb
  qb="$(qdbus_cmd)"
  if [ -z "$qb" ]; then
    return
  fi
  python3 - "$qb" "$out_file" <<'PY'
import json, subprocess, sys
qb, out_file = sys.argv[1], sys.argv[2]
js = """
var ps = panels();
var out = [];
for (var i = 0; i < ps.length; i++) {
    var p = ps[i];
    var entry = {panel_idx: i, opacity: String(p.opacity || ""), widgets: []};
    var ws = p.widgets();
    for (var j = 0; j < ws.length; j++) {
        var w = ws[j];
        if (w.type !== "luisbocanegra.panel.colorizer") continue;
        w.currentConfigGroup = ["General"];
        entry.widgets.push({
            id: w.id,
            isEnabled: w.readConfig("isEnabled", true),
            hideWidget: w.readConfig("hideWidget", false),
            globalSettings: String(w.readConfig("globalSettings", "{}"))
        });
    }
    out.push(entry);
}
print(JSON.stringify(out));
"""
try:
    raw = subprocess.check_output(
        [qb, "org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell.evaluateScript", js],
        text=True, stderr=subprocess.DEVNULL, timeout=5,
    ).strip()
    parsed = json.loads(raw)
    if isinstance(parsed, list):
        with open(out_file, "w", encoding="utf-8") as f:
            json.dump(parsed, f, indent=2)
except Exception:
    pass
PY
}

write_inventory_log() {
  [ -f "$INVENTORY_JSON" ] || return 0
  mkdir -p "$SHARE_DIR"
  python3 - "$INVENTORY_JSON" "$INVENTORY_LOG" "$LAST_INVENTORY_LOG" <<'PY'
import json, sys
inv_path, log_path, last_path = sys.argv[1], sys.argv[2], sys.argv[3]
inv = json.load(open(inv_path, encoding="utf-8"))
pre = inv.get("preexisting", {})
inst = inv.get("installed_by_bigdatadesk", {})

lines = [
    "BigDataDesk — Registro de instalación y respaldo",
    "================================================",
    f"Gestor detectado: {pre.get('pkg_manager', 'desconocido')}",
    "",
    "[YA INSTALADO PREVIAMENTE]",
    f"  Paquetes: {', '.join(pre.get('packages', [])) or 'ninguno'}",
    f"  Repos COPR: {', '.join(pre.get('copr_repos', [])) or 'ninguno'}",
    f"  Iconos: {', '.join(pre.get('icons', [])) or 'ninguno'}",
    f"  Smart Video Wallpaper: {'sí' if pre.get('smart_video_wallpaper') else 'no'}",
    f"  Panel Colorizer: {'sí' if pre.get('panel_colorizer') else 'no'}",
    "",
    "[INSTALADO POR BIGDATADESK]",
    f"  Paquetes: {', '.join(inst.get('packages', [])) or 'ninguno'}",
    f"  Repos COPR habilitados: {', '.join(inst.get('copr_repos', [])) or 'ninguno'}",
    f"  Iconos: {', '.join(inst.get('icons', [])) or 'ninguno'}",
    f"  Smart Video Wallpaper: {'sí' if inst.get('smart_video_wallpaper') else 'no'}",
    f"  Panel Colorizer: {'sí' if inst.get('panel_colorizer') else 'no'}",
    f"  Flatpak overrides aplicados: {'sí' if inst.get('flatpak_overrides') else 'no'}",
]
txt = "\n".join(lines) + "\n"
for target in (log_path, last_path):
    with open(target, "w", encoding="utf-8") as f:
        f.write(txt)
PY
}

do_uninstall() {
  log "Preparando desinstalación de BigDataDesk..."

  if [ -f "$INVENTORY_LOG" ]; then
    echo ""
    cat "$INVENTORY_LOG"
    echo ""
  elif [ -f "$LAST_INVENTORY_LOG" ]; then
    echo ""
    cat "$LAST_INVENTORY_LOG"
    echo ""
  fi

  local restore_backup=0
  if [ -d "$BACKUP_DIR" ]; then
    if [ "$UNINSTALL_RESTORE" = "yes" ]; then
      restore_backup=1
    elif [ "$UNINSTALL_RESTORE" = "no" ]; then
      restore_backup=0
    else
      if ask_yes_no "¿Deseas volver al backup inicial y restaurar tu escritorio tal como estaba antes de BigDataDesk? [S/n]:" "Y"; then
        restore_backup=1
      else
        restore_backup=0
      fi
    fi
  else
    warn "No se encontró respaldo inicial en $BACKUP_DIR; se eliminarán solo los archivos de BigDataDesk."
  fi

  log "Deteniendo procesos activos..."
  stop_running_services

  log "Eliminando binarios, lanzadores, esquemas y regla KWin..."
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

  local restored_plasma=0
  local uninstall_notes=()

  if [ "$restore_backup" -eq 1 ] && [ -d "$BACKUP_DIR" ]; then
    log "Restaurando configuración inicial respaldada en $BACKUP_DIR..."
    local tracked_files=(
      ".config/darklyrc"
      ".config/kwinrulesrc"
      ".config/kwinrc"
      ".config/konsolerc"
      ".config/kdeglobals"
      ".config/plasma-org.kde.plasma.desktop-appletsrc"
      ".config/gtk-3.0/gtk.css"
      ".config/gtk-3.0/window_decorations.css"
      ".config/gtk-4.0/gtk.css"
      ".config/plasma-workspace/env/panel-colorizer.sh"
      ".local/share/icons/hicolor/scalable/apps/nordvpn-tray-black.svg"
    )
    for rel in "${tracked_files[@]}"; do
      if [ -f "$BACKUP_DIR/$rel" ]; then
        mkdir -p "$(dirname "$HOME/$rel")"
        cp -a "$BACKUP_DIR/$rel" "$HOME/$rel"
        uninstall_notes+=("Restaurado archivo: $rel")
        if [ "$rel" = ".config/plasma-org.kde.plasma.desktop-appletsrc" ]; then
          restored_plasma=1
        fi
      fi
    done

    if [ -f "$BACKUP_DIR/backup-meta.json" ]; then
      python3 - "$BACKUP_DIR/backup-meta.json" <<'PY'
import json, os, shutil, subprocess, sys
meta_path = sys.argv[1]
try:
    meta = json.load(open(meta_path, encoding="utf-8"))
except Exception:
    meta = {}

home = os.path.expanduser("~")
for rel, existed in meta.get("files", {}).items():
    if not existed:
        target = os.path.join(home, rel)
        if os.path.isfile(target):
            try:
                os.remove(target)
            except OSError:
                pass

ptyxis = meta.get("ptyxis", {})
schema = ptyxis.get("schema", "")
if schema:
    for key in ("palette", "opacity"):
        val = ptyxis.get(key)
        if val not in (None, ""):
            subprocess.run(["gsettings", "set", schema, key, str(val)], check=False)

flatpak_meta = meta.get("flatpak", {})
if flatpak_meta.get("captured") and shutil.which("flatpak"):
    prev_fs = set(flatpak_meta.get("filesystems", []))
    for fs_perm in ("xdg-config/gtk-3.0:ro", "xdg-config/gtk-4.0:ro", "xdg-data/icons:ro"):
        if fs_perm not in prev_fs:
            subprocess.run(["flatpak", "override", "--user", f"--nofilesystem={fs_perm}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
PY
    fi

    # Restaurar iconos, plugins de Plasma y Panel Colorizer según inventario
    if [ -f "$INVENTORY_JSON" ]; then
      local inv_actions
      inv_actions="$(python3 - "$INVENTORY_JSON" <<'PY'
import json, sys
inv = json.load(open(sys.argv[1], encoding="utf-8"))
pre = inv.get("preexisting", {})
inst = inv.get("installed_by_bigdatadesk", {})
print("PRE_SVW=" + ("1" if pre.get("smart_video_wallpaper") else "0"))
print("INST_SVW=" + ("1" if inst.get("smart_video_wallpaper") else "0"))
print("PRE_PC=" + ("1" if pre.get("panel_colorizer") else "0"))
print("INST_PC=" + ("1" if inst.get("panel_colorizer") else "0"))
print("INST_ICONS=" + ",".join(inst.get("icons", [])))
safe_exclude = {"git", "curl", "dbus", "dbus-tools", "xdg-user-dirs", "cargo", "rust"}
rem_pkgs = [p for p in inst.get("packages", []) if p not in safe_exclude]
print("INST_PKGS=" + " ".join(rem_pkgs))
print("PKG_MGR=" + str(pre.get("pkg_manager", "")))
PY
)"
      local PRE_SVW=0 INST_SVW=0 PRE_PC=0 INST_PC=0 INST_ICONS="" INST_PKGS="" PKG_MGR=""
      eval "$inv_actions"

      # Iconos instalados por BigDataDesk
      if [ -n "$INST_ICONS" ]; then
        local IFS=','
        for icon_name in $INST_ICONS; do
          if [ -n "$icon_name" ] && [ -d "$HOME/.local/share/icons/$icon_name" ]; then
            rm -rf "$HOME/.local/share/icons/$icon_name"
            uninstall_notes+=("Eliminado paquete de iconos instalado por BigDataDesk: $icon_name")
          fi
        done
      fi

      # Smart Video Wallpaper Reborn
      local svw_dest="$PLUGINS_DIR/$VIDEO_PLUGIN_ID"
      if [ "$PRE_SVW" -eq 1 ] && [ -d "$BACKUP_DIR/plasma-plugins/smart-video-wallpaper" ]; then
        rm -rf "$svw_dest"
        mkdir -p "$PLUGINS_DIR"
        cp -a "$BACKUP_DIR/plasma-plugins/smart-video-wallpaper" "$svw_dest"
        restored_plasma=1
        uninstall_notes+=("Restaurado Smart Video Wallpaper Reborn previo (sin parche de BigDataDesk)")
      elif [ "$INST_SVW" -eq 1 ] && [ -d "$svw_dest" ]; then
        rm -rf "$svw_dest"
        restored_plasma=1
        uninstall_notes+=("Eliminado Smart Video Wallpaper Reborn instalado por BigDataDesk")
      fi

      # Panel Colorizer: si ya existía, conservarlo y restaurar su configuración exacta; si lo instaló BigDataDesk, quitarlo
      local qb_pc
      qb_pc="$(qdbus_cmd)"
      if [ "$PRE_PC" -eq 1 ]; then
        if [ -f "$BACKUP_DIR/panel-colorizer-backup.json" ] && [ -n "$qb_pc" ]; then
          python3 - "$qb_pc" "$BACKUP_DIR/panel-colorizer-backup.json" <<'PY'
import json, subprocess, sys
qb, snap_path = sys.argv[1], sys.argv[2]
try:
    snap = json.load(open(snap_path, encoding="utf-8"))
except Exception:
    sys.exit(0)
js = f"""
var snap = {json.dumps(snap)};
var ps = panels();
for (var k = 0; k < snap.length; k++) {{
    var entry = snap[k];
    var p = ps[entry.panel_idx];
    if (!p) continue;
    if (entry.opacity) p.opacity = entry.opacity;
    var ws = p.widgets();
    for (var j = 0; j < ws.length; j++) {{
        var w = ws[j];
        if (w.type !== "luisbocanegra.panel.colorizer") continue;
        var matched = null;
        for (var m = 0; m < entry.widgets.length; m++) {{
            if (entry.widgets[m].id === w.id || entry.widgets.length === 1) {{
                matched = entry.widgets[m];
                break;
            }}
        }}
        if (!matched) continue;
        w.currentConfigGroup = ["General"];
        w.writeConfig("isEnabled", matched.isEnabled);
        w.writeConfig("hideWidget", matched.hideWidget);
        w.writeConfig("globalSettings", matched.globalSettings);
    }}
}}
"""
subprocess.run([qb, "org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell.evaluateScript", js], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
PY
        fi
        restored_plasma=1
        uninstall_notes+=("Panel Colorizer previo conservado y restaurada su configuración original")
      elif [ "$INST_PC" -eq 1 ]; then
        if [ -n "$qb_pc" ]; then
          "$qb_pc" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript '
var ps = panels();
for (var i = 0; i < ps.length; i++) {
    ps[i].opacity = "adaptive";
    var ws = ps[i].widgets();
    for (var j = ws.length - 1; j >= 0; j--) {
        if (ws[j].type === "luisbocanegra.panel.colorizer") {
            ws[j].remove();
        }
    }
}
' >/dev/null 2>&1 || true
        fi
        rm -rf "$HOME/.local/share/plasma/plasmoids/$PANEL_PLASMOID_ID"
        rm -f "$HOME/.config/plasma-workspace/env/panel-colorizer.sh"
        rm -rf "$HOME/.cache/bigdatadesk-panel-colorizer"
        restored_plasma=1
        uninstall_notes+=("Eliminado Panel Colorizer y widget instalados por BigDataDesk")
      fi

      # Paquetes instalados por BigDataDesk
      if [ -n "$INST_PKGS" ]; then
        local do_rm_pkgs=0
        if [ "$UNINSTALL_REMOVE_PKGS" = "yes" ]; then
          do_rm_pkgs=1
        elif [ "$ASSUME_YES" -eq 0 ]; then
          if ask_yes_no "¿Desinstalar también los paquetes que instaló BigDataDesk ($INST_PKGS)? [s/N]:" "N"; then
            do_rm_pkgs=1
          fi
        fi
        if [ "$do_rm_pkgs" -eq 1 ]; then
          read -r -a rm_pkg_arr <<< "$INST_PKGS"
          if [ "$PKG_MGR" = "dnf" ] && command -v dnf >/dev/null 2>&1; then
            sudo dnf remove -y "${rm_pkg_arr[@]}" || warn "No se pudieron desinstalar todos los paquetes con dnf."
            uninstall_notes+=("Desinstalados paquetes (dnf): $INST_PKGS")
          elif [ "$PKG_MGR" = "pacman" ] && command -v pacman >/dev/null 2>&1; then
            sudo pacman -Rs --noconfirm "${rm_pkg_arr[@]}" || sudo pacman -R --noconfirm "${rm_pkg_arr[@]}" || warn "No se pudieron desinstalar todos los paquetes con pacman."
            uninstall_notes+=("Desinstalados paquetes (pacman): $INST_PKGS")
          fi
        fi
      fi
    fi

    # Re-aplicar esquema de color, acento e iconos si kdeglobals fue restaurado
    if [ -f "$BACKUP_DIR/.config/kdeglobals" ]; then
      python3 - "$BACKUP_DIR/.config/kdeglobals" <<'PY'
import configparser, os, shutil, subprocess, sys
cp = configparser.ConfigParser(interpolation=None)
cp.optionxform = str
cp.read(sys.argv[1], encoding="utf-8")
prev_scheme = cp.get("General", "ColorScheme", fallback="").strip()
prev_accent_csv = cp.get("General", "AccentColor", fallback="").strip()
prev_icons = cp.get("Icons", "Theme", fallback="").strip()

if prev_scheme and shutil.which("plasma-apply-colorscheme"):
    subprocess.run(["plasma-apply-colorscheme", prev_scheme], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    parts = [p.strip() for p in prev_accent_csv.split(",")]
    if len(parts) >= 3 and all(p.isdigit() for p in parts[:3]):
        hex_acc = "#{:02x}{:02x}{:02x}".format(*(max(0, min(255, int(p))) for p in parts[:3]))
        subprocess.run(["plasma-apply-colorscheme", "--accent-color", hex_acc], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

if prev_icons:
    ci = shutil.which("plasma-changeicons")
    if not ci:
        for cand in (
            "/usr/libexec/plasma-changeicons",
            "/usr/lib/plasma-changeicons",
            "/usr/lib/kf6/plasma-changeicons",
            "/usr/lib/x86_64-linux-gnu/libexec/plasma-changeicons",
        ):
            if os.path.isfile(cand) and os.access(cand, os.X_OK):
                ci = cand
                break
    if ci:
        subprocess.run([ci, prev_icons], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
PY
    fi

    write_inventory_log
    rm -rf "$BACKUP_DIR"
  else
    uninstall_notes+=("Desinstalado sin restaurar backup inicial (backup conservado en $BACKUP_DIR si existía)")
  fi

  # Si quedó kdeglobals apuntando a un tema BigDataDesk ya eliminado, volver a Breeze
  if [ -f "$HOME/.config/kdeglobals" ] && grep -qE '^ColorScheme=BigDataDesk' "$HOME/.config/kdeglobals" 2>/dev/null; then
    if command -v plasma-apply-colorscheme >/dev/null 2>&1; then
      plasma-apply-colorscheme BreezeDark >/dev/null 2>&1 || plasma-apply-colorscheme Breeze >/dev/null 2>&1 || true
    fi
  fi

  if command -v dbus-send >/dev/null 2>&1; then
    dbus-send --type=signal /DarklyStyle org.kde.Darkly.Style.reparseConfiguration 2>/dev/null || true
    dbus-send --type=signal /DarklyDecoration org.kde.Darkly.Style.reparseConfiguration 2>/dev/null || true
  fi

  local qb
  qb="$(qdbus_cmd)"
  if [ -n "$qb" ]; then
    "$qb" org.kde.KWin /Effects org.kde.kwin.Effects.reconfigureEffect better_blur_dx 2>/dev/null || true
    "$qb" org.kde.KWin /KWin org.kde.KWin.reconfigure 2>/dev/null || true
  fi

  if [ "$restored_plasma" -eq 1 ] && command -v systemctl >/dev/null 2>&1; then
    systemctl --user restart plasma-plasmashell.service >/dev/null 2>&1 || true
  fi

  mkdir -p "$SHARE_DIR"
  {
    echo "BigDataDesk — Registro de desinstalación ($(date -Iseconds))"
    for n in "${uninstall_notes[@]}"; do
      echo "  - $n"
    done
  } > "$UNINSTALL_LOG"

  rm -f "$MANIFEST_FILE"
  log "Desinstalación completada. Tus carpetas de fondos NO fueron eliminadas."
  log "Registro de desinstalación guardado en: $UNINSTALL_LOG"
}

if [ "$DO_UNINSTALL" -eq 1 ]; then
  do_uninstall
  exit 0
fi

if [ "$DO_UPDATE" -eq 1 ] && [ -d "$REPO_DIR/.git" ]; then
  log "Actualizando repositorio con git pull --ff-only..."
  git -C "$REPO_DIR" pull --ff-only
fi

detect_pkg_manager() {
  if command -v dnf >/dev/null 2>&1; then
    printf 'dnf\n'
  elif command -v pacman >/dev/null 2>&1; then
    printf 'pacman\n'
  else
    printf 'unknown\n'
  fi
}

backup_initial_once() {
  if [ -d "$BACKUP_DIR" ]; then
    return
  fi
  log "Creando respaldo único previo e inventario inicial en $BACKUP_DIR..."
  mkdir -p "$BACKUP_DIR/.config/gtk-3.0" "$BACKUP_DIR/.config/gtk-4.0" \
    "$BACKUP_DIR/.config/plasma-workspace/env" \
    "$BACKUP_DIR/.local/share/icons/hicolor/scalable/apps"
  local tracked_files=(
    ".config/darklyrc"
    ".config/kwinrulesrc"
    ".config/kwinrc"
    ".config/konsolerc"
    ".config/kdeglobals"
    ".config/plasma-org.kde.plasma.desktop-appletsrc"
    ".config/gtk-3.0/gtk.css"
    ".config/gtk-3.0/window_decorations.css"
    ".config/gtk-4.0/gtk.css"
    ".config/plasma-workspace/env/panel-colorizer.sh"
    ".local/share/icons/hicolor/scalable/apps/nordvpn-tray-black.svg"
  )
  for rel in "${tracked_files[@]}"; do
    if [ -f "$HOME/$rel" ]; then
      cp -a "$HOME/$rel" "$BACKUP_DIR/$rel"
    fi
  done

  if [ -d "$PLUGINS_DIR/$VIDEO_PLUGIN_ID" ]; then
    mkdir -p "$BACKUP_DIR/plasma-plugins"
    cp -a "$PLUGINS_DIR/$VIDEO_PLUGIN_ID" "$BACKUP_DIR/plasma-plugins/smart-video-wallpaper"
  fi

  capture_panel_colorizer_snapshot "$BACKUP_DIR/panel-colorizer-backup.json"

  local pkg_mgr
  pkg_mgr="$(detect_pkg_manager)"

  python3 - "$BACKUP_DIR/backup-meta.json" "$INVENTORY_JSON" "$pkg_mgr" "${tracked_files[@]}" <<'PY'
import json, os, subprocess, sys
meta_path, inv_path, pkg_mgr = sys.argv[1], sys.argv[2], sys.argv[3]
tracked = sys.argv[4:]
home = os.path.expanduser("~")
files_map = {rel: os.path.isfile(os.path.join(home, rel)) for rel in tracked}

ptyxis = {}
try:
    uuid = subprocess.check_output(
        ["gsettings", "get", "org.gnome.Ptyxis", "default-profile-uuid"],
        text=True, stderr=subprocess.DEVNULL,
    ).strip().strip("'")
    if uuid:
        schema = f"org.gnome.Ptyxis.Profile:/org/gnome/Ptyxis/Profiles/{uuid}/"
        pal = subprocess.check_output(["gsettings", "get", schema, "palette"], text=True, stderr=subprocess.DEVNULL).strip().strip("'")
        op = subprocess.check_output(["gsettings", "get", schema, "opacity"], text=True, stderr=subprocess.DEVNULL).strip()
        ptyxis = {"schema": schema, "palette": pal, "opacity": op}
except Exception:
    pass

flatpak_meta = {"captured": False, "filesystems": []}
try:
    out = subprocess.check_output(["flatpak", "override", "--user", "--show"], text=True, stderr=subprocess.DEVNULL)
    fs = []
    for line in out.splitlines():
        if line.startswith("filesystems="):
            fs = [x for x in line.split("=", 1)[1].split(";") if x]
            break
    flatpak_meta = {"captured": True, "filesystems": fs}
except Exception:
    pass

with open(meta_path, "w", encoding="utf-8") as f:
    json.dump({"files": files_map, "ptyxis": ptyxis, "flatpak": flatpak_meta}, f, indent=2)

def pkg_installed(pkg: str) -> bool:
    if pkg_mgr == "dnf":
        return subprocess.run(["rpm", "-q", pkg], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    if pkg_mgr == "pacman":
        return subprocess.run(["pacman", "-Qq", pkg], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    return False

dnf_pkgs = [
    "darkly", "darkly-qt6", "kwin-effects-better-blur-dx", "jetbrains-mono-fonts",
    "python3-pyside6", "qt6-qttools", "xdg-user-dirs", "dbus-tools", "git", "curl", "cargo", "rust",
]
pac_pkgs = [
    "pyside6", "qt6-tools", "ttf-jetbrains-mono", "xdg-user-dirs", "dbus", "git", "curl", "rust",
    "darkly", "darkly-bin", "kwin-effects-better-blur-dx", "kwin-effects-better-blur-dx-git",
]
cand_pkgs = dnf_pkgs if pkg_mgr == "dnf" else (pac_pkgs if pkg_mgr == "pacman" else [])
pre_pkgs = [p for p in cand_pkgs if pkg_installed(p)]

pre_copr = []
if pkg_mgr == "dnf":
    try:
        copr_out = subprocess.check_output(["dnf", "copr", "list", "--enabled"], text=True, stderr=subprocess.DEVNULL)
        for repo in ("deltacopy/darkly", "infinality/kwin-effects-better-blur-dx"):
            if repo in copr_out:
                pre_copr.append(repo)
    except Exception:
        pass

icons_dir = os.path.join(home, ".local/share/icons")
pre_icons = [n for n in ("Neonyt-Dark-Icons", "Sweet-Red", "Sweet-Red-Filled") if os.path.isdir(os.path.join(icons_dir, n))]
pre_svw = os.path.isdir(os.path.join(home, ".local/share/plasma/wallpapers/luisbocanegra.smart.video.wallpaper.reborn"))
pre_pc = any(
    os.path.isdir(p)
    for p in (
        os.path.join(home, ".local/share/plasma/plasmoids/luisbocanegra.panel.colorizer"),
        "/usr/share/plasma/plasmoids/luisbocanegra.panel.colorizer",
    )
)

inv = {
    "preexisting": {
        "pkg_manager": pkg_mgr,
        "packages": pre_pkgs,
        "copr_repos": pre_copr,
        "icons": pre_icons,
        "smart_video_wallpaper": pre_svw,
        "panel_colorizer": pre_pc,
    },
    "installed_by_bigdatadesk": {
        "packages": [],
        "copr_repos": [],
        "icons": [],
        "smart_video_wallpaper": False,
        "panel_colorizer": False,
        "flatpak_overrides": False,
    },
}
with open(inv_path, "w", encoding="utf-8") as f:
    json.dump(inv, f, indent=2, ensure_ascii=False)
PY
  write_inventory_log
}

update_installed_inventory() {
  [ -f "$INVENTORY_JSON" ] || return 0
  python3 - "$INVENTORY_JSON" <<'PY'
import json, os, shutil, subprocess, sys
inv_path = sys.argv[1]
inv = json.load(open(inv_path, encoding="utf-8"))
pre = inv.setdefault("preexisting", {})
inst = inv.setdefault("installed_by_bigdatadesk", {})
pkg_mgr = pre.get("pkg_manager", "unknown")
home = os.path.expanduser("~")

def pkg_installed(pkg: str) -> bool:
    if pkg_mgr == "dnf":
        return subprocess.run(["rpm", "-q", pkg], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    if pkg_mgr == "pacman":
        return subprocess.run(["pacman", "-Qq", pkg], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    return False

dnf_pkgs = [
    "darkly", "darkly-qt6", "kwin-effects-better-blur-dx", "jetbrains-mono-fonts",
    "python3-pyside6", "qt6-qttools", "xdg-user-dirs", "dbus-tools", "git", "curl", "cargo", "rust",
]
pac_pkgs = [
    "pyside6", "qt6-tools", "ttf-jetbrains-mono", "xdg-user-dirs", "dbus", "git", "curl", "rust",
    "darkly", "darkly-bin", "kwin-effects-better-blur-dx", "kwin-effects-better-blur-dx-git",
]
cand_pkgs = dnf_pkgs if pkg_mgr == "dnf" else (pac_pkgs if pkg_mgr == "pacman" else [])
pre_pkgs = set(pre.get("packages", []))
cur_inst_pkgs = list(inst.get("packages", []))
for p in cand_pkgs:
    if p not in pre_pkgs and pkg_installed(p) and p not in cur_inst_pkgs:
        cur_inst_pkgs.append(p)
inst["packages"] = cur_inst_pkgs

if pkg_mgr == "dnf":
    try:
        copr_out = subprocess.check_output(["dnf", "copr", "list", "--enabled"], text=True, stderr=subprocess.DEVNULL)
        pre_copr = set(pre.get("copr_repos", []))
        cur_copr = list(inst.get("copr_repos", []))
        for repo in ("deltacopy/darkly", "infinality/kwin-effects-better-blur-dx"):
            if repo in copr_out and repo not in pre_copr and repo not in cur_copr:
                cur_copr.append(repo)
        inst["copr_repos"] = cur_copr
    except Exception:
        pass

icons_dir = os.path.join(home, ".local/share/icons")
pre_icons = set(pre.get("icons", []))
cur_icons = list(inst.get("icons", []))
for n in ("Neonyt-Dark-Icons", "Sweet-Red", "Sweet-Red-Filled"):
    if n not in pre_icons and os.path.isdir(os.path.join(icons_dir, n)) and n not in cur_icons:
        cur_icons.append(n)
inst["icons"] = cur_icons

if not pre.get("smart_video_wallpaper", False) and os.path.isdir(os.path.join(home, ".local/share/plasma/wallpapers/luisbocanegra.smart.video.wallpaper.reborn")):
    inst["smart_video_wallpaper"] = True

if shutil.which("flatpak"):
    inst["flatpak_overrides"] = True

with open(inv_path, "w", encoding="utf-8") as f:
    json.dump(inv, f, indent=2, ensure_ascii=False)
PY
  write_inventory_log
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
  update_installed_inventory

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
  local cur_corner_radius="8"
  local cur_protect="on"
  local cur_icons="Neonyt-Dark-Icons"
  if [ -f "$STATE_DIR/state.json" ]; then
    cur_theme="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("theme","ethereal"))' "$STATE_DIR/state.json" 2>/dev/null || echo ethereal)"
    cur_opacity="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); t=d.get("transparency","glass"); print(d.get("opacity", 100 if t=="reading" else 90))' "$STATE_DIR/state.json" 2>/dev/null || echo 90)"
    cur_blur="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("blur",14))' "$STATE_DIR/state.json" 2>/dev/null || echo 14)"
    cur_corner_radius="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("corner_radius",8))' "$STATE_DIR/state.json" 2>/dev/null || echo 8)"
    cur_protect="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("on" if d.get("protect_text", True) else "off")' "$STATE_DIR/state.json" 2>/dev/null || echo on)"
    cur_icons="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("icons","Neonyt-Dark-Icons"))' "$STATE_DIR/state.json" 2>/dev/null || echo Neonyt-Dark-Icons)"
  fi

  local qb
  qb="$(qdbus_cmd)"
  if [ -n "$qb" ]; then
    "$qb" org.kde.KWin /Effects org.kde.kwin.Effects.unloadEffect diminactive 2>/dev/null || true
  fi

  log "Aplicando estado activo (tema=$cur_theme, opacidad=${cur_opacity}%, blur=$cur_blur, esquinas=${cur_corner_radius}px, protect_text=$cur_protect)..."
  "$LOCAL_BIN/bigdatadesk" theme "$cur_theme" || true
  "$LOCAL_BIN/bigdatadesk" blur "$cur_blur" || true
  "$LOCAL_BIN/bigdatadesk" corner-radius "$cur_corner_radius" || true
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
  log "Registro de inventario: $INVENTORY_LOG"
  log "Videos: $video_dir | Estáticos: $static_dir"
}

main "$@"
