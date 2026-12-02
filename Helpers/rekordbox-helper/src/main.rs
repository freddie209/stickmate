//! stickmate-rekordbox: keeps Stickmate's playlists inside rekordbox up to date.
//!
//! Safety rules (enforced here, not just in the app):
//! - Refuses to write while rekordbox is running (rbox checks this too).
//! - Always backs up master.db + masterPlaylists6.xml before writing.
//! - Only edits playlists whose IDs Stickmate created (`owned` list) and that live inside
//!   Stickmate's own folder. Never deletes collection tracks, cues, tags or analysis.
//!
//! Commands (JSON on stdout):
//!   status  [--db PATH]
//!   backup  [--db PATH] --dest DIR [--keep N]
//!   apply   [--db PATH] --plan FILE --backup-dir DIR
//!   restore --backup DIR [--db PATH]

use anyhow::{anyhow, bail, Context, Result};
use rbox::masterdb::{DjmdPlaylist, MasterDb, NewDjmdContent, PlaylistType};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

const ROOT: &str = "root";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Plan {
    /// Name of Stickmate's top-level folder, e.g. "Stickmate".
    root_folder_name: String,
    /// Folder ID from a previous run (None on first run).
    root_folder_id: Option<String>,
    /// Every rekordbox playlist/folder ID Stickmate has ever created. Only these may be changed.
    #[serde(default)]
    owned_ids: Vec<String>,
    /// Desired playlists under the root folder, in sidebar order.
    playlists: Vec<PlannedPlaylist>,
    /// Optional sub-folder of the root holding exactly the playlists ticked for the USB.
    usb_folder: Option<UsbFolder>,
    /// Remove owned playlists that are no longer in the plan.
    #[serde(default = "yes")]
    delete_unlisted: bool,
}

fn yes() -> bool {
    true
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PlannedPlaylist {
    /// Stickmate's stable key for this playlist (SoundCloud playlist ID).
    key: String,
    name: String,
    rekordbox_id: Option<String>,
    tracks: Vec<PlannedTrack>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct UsbFolder {
    name: String,
    rekordbox_id: Option<String>,
    /// Keys of playlists (from `playlists`) to mirror into the USB folder.
    #[serde(default)]
    playlist_keys: Vec<String>,
    /// Optional gig folders inside the USB folder, each with its own playlists.
    /// When given, `playlist_keys` is ignored and mirror IDs are keyed "<group key>\u{1f}<playlist key>".
    groups: Option<Vec<UsbGroup>>,
    /// Rekordbox IDs of mirror playlists from a previous run, by key.
    #[serde(default)]
    mirror_ids: HashMap<String, String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct UsbGroup {
    /// Stickmate's stable key for the folder (so renaming it renames, not recreates).
    key: String,
    name: String,
    rekordbox_id: Option<String>,
    playlist_keys: Vec<String>,
}

#[derive(Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
struct PlannedTrack {
    path: String,
    title: String,
    artist: Option<String>,
    genre: Option<String>,
    comment: Option<String>,
    bpm: Option<f64>,
    key: Option<String>,
    length_seconds: Option<f64>,
    year: Option<i32>,
    bit_rate: Option<i64>,
}

#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct ApplyResult {
    backup: String,
    root_folder_id: String,
    /// key → rekordbox playlist ID
    playlist_ids: HashMap<String, String>,
    usb_folder_id: Option<String>,
    usb_mirror_ids: HashMap<String, String>,
    /// Gig folder key → rekordbox folder ID.
    usb_group_ids: HashMap<String, String>,
    /// All IDs Stickmate owns after this run (store and send back next time).
    owned_ids: Vec<String>,
    tracks_added_to_collection: usize,
    songs_added: usize,
    songs_removed: usize,
    playlists_reordered: usize,
    playlists_created: usize,
    playlists_deleted: usize,
    warnings: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Status {
    rekordbox_running: bool,
    db_path: String,
    playlist_xml: Option<String>,
    track_count: usize,
    playlist_count: usize,
    top_level: Vec<String>,
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(json) => println!("{json}"),
        Err(e) => {
            println!("{}", serde_json::json!({ "error": format!("{e:#}") }));
            std::process::exit(1);
        }
    }
}

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1).cloned())
}

fn db_path(args: &[String]) -> Result<PathBuf> {
    if let Some(p) = arg(args, "--db") {
        return Ok(PathBuf::from(p));
    }
    let loc = rbox::core::locate::locate_library().context("Couldn't find your rekordbox library")?;
    Ok(loc.db_path)
}

fn open(args: &[String]) -> Result<(MasterDb, PathBuf)> {
    let path = db_path(args)?;
    let db = MasterDb::new(&path).with_context(|| format!("Couldn't open {}", path.display()))?;
    Ok((db, path))
}

fn run(args: &[String]) -> Result<String> {
    match args.first().map(String::as_str) {
        Some("status") => {
            let (mut db, path) = open(args)?;
            let playlists = db.get_playlists()?;
            let tracks = db.get_contents()?;
            let top: Vec<String> = playlists
                .iter()
                .filter(|p| p.parent_id == ROOT)
                .map(|p| p.name.clone())
                .collect();
            Ok(serde_json::to_string(&Status {
                rekordbox_running: rbox::core::process::is_rekordbox_running(),
                db_path: path.display().to_string(),
                playlist_xml: db.playlist_xml_path().map(|p| p.display().to_string()),
                track_count: tracks.len(),
                playlist_count: playlists.len(),
                top_level: top,
            })?)
        }
        Some("dump") => {
            // Every playlist with its songs in order (title + path). Read-only.
            let (mut db, _) = open(args)?;
            let playlists = db.get_playlists()?;
            let mut out = vec![];
            for p in playlists {
                let mut songs = db.get_playlist_songs(&p.id)?;
                songs.sort_by_key(|s| s.track_no);
                let ids: Vec<&str> = songs.iter().map(|s| s.content_id.as_str()).collect();
                let contents = db.get_contents_by_ids(&ids)?;
                let by: HashMap<&str, _> = contents.iter().map(|c| (c.id.as_str(), c)).collect();
                let titles: Vec<String> = ids
                    .iter()
                    .map(|i| by.get(i).and_then(|c| c.title.clone()).unwrap_or_else(|| format!("#{i}")))
                    .collect();
                out.push(serde_json::json!({
                    "id": p.id, "name": p.name, "parent": p.parent_id,
                    "folder": p.attribute == PlaylistType::Folder, "seq": p.seq, "songs": titles,
                }));
            }
            Ok(serde_json::to_string(&out)?)
        }
        Some("usb-read") => {
            // What rekordbox put on a USB stick: playlists (in order) from its OneLibrary database.
            // Reads a temporary copy so nothing is ever written to the stick.
            let root = PathBuf::from(arg(args, "--path").ok_or_else(|| anyhow!("--path is required"))?);
            let rb = root.join("PIONEER").join("rekordbox");
            let one = rb.join("exportLibrary.db");
            let legacy = rb.join("export.pdb");
            let mut playlists = vec![];
            let mut track_count = 0usize;
            if one.exists() {
                let tmp = std::env::temp_dir().join(format!("stickmate-usb-{}.db", std::process::id()));
                std::fs::copy(&one, &tmp).context("Couldn't read the stick's rekordbox library")?;
                // rekordbox keeps recent changes in the -wal file until it closes the library: copy that too.
                for ext in ["-wal", "-shm"] {
                    let side = PathBuf::from(format!("{}{}", one.display(), ext));
                    if side.exists() { let _ = std::fs::copy(&side, format!("{}{}", tmp.display(), ext)); }
                }
                let result = (|| -> Result<()> {
                    // Plain SQL (rbox's typed models choke on blank dates that rekordbox writes).
                    use diesel::prelude::*;
                    use diesel::sql_types::{BigInt, Integer, Nullable, Text};
                    #[derive(QueryableByName)]
                    struct Pl {
                        #[diesel(sql_type = BigInt)] playlist_id: i64,
                        #[diesel(sql_type = Text)] name: String,
                        #[diesel(sql_type = Integer)] attribute: i32,
                        #[diesel(sql_type = BigInt)] playlist_id_parent: i64,
                    }
                    #[derive(QueryableByName)]
                    struct Song { #[diesel(sql_type = Nullable<Text>)] title: Option<String> }
                    #[derive(QueryableByName)]
                    struct Count { #[diesel(sql_type = BigInt)] n: i64 }
                    let mut conn = rbox::onelib::establish_connection(&tmp, &Default::default())?;
                    track_count = diesel::sql_query("SELECT COUNT(*) AS n FROM content").get_result::<Count>(&mut conn)?.n as usize;
                    let all: Vec<Pl> = diesel::sql_query(
                        "SELECT playlist_id, name, attribute, playlist_id_parent FROM playlist ORDER BY playlist_id_parent, sequenceNo")
                        .load(&mut conn)?;
                    let names: HashMap<i64, String> = all.iter().map(|p| (p.playlist_id, p.name.clone())).collect();
                    for p in &all {
                        let folder = p.attribute == 1;
                        let songs: Vec<String> = if folder { vec![] } else {
                            diesel::sql_query("SELECT c.title FROM playlist_content pc JOIN content c ON c.content_id = pc.content_id WHERE pc.playlist_id = ? ORDER BY pc.sequenceNo")
                                .bind::<BigInt, _>(p.playlist_id)
                                .load::<Song>(&mut conn)?
                                .into_iter().map(|s| s.title.unwrap_or_default()).collect()
                        };
                        playlists.push(serde_json::json!({
                            "id": p.playlist_id, "name": p.name, "folder": folder,
                            "parent": names.get(&p.playlist_id_parent), "songs": songs,
                        }));
                    }
                    Ok(())
                })();
                for ext in ["", "-wal", "-shm"] {
                    let _ = std::fs::remove_file(format!("{}{}", tmp.display(), ext));
                }
                result?;
            }
            Ok(serde_json::json!({
                "hasOneLibrary": one.exists(), "hasLegacyLibrary": legacy.exists(),
                "trackCount": track_count, "playlists": playlists,
            }).to_string())
        }
        Some("remove-empty-folder") => {
            // Removes one EMPTY folder (e.g. a stray "Stickmate" folder). Refuses anything with contents.
            let id = arg(args, "--id").ok_or_else(|| anyhow!("--id is required"))?;
            let backup_dir = arg(args, "--backup-dir").ok_or_else(|| anyhow!("--backup-dir is required"))?;
            if rbox::core::process::is_rekordbox_running() {
                bail!("REKORDBOX_RUNNING: Quit rekordbox first.");
            }
            let path = db_path(args)?;
            let (mut db, _) = open(args)?;
            let p = db.get_playlist_by_id(&id)?.ok_or_else(|| anyhow!("No playlist with id {id}"))?;
            if p.attribute != PlaylistType::Folder { bail!("{} isn't a folder — not removed", p.name); }
            if !db.get_playlist_children(&id)?.is_empty() { bail!("Folder {} isn't empty — not removed", p.name); }
            let b = backup(&path, Path::new(&backup_dir), 10)?;
            db.delete_playlist(&id)?;
            Ok(serde_json::json!({ "removed": p.name, "backup": b.display().to_string() }).to_string())
        }
        Some("backup") => {
            let path = db_path(args)?;
            let dest = arg(args, "--dest").ok_or_else(|| anyhow!("--dest is required"))?;
            let keep: usize = arg(args, "--keep").and_then(|k| k.parse().ok()).unwrap_or(10);
            let dir = backup(&path, Path::new(&dest), keep)?;
            Ok(serde_json::json!({ "backup": dir.display().to_string() }).to_string())
        }
        Some("restore") => {
            if rbox::core::process::is_rekordbox_running() {
                bail!("REKORDBOX_RUNNING: Quit rekordbox first, then restore.");
            }
            let path = db_path(args)?;
            let from = PathBuf::from(arg(args, "--backup").ok_or_else(|| anyhow!("--backup is required"))?);
            restore(&from, &path)?;
            Ok(serde_json::json!({ "restored": from.display().to_string() }).to_string())
        }
        Some("apply") => {
            let plan_path = arg(args, "--plan").ok_or_else(|| anyhow!("--plan is required"))?;
            let backup_dir = arg(args, "--backup-dir").ok_or_else(|| anyhow!("--backup-dir is required"))?;
            let plan: Plan =
                serde_json::from_slice(&std::fs::read(&plan_path)?).context("The plan file isn't valid")?;
            let path = db_path(args)?;
            // Writing to a *copy* (tests) is allowed while rekordbox is open; the real library never is.
            let real = rbox::core::locate::locate_library().map(|l| l.db_path).ok();
            let is_copy = arg(args, "--db").is_some() && real.as_ref().map_or(true, |r| r != &path);
            if rbox::core::process::is_rekordbox_running() && !is_copy {
                bail!("REKORDBOX_RUNNING: Quit rekordbox so Stickmate can update it.");
            }
            // Backup first — always.
            let backup_to = backup(&path, Path::new(&backup_dir), 10)?;
            let (mut db, _) = open(args)?;
            if is_copy { db.set_unsafe_writes(true); }
            let mut result = apply(&mut db, &plan)?;
            result.backup = backup_to.display().to_string();
            Ok(serde_json::to_string(&result)?)
        }
        _ => bail!("usage: stickmate-rekordbox status|backup|apply|restore"),
    }
}

/// Copies master.db (+ its WAL/SHM if present) and masterPlaylists6.xml into a timestamped folder.
fn backup(db: &Path, dest: &Path, keep: usize) -> Result<PathBuf> {
    let stamp = chrono::Local::now().format("%Y-%m-%d_%H%M%S%.3f").to_string();
    let dir = dest.join(format!("rekordbox-{stamp}"));
    std::fs::create_dir_all(&dir)?;
    let parent = db.parent().ok_or_else(|| anyhow!("bad db path"))?;
    let name = db.file_name().unwrap().to_string_lossy().to_string();
    for f in [name.clone(), format!("{name}-wal"), format!("{name}-shm"), "masterPlaylists6.xml".into()] {
        let src = parent.join(&f);
        if src.exists() {
            std::fs::copy(&src, dir.join(&f)).with_context(|| format!("Backup of {f} failed"))?;
        }
    }
    // Verify the copy is complete before we allow any write.
    let a = std::fs::metadata(db)?.len();
    let b = std::fs::metadata(dir.join(&name))?.len();
    if a != b {
        bail!("Backup looks incomplete ({a} vs {b} bytes) — nothing was changed.");
    }
    // Prune old backups (keep newest `keep`).
    let mut olds: Vec<PathBuf> = std::fs::read_dir(dest)?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.file_name().map_or(false, |n| n.to_string_lossy().starts_with("rekordbox-")))
        .collect();
    olds.sort();
    while olds.len() > keep {
        let old = olds.remove(0);
        let _ = std::fs::remove_dir_all(old);
    }
    Ok(dir)
}

fn restore(from: &Path, db: &Path) -> Result<()> {
    let parent = db.parent().ok_or_else(|| anyhow!("bad db path"))?;
    let name = db.file_name().unwrap().to_string_lossy().to_string();
    if !from.join(&name).exists() {
        bail!("That backup doesn't contain {name}");
    }
    for f in [format!("{name}-wal"), format!("{name}-shm")] {
        let _ = std::fs::remove_file(parent.join(&f));
    }
    for f in [name.clone(), format!("{name}-wal"), format!("{name}-shm"), "masterPlaylists6.xml".into()] {
        let src = from.join(&f);
        if src.exists() {
            std::fs::copy(&src, parent.join(&f))?;
        }
    }
    Ok(())
}

fn apply(db: &mut MasterDb, plan: &Plan) -> Result<ApplyResult> {
    let mut res = ApplyResult::default();
    let mut owned: HashSet<String> = plan.owned_ids.iter().cloned().collect();
    let all = db.get_playlists()?;
    let by_id: HashMap<String, _> = all.iter().map(|p| (p.id.clone(), p.clone())).collect();

    // 1. Our root folder: reuse only if we own it and it's still a folder.
    // No record of it (e.g. Stickmate was reinstalled)? Reuse an existing top-level folder with our
    // name rather than making a second one, and take over the playlists in it whose names we plan.
    let mut plan_root = plan.root_folder_id.clone();
    if plan_root.as_ref().and_then(|id| by_id.get(id)).is_none() {
        if let Some(existing) = all.iter().find(|p| p.parent_id == ROOT && p.attribute == PlaylistType::Folder && p.name == plan.root_folder_name) {
            owned.insert(existing.id.clone());
            let planned: HashSet<&String> = plan.playlists.iter().map(|p| &p.name).collect();
            for child in all.iter().filter(|c| c.parent_id == existing.id) {
                if child.attribute == PlaylistType::List && planned.contains(&child.name) { owned.insert(child.id.clone()); }
            }
            res.warnings.push(format!("Reused the existing \"{}\" folder in rekordbox", existing.name));
            plan_root = Some(existing.id.clone());
        }
    }
    let root_id = match plan_root.as_ref().and_then(|id| by_id.get(id)) {
        Some(p) if owned.contains(&p.id) && p.attribute == PlaylistType::Folder => {
            if p.name != plan.root_folder_name {
                db.rename_playlist(&p.id, plan.root_folder_name.clone())?;
            }
            p.id.clone()
        }
        _ => {
            let f = db.create_playlist_folder(plan.root_folder_name.clone(), Some(ROOT.into()), None)?;
            owned.insert(f.id.clone());
            res.playlists_created += 1;
            f.id
        }
    };
    res.root_folder_id = root_id.clone();

    // 2. Collection entries for every planned track (added once, reused by path).
    let mut content_ids: HashMap<String, String> = HashMap::new();
    let mut seen_paths = HashSet::new();
    let tracks: Vec<PlannedTrack> = plan
        .playlists
        .iter()
        .flat_map(|p| p.tracks.iter().cloned())
        .filter(|t| seen_paths.insert(t.path.clone()))
        .collect();
    for t in &tracks {
        if !Path::new(&t.path).exists() {
            res.warnings.push(format!("Missing file, skipped: {}", t.path));
            continue;
        }
        let id = match db.get_content_by_path(&t.path)? {
            Some(c) => c.id,
            None => {
                let c = add_track(db, t)?;
                res.tracks_added_to_collection += 1;
                c
            }
        };
        content_ids.insert(t.path.clone(), id);
    }

    // 3. Playlists under our root.
    for p in &plan.playlists {
        let existing = p
            .rekordbox_id
            .as_ref()
            .and_then(|id| by_id.get(id))
            .or_else(|| all.iter().find(|c| c.parent_id == root_id && c.name == p.name && owned.contains(&c.id)))
            .filter(|pl| owned.contains(&pl.id) && pl.attribute == PlaylistType::List && pl.parent_id == root_id);
        let pl_id = match existing {
            Some(pl) => {
                if pl.name != p.name {
                    db.rename_playlist(&pl.id, p.name.clone())?;
                }
                pl.id.clone()
            }
            None => {
                let pl = db.create_playlist(p.name.clone(), Some(root_id.clone()), None, None, None)?;
                owned.insert(pl.id.clone());
                res.playlists_created += 1;
                pl.id
            }
        };
        let desired: Vec<String> = p.tracks.iter().filter_map(|t| content_ids.get(&t.path).cloned()).collect();
        sync_songs(db, &pl_id, &desired, &mut res)?;
        res.playlist_ids.insert(p.key.clone(), pl_id);
    }

    // 4. Optional "USB" folder: mirror playlists holding exactly the ticked ones.
    if let Some(usb) = &plan.usb_folder {
        let usb_id = match usb.rekordbox_id.as_ref().and_then(|id| by_id.get(id)) {
            Some(p) if owned.contains(&p.id) && p.attribute == PlaylistType::Folder => p.id.clone(),
            _ => {
                let f = db.create_playlist_folder(usb.name.clone(), Some(root_id.clone()), Some(1))?;
                owned.insert(f.id.clone());
                res.playlists_created += 1;
                f.id
            }
        };
        let current = db.get_playlist_children(&usb_id)?;
        let mut keep_children: HashSet<String> = HashSet::new();
        // The planned playlist `key` as a mirror called `name` inside `parent`; reuses `existing` if it's still there.
        let put_mirror = |db: &mut MasterDb,
                              parent: &String,
                              siblings: &[DjmdPlaylist],
                              existing: Option<&String>,
                              key: &String,
                              owned: &mut HashSet<String>,
                              res: &mut ApplyResult|
         -> Result<Option<String>> {
            let Some(src) = plan.playlists.iter().find(|p| &p.key == key) else { return Ok(None) };
            let mid = match existing.filter(|id| owned.contains(*id) && siblings.iter().any(|c| &c.id == *id)) {
                Some(id) => {
                    if siblings.iter().any(|c| &c.id == id && c.name != src.name) {
                        db.rename_playlist(id, src.name.clone())?;
                    }
                    id.clone()
                }
                None => {
                    let pl = db.create_playlist(src.name.clone(), Some(parent.clone()), None, None, None)?;
                    owned.insert(pl.id.clone());
                    res.playlists_created += 1;
                    pl.id
                }
            };
            let desired: Vec<String> = src.tracks.iter().filter_map(|t| content_ids.get(&t.path).cloned()).collect();
            sync_songs(db, &mid, &desired, res)?;
            Ok(Some(mid))
        };
        match &usb.groups {
            Some(groups) => {
                for g in groups {
                    let existing = g
                        .rekordbox_id
                        .as_ref()
                        .filter(|id| owned.contains(*id))
                        .and_then(|id| current.iter().find(|c| &c.id == id && c.attribute == PlaylistType::Folder));
                    let gid = match existing {
                        Some(f) => {
                            if f.name != g.name {
                                db.rename_playlist(&f.id, g.name.clone())?;
                            }
                            f.id.clone()
                        }
                        None => {
                            let f = db.create_playlist_folder(g.name.clone(), Some(usb_id.clone()), None)?;
                            owned.insert(f.id.clone());
                            res.playlists_created += 1;
                            f.id
                        }
                    };
                    keep_children.insert(gid.clone());
                    let inside = db.get_playlist_children(&gid)?;
                    let mut keep_inside = HashSet::new();
                    for key in &g.playlist_keys {
                        let mkey = format!("{}\u{1f}{}", g.key, key);
                        if let Some(mid) = put_mirror(db, &gid, &inside, usb.mirror_ids.get(&mkey), key, &mut owned, &mut res)? {
                            keep_inside.insert(mid.clone());
                            res.usb_mirror_ids.insert(mkey, mid);
                        }
                    }
                    for c in &inside {
                        if !keep_inside.contains(&c.id) && owned.contains(&c.id) {
                            db.delete_playlist(&c.id)?;
                            owned.remove(&c.id);
                            res.playlists_deleted += 1;
                        }
                    }
                    res.usb_group_ids.insert(g.key.clone(), gid);
                }
            }
            None => {
                for key in &usb.playlist_keys {
                    if let Some(mid) = put_mirror(db, &usb_id, &current, usb.mirror_ids.get(key), key, &mut owned, &mut res)? {
                        keep_children.insert(mid.clone());
                        res.usb_mirror_ids.insert(key.clone(), mid);
                    }
                }
            }
        }
        // Anything else of ours in the USB folder (unticked playlists, deleted gig folders, or the other layout).
        // A folder is only removed when everything in it is ours.
        for c in &current {
            if keep_children.contains(&c.id) || !owned.contains(&c.id) {
                continue;
            }
            if c.attribute == PlaylistType::Folder {
                let inside = db.get_playlist_children(&c.id)?;
                if inside.iter().any(|x| !owned.contains(&x.id)) {
                    res.warnings.push(format!("Kept the folder \"{}\" in rekordbox: it has playlists Stickmate didn't make.", c.name));
                    continue;
                }
                for x in &inside {
                    owned.remove(&x.id);
                }
            }
            db.delete_playlist(&c.id)?;
            owned.remove(&c.id);
            res.playlists_deleted += 1;
        }
        res.usb_folder_id = Some(usb_id);
    }

    // 5. Remove owned playlists directly under our root that are no longer planned.
    if plan.delete_unlisted {
        let keep: HashSet<String> =
            res.playlist_ids.values().cloned().chain(res.usb_folder_id.clone()).collect();
        for child in db.get_playlist_children(&root_id)? {
            if !keep.contains(&child.id) && owned.contains(&child.id) && child.attribute == PlaylistType::List {
                db.delete_playlist(&child.id)?;
                owned.remove(&child.id);
                res.playlists_deleted += 1;
            }
        }
    }

    let mut ids: Vec<String> = owned.into_iter().collect();
    ids.sort();
    res.owned_ids = ids;
    Ok(res)
}

/// Makes a playlist's songs exactly `desired` (content IDs, in order), changing as little as possible.
fn sync_songs(db: &mut MasterDb, playlist_id: &String, desired: &[String], res: &mut ApplyResult) -> Result<()> {
    let mut songs = db.get_playlist_songs(playlist_id)?;
    songs.sort_by_key(|s| s.track_no);
    let want: HashSet<&String> = desired.iter().collect();

    // Remove songs no longer wanted, and duplicates.
    let mut seen = HashSet::new();
    let mut remove = vec![];
    for s in &songs {
        if !want.contains(&s.content_id) || !seen.insert(s.content_id.clone()) {
            remove.push(s.id.clone());
        }
    }
    if !remove.is_empty() {
        db.delete_playlist_songs(remove.iter().map(String::as_str).collect())?;
        res.songs_removed += remove.len();
    }

    // Add missing at the end (order fixed below).
    let mut current: HashMap<String, String> = db
        .get_playlist_songs(playlist_id)?
        .into_iter()
        .map(|s| (s.content_id, s.id))
        .collect();
    for cid in desired {
        if !current.contains_key(cid) {
            let n = current.len() as i32 + 1;
            let s = db.create_playlist_song(playlist_id, cid, Some(n))?;
            current.insert(cid.clone(), s.id);
            res.songs_added += 1;
        }
    }

    // Reorder if needed.
    let mut now = db.get_playlist_songs(playlist_id)?;
    now.sort_by_key(|s| s.track_no);
    let now_order: Vec<&String> = now.iter().map(|s| &s.content_id).collect();
    let want_order: Vec<&String> = desired.iter().collect();
    if now_order != want_order {
        let ordered: Vec<&str> = desired.iter().filter_map(|c| current.get(c)).map(String::as_str).collect();
        db.move_playlist_songs(ordered, 1)?;
        res.playlists_reordered += 1;
    }
    Ok(())
}

fn add_track(db: &mut MasterDb, t: &PlannedTrack) -> Result<String> {
    let mut item = NewDjmdContent::new(t.path.clone()).title(t.title.clone());
    if let Some(a) = t.artist.as_ref().filter(|a| !a.is_empty()) {
        let artist = match db.get_artist_by_name(a)? {
            Some(x) => x,
            None => db.create_artist(a.clone())?,
        };
        item = item.artist_id(artist.id);
    }
    if let Some(g) = t.genre.as_ref().filter(|g| !g.is_empty()) {
        let genre = match db.get_genre_by_name(g)? {
            Some(x) => x,
            None => db.create_genre(g.clone())?,
        };
        item = item.genre_id(genre.id);
    }
    if let Some(b) = t.bpm {
        item = item.bpm((b * 100.0).round() as i64);
    }
    if let Some(l) = t.length_seconds {
        item = item.length(l.round() as i32);
    }
    if let Some(c) = &t.comment {
        item = item.commnt(c.clone());
    }
    if let Some(y) = t.year {
        item = item.release_year(y);
    }
    if let Some(br) = t.bit_rate {
        item = item.bit_rate(br);
    }
    let content = db.add_content(item)?;
    if let Some(k) = t.key.as_ref().filter(|k| !k.is_empty()) {
        db.update_content_key(&content.id, k)?;
    }
    Ok(content.id)
}
