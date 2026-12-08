use ksni::blocking::TrayMethods;
use ksni::menu::{MenuItem, RadioGroup, RadioItem, StandardItem};
use std::env;
use std::fs;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone)]
struct DeskState {
    transparency_idx: usize,
    wallpaper_idx: usize,
}

struct BigDataDeskTray {
    bin_path: String,
    popup_path: String,
    video_dir: String,
    static_dir: String,
    state: DeskState,
}

fn resolve_video_dir(home: &str) -> String {
    let es_dir = format!("{}/Vídeos/Fondos", home);
    if let Ok(out) = Command::new("xdg-user-dir").arg("VIDEOS").output() {
        let dir = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !dir.is_empty() && dir != home {
            let candidate = format!("{}/Fondos", dir);
            if Path::new(&candidate).is_dir() || !Path::new(&es_dir).is_dir() {
                return candidate;
            }
        }
    }
    if Path::new(&es_dir).is_dir() {
        return es_dir;
    }
    format!("{}/Videos/Fondos", home)
}

fn extract_json_str(json: &str, key: &str) -> Option<String> {
    let needle = format!("\"{}\":", key);
    let start = json.find(&needle)? + needle.len();
    let rest = json[start..].trim_start();
    if !rest.starts_with('"') {
        return None;
    }
    let inner = &rest[1..];
    let end = inner.find('"')?;
    Some(inner[..end].to_string())
}

fn query_state(bin_path: &str) -> DeskState {
    let mut state = DeskState {
        transparency_idx: 0,
        wallpaper_idx: 0,
    };
    if let Ok(out) = Command::new(bin_path).arg("status").output() {
        let txt = String::from_utf8_lossy(&out.stdout);
        if let Some(transp) = extract_json_str(&txt, "transparency") {
            state.transparency_idx = if transp == "reading" { 1 } else { 0 };
        }
        if let Some(wp) = extract_json_str(&txt, "wallpaper") {
            state.wallpaper_idx = if wp == "static" { 1 } else { 0 };
        }
    }
    state
}

fn run_cmd(bin: &str, args: &[&str]) {
    let _ = Command::new(bin).args(args).spawn();
}

fn acquire_single_instance() -> Option<UnixListener> {
    let sock_dir = env::var("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("/tmp"));
    let sock_path = sock_dir.join("bigdatadesk-tray.sock");

    if UnixStream::connect(&sock_path).is_ok() {
        return None;
    }
    let _ = fs::remove_file(&sock_path);
    UnixListener::bind(&sock_path).ok()
}

impl ksni::Tray for BigDataDeskTray {
    fn id(&self) -> String {
        "bigdatadesk-tray".into()
    }

    fn icon_name(&self) -> String {
        "preferences-desktop-color".into()
    }

    fn title(&self) -> String {
        "BigDataDesk".into()
    }

    fn activate(&mut self, _x: i32, _y: i32) {
        let _ = Command::new(&self.popup_path).spawn();
    }

    fn tool_tip(&self) -> ksni::ToolTip {
        ksni::ToolTip {
            title: "BigDataDesk".into(),
            description: "Clic izquierdo: abrir panel · Clic derecho: acciones rápidas".into(),
            icon_name: "preferences-desktop-color".into(),
            icon_pixmap: vec![],
        }
    }

    fn menu(&self) -> Vec<MenuItem<Self>> {
        vec![
            StandardItem {
                label: "Abrir panel de BigDataDesk".into(),
                icon_name: "preferences-desktop-color".into(),
                activate: Box::new(|this: &mut Self| {
                    let _ = Command::new(&this.popup_path).spawn();
                }),
                ..Default::default()
            }
            .into(),
            MenuItem::Separator,
            StandardItem {
                label: "Anterior fondo".into(),
                icon_name: "media-skip-backward".into(),
                activate: Box::new(|this: &mut Self| {
                    run_cmd(&this.bin_path, &["wallpaper", "prev"]);
                }),
                ..Default::default()
            }
            .into(),
            StandardItem {
                label: "Siguiente fondo".into(),
                icon_name: "media-skip-forward".into(),
                activate: Box::new(|this: &mut Self| {
                    run_cmd(&this.bin_path, &["wallpaper", "next"]);
                }),
                ..Default::default()
            }
            .into(),
            RadioGroup {
                selected: self.state.wallpaper_idx,
                select: Box::new(|this: &mut Self, idx| {
                    this.state.wallpaper_idx = idx;
                    let mode = if idx == 0 { "video" } else { "static" };
                    run_cmd(&this.bin_path, &["wallpaper", mode]);
                }),
                options: vec![
                    RadioItem {
                        label: "Videos animados".into(),
                        ..Default::default()
                    },
                    RadioItem {
                        label: "Imágenes estáticas".into(),
                        ..Default::default()
                    },
                ],
            }
            .into(),
            MenuItem::Separator,
            RadioGroup {
                selected: self.state.transparency_idx,
                select: Box::new(|this: &mut Self, idx| {
                    this.state.transparency_idx = idx;
                    let mode = if idx == 0 { "glass" } else { "reading" };
                    run_cmd(&this.bin_path, &["transparency", mode]);
                }),
                options: vec![
                    RadioItem {
                        label: "Modo Cristal (translúcido)".into(),
                        ..Default::default()
                    },
                    RadioItem {
                        label: "Modo Lectura (opaco)".into(),
                        ..Default::default()
                    },
                ],
            }
            .into(),
            MenuItem::Separator,
            StandardItem {
                label: "Abrir carpeta de videos".into(),
                icon_name: "folder-videos".into(),
                activate: Box::new(|this: &mut Self| {
                    let _ = fs::create_dir_all(format!("{}/Vertical", &this.video_dir));
                    let _ = Command::new("xdg-open").arg(&this.video_dir).spawn();
                }),
                ..Default::default()
            }
            .into(),
            StandardItem {
                label: "Abrir carpeta de estáticos".into(),
                icon_name: "folder-pictures".into(),
                activate: Box::new(|this: &mut Self| {
                    let _ = fs::create_dir_all(format!("{}/Vertical", &this.static_dir));
                    let _ = Command::new("xdg-open").arg(&this.static_dir).spawn();
                }),
                ..Default::default()
            }
            .into(),
            MenuItem::Separator,
            StandardItem {
                label: "Salir".into(),
                icon_name: "application-exit".into(),
                activate: Box::new(|_| std::process::exit(0)),
                ..Default::default()
            }
            .into(),
        ]
    }
}

fn main() {
    let Some(_lock_listener) = acquire_single_instance() else {
        return;
    };

    let home = env::var("HOME").unwrap_or_else(|_| "/tmp".into());
    let data_home = env::var("XDG_DATA_HOME")
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| format!("{}/.local/share", home));
    let bin_path = format!("{}/.local/bin/bigdatadesk", home);
    let popup_path = format!("{}/.local/bin/bigdatadesk-popup", home);
    let video_dir = resolve_video_dir(&home);
    let static_dir = format!("{}/wallpapers/Fondos", data_home);
    let _ = fs::create_dir_all(format!("{}/Vertical", &video_dir));
    let _ = fs::create_dir_all(format!("{}/Vertical", &static_dir));
    let state = query_state(&bin_path);

    let tray = BigDataDeskTray {
        bin_path,
        popup_path,
        video_dir,
        static_dir,
        state,
    };
    let _handle = tray.spawn().expect("Failed to register D-Bus tray icon");

    loop {
        std::thread::park();
    }
}
