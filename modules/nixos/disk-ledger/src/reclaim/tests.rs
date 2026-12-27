use super::*;
use std::fs;
use std::process::Command;
use std::time::{Duration, SystemTime};

struct Fixture {
    base: String,
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.base);
    }
}

fn fixture(name: &str) -> Fixture {
    let base = std::env::temp_dir()
        .join(format!("ledger-fixture-{name}-{}", std::process::id()))
        .to_string_lossy()
        .into_owned();
    let _ = fs::remove_dir_all(&base);
    fs::create_dir_all(&base).unwrap();
    Fixture { base }
}

fn git(args: &[&str]) {
    let status = Command::new("git")
        .args([
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@t",
            "-c",
            "init.defaultBranch=main",
        ])
        .args(args)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("HOME", "/nonexistent")
        .output()
        .unwrap();
    assert!(
        status.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&status.stderr)
    );
}

fn make(path: &str, file: bool) {
    if file {
        fs::write(path, "x").unwrap();
    } else {
        fs::create_dir_all(path).unwrap();
        fs::write(format!("{path}/f"), "x").unwrap();
    }
}

fn age(root: &str, skip: &str, when: SystemTime) {
    let times = fs::FileTimes::new().set_accessed(when).set_modified(when);
    let mut stack = vec![root.to_string()];
    let mut all = Vec::new();
    while let Some(dir) = stack.pop() {
        for entry in fs::read_dir(&dir).unwrap() {
            let entry = entry.unwrap();
            let path = entry.path().to_string_lossy().into_owned();
            let kind = entry.file_type().unwrap();
            if kind.is_symlink() {
                continue;
            }
            if kind.is_dir() {
                stack.push(path.clone());
            }
            all.push(path);
        }
    }
    all.sort_by_key(|path| std::cmp::Reverse(path.len()));
    for path in all {
        if !path.starts_with(skip) {
            fs::File::open(&path).unwrap().set_times(times).unwrap();
        }
    }
}

fn me() -> String {
    user_name(unsafe { libc::geteuid() }).expect("current user has a passwd entry")
}

fn temp_work(path: &str, detail: Map<String, Value>) -> Work {
    Work {
        kind: Kind::Temp,
        path: path.into(),
        links: Vec::new(),
        files: vec![path.into()],
        freed: 0,
        last_used: 0,
        detail,
        store: Vec::new(),
    }
}

#[test]
fn tmp_entries_are_classified_and_rechecked() {
    let fx = fixture("tmp");
    let tmp = format!("{}/tmp", fx.base);
    fs::create_dir_all(&tmp).unwrap();
    let own = format!("nix-develop-{}-7", std::process::id());
    let cases: Vec<(&str, &str)> = vec![
        ("nix-shell.AbCd12", "temp"),
        ("nix-999999-1", "temp"),
        (own.as_str(), "owner process alive"),
        ("hazel-thing", "temp?"),
        ("crbuild", "temp?"),
        ("unpushed", "temp?"),
        ("pushed-clean", "temp?"),
        ("held", "busy"),
        ("fresh", "temp?"),
        ("tmp.abcdefghij", "temp"),
        ("babel-xY12zz", "temp"),
        ("foo-0123abcd.log", "temp?"),
    ];
    for (name, _) in &cases {
        make(&format!("{tmp}/{name}"), name.ends_with(".log"));
    }
    git(&["init", "-q", &format!("{tmp}/unpushed/repo")]);
    git(&[
        "-C",
        &format!("{tmp}/unpushed/repo"),
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "x",
    ]);
    git(&["init", "-q", "--bare", &format!("{}/remote.git", fx.base)]);
    git(&[
        "clone",
        "-q",
        &format!("{}/remote.git", fx.base),
        &format!("{tmp}/pushed-clean/repo"),
    ]);
    git(&[
        "-C",
        &format!("{tmp}/pushed-clean/repo"),
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "x",
    ]);
    git(&[
        "-C",
        &format!("{tmp}/pushed-clean/repo"),
        "push",
        "-q",
        "origin",
        "HEAD",
    ]);
    age(
        &fx.base,
        &format!("{tmp}/fresh"),
        SystemTime::now() - Duration::from_secs(5 * 86400),
    );
    let held = fs::File::open(format!("{tmp}/held/f")).unwrap();

    let user = me();
    let mut model = Model::new(
        &format!("{}/home", fx.base),
        &user,
        None);
    model.tmp = tmp.clone();
    let busy = busy_paths();
    let items: HashMap<String, Item> = model
        .tmp_items(&[], &busy, &Walked)
        .into_iter()
        .map(|item| (basename(&item.path).to_string(), item))
        .collect();
    model.now = sys::now() as i64 + 60;
    let scope = model.scope();
    let mut failures = Vec::new();
    for (name, want) in &cases {
        let path = format!("{tmp}/{name}");
        let got = match items.get(*name) {
            Some(item) if item.detail["pattern"] == Value::Bool(true) => "temp".to_string(),
            Some(_) => "temp?".to_string(),
            None if busy.contains(&path) => "busy".to_string(),
            None => model
                .protected
                .get(&path)
                .cloned()
                .unwrap_or_else(|| "skipped".into()),
        };
        if got != *want {
            failures.push(format!("{name}: want {want}, got {got}"));
        }
        if let Some(item) = items.get(*name) {
            if let Some(refusal) = scope.refusal(&Work::of(item), &busy, &[], &process_starts()) {
                failures.push(format!(
                    "{name}: candidate refused by the executor: {refusal}"
                ));
            }
        }
    }
    for name in ["held", own.as_str()] {
        let path = format!("{tmp}/{name}");
        if scope
            .refusal(&temp_work(&path, Map::new()), &busy, &[], &process_starts())
            .is_none()
        {
            failures.push(format!("{name}: executor allowed an active entry"));
        }
    }
    let outside = format!("{}/home/notes", fx.base);
    fs::create_dir_all(&outside).unwrap();
    if scope
        .refusal(
            &temp_work(&outside, Map::new()),
            &busy,
            &[],
            &process_starts(),
        )
        .is_none()
    {
        failures.push("executor allowed a path outside tmp".into());
    }
    drop(held);
    assert!(failures.is_empty(), "{failures:#?}");
}

#[test]
fn everything_in_cache_but_roots_is_reclaimable() {
    let fx = fixture("cache");
    let cache = format!("{}/home/.cache", fx.base);
    for name in [
        "mesa_shader_cache",
        "wake-peer",
        "nix-gcroots",
        "zoom/qmlcache",
        "zoom/qtpipelinecache-x",
        "khelpcenter/qmlcache",
        "khelpcenter/index",
    ] {
        fs::create_dir_all(format!("{cache}/{name}")).unwrap();
    }
    fs::write(format!("{cache}/rofi-entry-history.txt"), "h").unwrap();
    let mut model = Model::new(
        &format!("{}/home", fx.base),
        &me(),
        None);
    model.tmp = format!("{}/tmp", fx.base);
    model.now = sys::now() as i64 + 60;
    let scope = model.scope();
    let mut failures = Vec::new();
    for (name, known) in [
        ("mesa_shader_cache", true),
        ("zoom", true),
        ("khelpcenter", true),
        ("wake-peer", true),
        ("rofi-entry-history.txt", true),
        ("nix-gcroots", false),
    ] {
        let path = format!("{cache}/{name}");
        if cache_known(&path) != known {
            failures.push(format!("{name}: cache_known should be {known}"));
        }
        let work = Work {
            kind: Kind::Cache,
            path: path.clone(),
            links: Vec::new(),
            files: vec![path],
            freed: 0,
            last_used: 0,
            detail: Map::new(),
            store: Vec::new(),
        };
        if scope
            .refusal(&work, &HashSet::new(), &[], &process_starts())
            .is_some()
            == known
        {
            failures.push(format!(
                "{name}: executor decision disagrees with cache_known"
            ));
        }
    }
    for (name, inside) in [
        ("mesa_shader_cache/deep/x", true),
        ("nix-gcroots/x", false),
        ("wake-peer/x", true),
        ("mesa_shader_cache/../wake-peer", false),
    ] {
        let path = format!("{cache}/{name}");
        fs::create_dir_all(&path).unwrap();
        let work = Work {
            kind: Kind::Cache,
            path: path.clone(),
            links: Vec::new(),
            files: vec![path],
            freed: 0,
            last_used: 0,
            detail: Map::new(),
            store: Vec::new(),
        };
        if scope
            .refusal(&work, &HashSet::new(), &[], &process_starts())
            .is_none()
            != inside
        {
            failures.push(format!("{name}: inside a known cache should be {inside}"));
        }
    }
    assert!(failures.is_empty(), "{failures:#?}");
}

#[test]
fn kind_weight_fades_over_a_month() {
    let now = 1_000 * 86400;
    let at = |days: f64| now as f64 - days * 86400.0;
    let score = |kind: Kind, days: f64| Item::new(kind, "x", at(days)).score(now);
    assert!(score(Kind::Cache, 1.0) > score(Kind::Download, 13.0));
    assert!(score(Kind::Dead, 1.0) > score(Kind::Cache, 13.0));
    assert!(score(Kind::Temp, 1.0) > score(Kind::Download, 13.0));
    assert!(score(Kind::Cache, 30.0) > score(Kind::Download, 30.0));
    assert!(score(Kind::Download, 30.0) > score(Kind::Cache, 10.0));
    assert!(score(Kind::Download, 90.0) > score(Kind::Dead, 60.0));
    let hours = |count: f64| count / 24.0;
    assert!(score(Kind::Download, 1.0) > score(Kind::Dead, hours(1.0)));
    assert!(score(Kind::Download, hours(1.0)) > score(Kind::Dead, hours(0.1)));
    assert!(score(Kind::Dead, hours(6.0)) > score(Kind::Download, 13.0));
    for kind in [Kind::Dead, Kind::Cache, Kind::Temp, Kind::Download, Kind::Repo] {
        let ages: Vec<f64> = (1..2000)
            .map(|step| step as f64 / 1440.0)
            .chain((1..400).map(|step| 2.0 + step as f64 * 0.25))
            .collect();
        for pair in ages.windows(2) {
            assert!(
                score(kind, pair[1]) > score(kind, pair[0]),
                "{} at {} days",
                kind.name(),
                pair[1]
            );
        }
    }
}

#[test]
fn clone_shrinks_and_restores() {
    let fixture = fixture("clone");
    let base = &fixture.base;
    let remote = format!("{base}/remote.git");
    let repo = format!("{base}/work");
    let read = |name: &str| fs::read_to_string(format!("{repo}/{name}")).unwrap();
    let user = user_name(unsafe { libc::getuid() }).unwrap();
    git(&["init", "--bare", &remote]);
    git(&["init", &repo]);
    git(&[
        "-C",
        &repo,
        "config",
        &format!("url.{remote}.insteadOf"),
        "https://example.invalid/x.git",
    ]);
    git(&[
        "-C",
        &repo,
        "remote",
        "add",
        "origin",
        "https://example.invalid/x.git",
    ]);
    fs::create_dir_all(format!("{repo}/src/deep")).unwrap();
    fs::write(format!("{repo}/src/deep/a.txt"), "a\n").unwrap();
    fs::write(format!("{repo}/b.txt"), "b\n").unwrap();
    fs::write(format!("{repo}/c.txt"), "c\n").unwrap();
    git(&["-C", &repo, "add", "."]);
    git(&["-C", &repo, "commit", "-m", "one"]);
    assert!(clone_state(&repo, &user)
        .err()
        .unwrap()
        .contains("unpushed"));
    git(&["-C", &repo, "push", "origin", "main"]);
    fs::write(format!("{repo}/src/deep/a.txt"), "a2\n").unwrap();
    git(&["-C", &repo, "commit", "-q", "-am", "two"]);
    git(&["-C", &repo, "tag", "-a", "local", "-m", "t"]);
    fs::write(format!("{repo}/b.txt"), "changed\n").unwrap();
    fs::write(format!("{repo}/c.txt"), "staged\n").unwrap();
    git(&["-C", &repo, "add", "c.txt"]);
    fs::write(format!("{repo}/new.txt"), "untracked\n").unwrap();
    let state = clone_state(&repo, &user).ok().unwrap();
    assert_eq!(state.dirty, 3);
    assert_eq!(state.unpushed, 1);
    assert_eq!(state.clean, vec!["src/deep/a.txt".to_string()]);
    std::thread::sleep(Duration::from_secs(3));
    let (uid, gid) = user_ids(&user).unwrap();
    shrink_clone(&repo, &user, uid, gid).unwrap();
    assert!(!lexists(&format!("{repo}/src")));
    assert!(!lexists(&format!("{repo}/.git/index")));
    assert_eq!(read("b.txt"), "changed\n");
    assert_eq!(read("new.txt"), "untracked\n");
    assert_eq!(clone_state(&repo, &user).err().unwrap(), "shrunk");
    let restored = Command::new("bash")
        .arg(format!("{repo}/.git/ledger/restore"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .output()
        .unwrap();
    assert!(
        restored.status.success(),
        "{}",
        String::from_utf8_lossy(&restored.stderr)
    );
    assert_eq!(read("src/deep/a.txt"), "a2\n");
    let log = Command::new("git")
        .args(["-C", &repo, "log", "--format=%s", "local"])
        .output()
        .unwrap();
    assert_eq!(String::from_utf8_lossy(&log.stdout), "two\none\n");
    assert_eq!(read("b.txt"), "changed\n");
    let status = Command::new("git")
        .args(["-C", &repo, "status", "--porcelain"])
        .output()
        .unwrap();
    let status = String::from_utf8_lossy(&status.stdout);
    assert!(
        status.contains(" M b.txt") && status.contains("M  c.txt") && status.contains("?? new.txt"),
        "{status}"
    );
}

#[test]
fn clone_with_submodule_shrinks_and_restores() {
    let fixture = fixture("submodule");
    let base = &fixture.base;
    let user = user_name(unsafe { libc::getuid() }).unwrap();
    let repo = format!("{base}/work");
    let sub = format!("{repo}/lib");
    let source = format!("{base}/lib-src");
    let read = |path: &str| fs::read_to_string(path).unwrap();
    let url = |name: &str| format!("https://example.invalid/{name}.git");
    let alias = |dir: &str, name: &str| {
        git(&[
            "-C",
            dir,
            "config",
            &format!("url.{base}/{name}.git.insteadOf"),
            &url(name),
        ])
    };
    for name in ["lib", "top"] {
        git(&["init", "--bare", &format!("{base}/{name}.git")]);
    }
    git(&["init", &source]);
    fs::write(format!("{source}/lib.txt"), "lib\n").unwrap();
    git(&["-C", &source, "add", "."]);
    git(&["-C", &source, "commit", "-m", "lib"]);
    git(&["-C", &source, "push", &format!("{base}/lib.git"), "main"]);
    git(&["init", &repo]);
    alias(&repo, "top");
    git(&["-C", &repo, "remote", "add", "origin", &url("top")]);
    fs::write(format!("{repo}/top.txt"), "top\n").unwrap();
    git(&[
        "-c",
        &format!("url.{base}/lib.git.insteadOf={}", url("lib")),
        "-c",
        "protocol.file.allow=always",
        "-C",
        &repo,
        "submodule",
        "add",
        &url("lib"),
        "lib",
    ]);
    alias(&sub, "lib");
    git(&["-C", &repo, "add", "."]);
    git(&["-C", &repo, "commit", "-m", "top"]);
    git(&["-C", &repo, "push", "origin", "main"]);
    fs::write(format!("{sub}/lib.txt"), "lib2\n").unwrap();
    git(&["-C", &sub, "commit", "-qam", "lib2"]);
    git(&["-C", &sub, "push", "origin", "main"]);
    fs::write(format!("{sub}/lib.txt"), "lib3\n").unwrap();
    git(&["-C", &sub, "commit", "-qam", "lib3"]);
    fs::write(format!("{sub}/notes.txt"), "untracked\n").unwrap();
    fs::create_dir_all(format!("{repo}/.git/ledger")).unwrap();
    fs::write(format!("{repo}/.git/ledger/refs"), "half written").unwrap();
    let state = clone_state(&repo, &user).expect("clone state");
    assert_eq!(state.submodules.len(), 1);
    assert_eq!(state.submodules[0].0, sub);
    assert_eq!(state.submodules[0].1.clean, vec!["lib.txt".to_string()]);
    assert_eq!((state.unpushed, state.unpushed_everywhere()), (0, 1));
    std::thread::sleep(Duration::from_secs(3));
    let mut work = Work {
        kind: Kind::Repo,
        path: repo.clone(),
        links: Vec::new(),
        files: state.object_stores(),
        freed: 1,
        last_used: 0,
        detail: Map::new(),
        store: Vec::new(),
    };
    assert_eq!(
        work.files,
        vec![
            format!("{repo}/.git/objects"),
            format!("{repo}/.git/modules/lib/objects")
        ]
    );
    let scope = Model::new(base, &user, None).scope();
    let refusal = |work: &Work| {
        Scope {
            measured: i64::MAX,
            ..scope.clone()
        }
        .refusal(work, &HashSet::new(), &[], &HashMap::new())
    };
    assert_eq!(refusal(&work), None);
    for wrong in [
        format!("{source}/.git/objects"),
        format!("{repo}/.git/../../lib-src/.git/objects"),
        format!("{repo}/lib"),
    ] {
        work.files = vec![wrong];
        assert_eq!(refusal(&work).as_deref(), Some("not a shrinkable clone"));
    }
    let (uid, gid) = user_ids(&user).unwrap();
    let blocker = format!("{repo}/.git/modules/lib/refs/heads/broken");
    fs::write(&blocker, format!("{}\n", "1".repeat(40))).unwrap();
    let failed = shrink_clone(&repo, &user, uid, gid).err().unwrap();
    assert!(failed.starts_with("submodule lib: "), "{failed}");
    assert_eq!(read(&format!("{repo}/top.txt")), "top\n");
    assert_eq!(read(&format!("{sub}/lib.txt")), "lib3\n");
    fs::remove_file(&blocker).unwrap();
    let mut unwritable = clone_state(&repo, &user).unwrap();
    unwritable.submodules[0].1.bundle = "refs/heads/missing\n".into();
    let failed = shrink_state(&repo, &unwritable, &user, uid, gid, sys::now());
    assert_eq!(
        failed.err().as_deref(),
        Some("submodule lib: could not write the restore state")
    );
    assert_eq!(read(&format!("{repo}/top.txt")), "top\n");
    assert!(!lexists(&format!("{repo}/.git/ledger")));
    assert!(!lexists(&format!("{repo}/.git/modules/lib/ledger")));
    shrink_clone(&repo, &user, uid, gid).unwrap();
    assert!(!lexists(&format!("{repo}/top.txt")));
    assert!(!lexists(&format!("{sub}/lib.txt")));
    assert!(lexists(&format!("{repo}/.git/modules/lib/ledger/restore")));
    assert!(!lexists(&format!("{repo}/.git/modules/lib/packed-refs")));
    assert_eq!(read(&format!("{sub}/notes.txt")), "untracked\n");
    assert_eq!(clone_state(&repo, &user).err().unwrap(), "shrunk");
    let restored = Command::new("bash")
        .arg(format!("{repo}/.git/ledger/restore"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .output()
        .unwrap();
    assert!(
        restored.status.success(),
        "{}",
        String::from_utf8_lossy(&restored.stderr)
    );
    assert_eq!(read(&format!("{repo}/top.txt")), "top\n");
    assert_eq!(read(&format!("{sub}/lib.txt")), "lib3\n");
    let status = |dir: &str| {
        let output = Command::new("git")
            .args(["-C", dir, "status", "--porcelain"])
            .output()
            .unwrap();
        String::from_utf8_lossy(&output.stdout).into_owned()
    };
    assert_eq!(status(&repo), " M lib\n");
    assert_eq!(status(&sub), "?? notes.txt\n");
    assert!(!lexists(&format!("{repo}/.git/modules/lib/ledger")));
}

#[test]
fn clone_urls() {
    assert!(
        network_url("git@github.com:o/r.git")
            && network_url("https://x/y")
            && !network_url("/srv/r.git")
            && !network_url("file:///r")
            && !network_url("../r")
    );
    assert_eq!(
        https_form("git@github.com:o/r.git").as_deref(),
        Some("https://github.com/o/r.git")
    );
    assert_eq!(
        https_form("ssh://git@host:22/o/r").as_deref(),
        Some("https://host/o/r")
    );
    assert!(
        clone_candidate("/home/u", "/home/u/src/x")
            && !clone_candidate("/home/u", "/home/u/.local/x")
            && !clone_candidate("/home/u", "/home/u")
    );
}

#[test]
fn games_use_last_play_or_install() {
    let fx = fixture("games");
    let home = format!("{}/home", fx.base);
    let apps = format!("{home}/.local/share/Steam/steamapps");
    let manifest = |id: &str, name: &str, dir: &str, played: i64| {
        fs::create_dir_all(format!("{apps}/common/{dir}")).unwrap();
        fs::write(format!("{apps}/appmanifest_{id}.acf"), format!("\"AppState\"\n{{\n\t\"appid\"\t\t\"{id}\"\n\t\"name\"\t\t\"{name}\"\n\t\"StateFlags\"\t\t\"4\"\n\t\"installdir\"\t\t\"{dir}\"\n\t\"LastPlayed\"\t\t\"{played}\"\n}}\n")).unwrap();
    };
    manifest("1", "Played Game", "Played", 4_000_000_000);
    manifest("2", "Fresh Game", "Fresh", 0);
    manifest("3", "Proton 9.0", "Proton 9.0", 0);
    manifest(
        "4",
        "Steamworks Common Redistributables",
        "Steamworks Shared",
        0,
    );
    fs::create_dir_all(format!("{apps}/shadercache/1")).unwrap();
    fs::create_dir_all(format!("{apps}/compatdata/1/pfx")).unwrap();
    fs::write(
        format!("{apps}/compatdata/1/config_info"),
        format!("9.0-203\n{apps}/common/Proton 9.0/files/share/fonts/\n"),
    )
    .unwrap();
    fs::write(format!("{apps}/compatdata/1/pfx/user.reg"), "").unwrap();
    fs::create_dir_all(format!("{home}/.local/share/Steam/userdata/7/config")).unwrap();
    fs::write(format!("{home}/.local/share/Steam/userdata/7/config/localconfig.vdf"), "\"UserLocalConfigStore\"\n{\n\t\"Software\"\n\t{\n\t\t\"apps\"\n\t\t{\n\t\t\t\"1\"\n\t\t\t{\n\t\t\t\t\"cloud\"\n\t\t\t\t{\n\t\t\t\t}\n\t\t\t\t\"LastPlayed\"\t\t\"1500000000\"\n\t\t\t}\n\t\t}\n\t}\n}\n").unwrap();
    let heroic = format!("{home}/.config/heroic");
    fs::create_dir_all(format!("{heroic}/legendaryConfig/legendary")).unwrap();
    fs::create_dir_all(format!("{heroic}/store")).unwrap();
    fs::create_dir_all(format!("{home}/Games/Heroic/Crab")).unwrap();
    fs::write(format!("{heroic}/legendaryConfig/legendary/installed.json"), format!("{{\"Crab\": {{\"title\": \"Crab Game\", \"install_path\": \"{home}/Games/Heroic/Crab\"}}, \"Out\": {{\"title\": \"Escape\", \"install_path\": \"{home}/elsewhere\"}}}}")).unwrap();
    fs::write(
        format!("{heroic}/store/timestamp.json"),
        "{\"Crab\": {\"lastPlayed\": \"2096-10-29T15:32:56.906Z\"}}",
    )
    .unwrap();
    let found = games(&home, "");
    let titles: Vec<&str> = found.iter().map(|game| game.title.as_str()).collect();
    assert_eq!(
        titles,
        ["Played Game", "Fresh Game", "Proton 9.0", "Crab Game"]
    );
    assert!(found[2].tool && !found[0].tool);
    assert_eq!(found[2].played, 1_500_000_000);
    let played = &found[0];
    assert_eq!(played.played, 4_000_000_000);
    assert!(
        played.files.contains(&format!("{apps}/shadercache/1"))
            && !played.files.iter().any(|file| file.contains("compatdata"))
    );
    assert!(found[1].played == 0 && found[1].installed > 0);
    assert_eq!(found[3].played, iso_seconds("2096-10-29T15:32:56Z"));
    assert_eq!(iso_seconds("1970-01-02T00:00:01Z"), 86401);
    let mut model = Model::new(&home, &me(), None);
    model.tmp = format!("{}/tmp", fx.base);
    model.now = sys::now() as i64 + 60;
    let scope = model.scope();
    let work = |path: String| Work {
        kind: Kind::Game,
        path: path.clone(),
        links: Vec::new(),
        files: vec![path],
        freed: 0,
        last_used: 0,
        detail: json!({"store": "none"}).as_object().cloned().unwrap(),
        store: Vec::new(),
    };
    if launcher_running("steam").is_none() && launcher_running("").is_none() {
        assert_eq!(
            scope.refusal(
                &work(format!("{apps}/common/Fresh")),
                &HashSet::new(),
                &[],
                &process_starts()
            ),
            None
        );
        assert_eq!(
            scope.refusal(
                &work(format!("{apps}/common/Proton 9.0")),
                &HashSet::new(),
                &[],
                &process_starts()
            ),
            None
        );
        assert!(scope
            .refusal(
                &work(format!("{apps}/common/Steamworks Shared")),
                &HashSet::new(),
                &[],
                &process_starts()
            )
            .is_some());
    }
    forget_heroic(&home, "Crab", &me()).unwrap();
    let left =
        fs::read_to_string(format!("{heroic}/legendaryConfig/legendary/installed.json")).unwrap();
    assert!(!left.contains("Crab") && left.contains("Escape"));
}

#[test]
#[ignore]
fn partial_shrink_of_a_copied_clone() {
    let Ok(repo) = std::env::var("LEDGER_TEST_REPO") else {
        return;
    };
    let user = std::env::var("USER").unwrap();
    let state = clone_state(&repo, &user).expect("clone state");
    assert!(state.partial.is_some());
    let before = walk_size(&join(&repo, ".git/objects"));
    let (uid, gid) = user_ids(&user).unwrap();
    let estimate = shrink_clone(&repo, &user, uid, gid).expect("shrink");
    let after = walk_size(&join(&repo, ".git/objects"));
    eprintln!(
        "before {before} after {after} estimate {estimate} unpushed {}",
        state.unpushed
    );
    assert!(before - after >= estimate / 2);
    assert!(matches!(clone_state(&repo, &user), Err(reason) if reason == "partial clone"));
}

#[test]
fn removal_takes_referrers_once_in_rank_order() {
    let mut store = crate::store::Store::new(":memory:");
    let edges: [(&[u32], &[u32], bool); 4] = [
        (&[1], &[], true),
        (&[], &[0, 2, 3], true),
        (&[1], &[], true),
        (&[1], &[], false),
    ];
    for (index, (refs, referrers, alive)) in edges.iter().enumerate() {
        store.paths.push(crate::store::Path {
            path: format!("/nix/store/{index}"),
            refs: refs.to_vec(),
            referrers: referrers.to_vec(),
            alive: *alive,
            ..Default::default()
        });
    }
    let mut taken = vec![false; 4];
    let mut first = removed_with(&store, &[1], &mut taken);
    first.sort_unstable();
    assert_eq!(first, vec![0, 1, 2]);
    assert!(removed_with(&store, &[0], &mut taken).is_empty());
    assert!(removed_with(&store, &[3], &mut taken).is_empty());
}

#[test]
fn a_dead_item_leaves_its_live_dependencies_to_their_owner() {
    let mut store = crate::store::Store::new(":memory:");
    let edges: [(&[u32], &[u32]); 3] = [(&[1], &[]), (&[], &[0, 2]), (&[1], &[])];
    for (index, (refs, referrers)) in edges.iter().enumerate() {
        store.paths.push(crate::store::Path {
            path: format!("/nix/store/{index}"),
            refs: refs.to_vec(),
            referrers: referrers.to_vec(),
            alive: true,
            ..Default::default()
        });
    }
    let mut live = vec![false; 3];
    assert_eq!(claim_targets(&store, &[0], &mut live), vec![0]);
    let mut generation = claim(&store, &[2], &mut live);
    generation.sort_unstable();
    assert_eq!(generation, vec![1, 2]);
    let mut taken = vec![false; 3];
    let mut removed = removed_with(&store, &[0], &mut taken);
    removed.extend(removed_with(&store, &generation, &mut taken));
    removed.sort_unstable();
    assert_eq!(removed, vec![0, 1, 2]);
}

#[test]
fn only_the_current_generation_is_running() {
    assert_eq!(protected_class("/run/current-system", "root"), "running_system");
    assert_eq!(protected_class("/nix/var/nix/profiles/system-348-link", "current generation"), "running_system");
    assert_eq!(protected_class("/nix/var/nix/profiles/system-347-link", "previous generation"), "previous");
    assert_eq!(protected_class("/nix/var/nix/profiles/system-342-link", "previous successful boot"), "previous");
    assert_eq!(protected_class("/nix/var/nix/gcroots/previous-successful-boot", "root"), "previous");
    assert_eq!(protected_class("/run/booted-system", "root"), "previous");
}

#[test]
fn refuses_items_changed_since_measured() {
    let fx = fixture("stale");
    let home = format!("{}/home", fx.base);
    let downloads = format!("{home}/Downloads");
    fs::create_dir_all(&downloads).unwrap();
    let path = format!("{downloads}/album.zip");
    fs::write(&path, "z").unwrap();
    let mut model = Model::new(&home, &me(), None);
    let work = Work {
        kind: Kind::Download,
        path: path.clone(),
        links: Vec::new(),
        files: vec![path.clone()],
        freed: 1,
        last_used: 0,
        detail: Map::new(),
        store: Vec::new(),
    };
    let refusal = |model: &Model| {
        model
            .scope()
            .refusal(&work, &HashSet::new(), &[], &process_starts())
    };
    model.now = sys::now() as i64 + 1;
    assert_eq!(refusal(&model), None);
    model.now = sys::now() as i64 - 2;
    assert_eq!(refusal(&model).as_deref(), Some("changed since measured"));
    fs::remove_file(&path).unwrap();
    assert_eq!(refusal(&model), None);
}

#[test]
fn linked_worktrees_remove_when_merged_and_shrink_when_not() {
    let fixture = fixture("worktree");
    let base = &fixture.base;
    let repo = format!("{base}/main");
    let merged = format!("{base}/merged");
    let open = format!("{base}/open");
    let user = me();
    git(&["init", &repo]);
    fs::create_dir_all(format!("{repo}/src/deep")).unwrap();
    fs::write(format!("{repo}/src/deep/a.txt"), "a\n").unwrap();
    fs::write(format!("{repo}/.gitignore"), "build/\n").unwrap();
    git(&["-C", &repo, "add", "."]);
    git(&["-C", &repo, "commit", "-qm", "one"]);
    git(&["-C", &repo, "worktree", "add", "-q", "-b", "done", &merged]);
    git(&["-C", &repo, "worktree", "add", "-q", "-b", "wip", &open]);
    fs::write(format!("{open}/src/deep/a.txt"), "wip\n").unwrap();
    git(&["-C", &open, "commit", "-qam", "wip"]);
    fs::create_dir_all(format!("{open}/build")).unwrap();
    fs::write(format!("{open}/build/out"), "derived\n").unwrap();
    assert_eq!(linked_worktrees(&repo), vec![merged.clone(), open.clone()]);
    assert_eq!(worktree_repo(&open).as_deref(), Some(repo.as_str()));
    assert_eq!(worktree_repo(&repo), None);
    let done = worktree_state(&repo, &merged, &user).unwrap();
    assert!(done.merged && done.dirty == 0 && done.tracked == 0);
    let wip = worktree_state(&repo, &open, &user).unwrap();
    assert!(!wip.merged && wip.dirty == 0 && wip.tracked > 0);
    let items = Model::new(base, &user, None).agent_worktrees(&Walked, &[merged.clone(), open.clone()]);
    assert_eq!(items.len(), 2);
    assert!(!items[0].flag("compress") && items[1].flag("compress"));
    assert_eq!(items[0].weight(), items[1].weight());
    std::thread::sleep(Duration::from_secs(3));
    let (uid, gid) = user_ids(&user).unwrap();
    assert!(shrink_worktree(&open, &user, uid, gid).unwrap() > 0);
    assert!(!lexists(&format!("{open}/src")));
    assert!(!lexists(&format!("{open}/.gitignore")));
    assert_eq!(
        fs::read_to_string(format!("{open}/build/out")).unwrap(),
        "derived\n"
    );
    assert!(worktree_shrunk(&open));
    assert_eq!(
        shrink_worktree(&open, &user, uid, gid).err().unwrap(),
        "shrunk"
    );
    let admin = worktree_admin(&open).unwrap();
    let restored = Command::new("bash")
        .arg(format!("{admin}/ledger/restore"))
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .output()
        .unwrap();
    assert!(
        restored.status.success(),
        "{}",
        String::from_utf8_lossy(&restored.stderr)
    );
    assert_eq!(
        fs::read_to_string(format!("{open}/src/deep/a.txt")).unwrap(),
        "wip\n"
    );
    assert!(!worktree_shrunk(&open));
    let status = Command::new("git")
        .args(["-C", &open, "status", "--porcelain"])
        .output()
        .unwrap();
    assert_eq!(String::from_utf8_lossy(&status.stdout), "");
}

#[test]
fn locked_worktrees_stay_while_their_claude_lives() {
    let fixture = fixture("locked");
    let base = &fixture.base;
    let repo = format!("{base}/main");
    let agent = format!("{base}/agent");
    git(&["init", &repo]);
    git(&["-C", &repo, "commit", "-q", "--allow-empty", "-m", "one"]);
    git(&["-C", &repo, "worktree", "add", "-q", "-b", "agent", &agent]);
    assert!(!worktree_locked(&agent));
    let me = std::process::id().to_string();
    let started = stat_fields(&me).unwrap().1[19].clone();
    let lock = |reason: &str| {
        git(&["-C", &repo, "worktree", "unlock", &agent]);
        git(&["-C", &repo, "worktree", "lock", "--reason", reason, &agent]);
    };
    git(&["-C", &repo, "worktree", "lock", "--reason", "kept by hand", &agent]);
    assert!(worktree_locked(&agent));
    lock(&format!("claude agent a1 (pid {me} start {started})"));
    assert!(worktree_locked(&agent));
    lock(&format!("claude agent a1 (pid {me})"));
    assert!(worktree_locked(&agent));
    lock(&format!("claude agent a1 (pid {me} start 1)"));
    assert!(!worktree_locked(&agent));
    lock("claude agent a1 (pid 2147483646)");
    assert!(!worktree_locked(&agent));
}

#[test]
fn emacs_backups_are_temp_items() {
    let fixture = fixture("emacs");
    let home = &fixture.base;
    let backups = format!("{home}/.local/state/emacs/backups");
    fs::create_dir_all(&backups).unwrap();
    let file = format!("{backups}/!home!max!notes.org~");
    fs::write(&file, "old\n").unwrap();
    let mut model = Model::new(home, &me(), None);
    model.now = sys::now() as i64 + 1;
    let items = model.emacs_items(&Walked);
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].kind, Kind::Temp);
    assert_eq!(items[0].path, file);
    let work = temp_work(&file, items[0].detail.clone());
    assert_eq!(
        model
            .scope()
            .refusal(&work, &HashSet::new(), &[], &process_starts()),
        None
    );
    let stray = format!("{home}/notes.org~");
    fs::write(&stray, "x\n").unwrap();
    assert!(model
        .scope()
        .refusal(
            &temp_work(&stray, Map::new()),
            &HashSet::new(),
            &[],
            &process_starts()
        )
        .is_some());
}

#[test]
fn run_as_streams_input_larger_than_a_pipe() {
    let input = "x".repeat(1 << 20) + "\n";
    let output = run_as("root", &["cat"], Some(&input));
    assert!(output.status.success());
    assert_eq!(output.stdout.len(), input.len());
}

#[test]
fn the_rebuild_flake_is_never_shrunk() {
    let fixture = fixture("rebuild-flake");
    let repo = format!("{}/repo", fixture.base);
    git(&["init", "-q", &repo]);
    fs::write(format!("{repo}/flake.nix"), "{ outputs = _: { }; }\n").unwrap();
    git(&["-C", &repo, "add", "."]);
    git(&["-C", &repo, "commit", "-qm", "one"]);
    std::env::set_var("LEDGER_REBUILD_FLAKE", &repo);
    assert_eq!(clone_state(&repo, &me()).err().as_deref(), Some("rebuild flake"));
}

#[test]
fn checkouts_lists_the_clone_and_its_worktrees() {
    let fixture = fixture("checkouts");
    let repo = format!("{}/repo", fixture.base);
    let linked = format!("{}/linked", fixture.base);
    git(&["init", "-q", &repo]);
    fs::write(format!("{repo}/a"), "a\n").unwrap();
    git(&["-C", &repo, "add", "."]);
    git(&["-C", &repo, "commit", "-qm", "one"]);
    git(&["-C", &repo, "worktree", "add", "-q", &linked, "-b", "side"]);
    assert_eq!(checkouts(&repo, &me()), vec![repo.clone(), linked.clone()]);
}

#[test]
fn direnv_deny_blocks_each_checkout_with_an_envrc() {
    let fixture = fixture("direnv-deny");
    let home = format!("{}/home", fixture.base);
    let with = format!("{}/with", fixture.base);
    let without = format!("{}/without", fixture.base);
    for dir in [&home, &with, &without] {
        fs::create_dir_all(dir).unwrap();
    }
    fs::write(format!("{with}/.envrc"), "export X=1\n").unwrap();
    let direnv = |args: &[&str]| {
        Command::new("direnv")
            .args(args)
            .env("HOME", &home)
            .env("XDG_DATA_HOME", format!("{home}/.local/share"))
            .output()
            .unwrap()
    };
    assert!(direnv(&["allow", &with]).status.success());
    let allowed = format!("{home}/.local/share/direnv/allow");
    assert_eq!(fs::read_dir(&allowed).unwrap().count(), 1);
    direnv_deny(&me(), &home, &[with.clone(), without.clone()]);
    assert_eq!(fs::read_dir(&allowed).unwrap().count(), 0);
    assert!(!Path::new(&format!("{without}/.envrc")).exists());
}

#[test]
fn large_items_rank_later_until_their_weight_fades() {
    let gib = 1u64 << 30;
    assert_eq!(size_factor(0), 1.0);
    assert_eq!(size_factor(gib), 1.0);
    assert!((size_factor(16 * gib) - 0.25).abs() < 1e-12);
    let item = |bytes: u64, age: i64| {
        let mut item = Item::new(Kind::Cache, "/x", 0.0);
        item.file_bytes = bytes;
        item.score(age)
    };
    let week = 7 * 86400;
    assert!(item(16 * gib, week) < item(gib, week) / 3.0);
    let late = item(16 * gib, 20 * week) / item(gib, 20 * week);
    assert!(late > 0.99 && late <= 1.0, "{late}");
}

#[test]
fn a_bound_unix_socket_holds_its_temp_dir() {
    let fixture = fixture("s");
    let dir = join(&fixture.base, "org.chromium.Chromium.a");
    fs::create_dir_all(&dir).unwrap();
    let socket = join(&dir, "SingletonSocket");
    let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
    fs::remove_file(&socket).unwrap();
    assert!(busy_paths().contains(&dir));
    drop(listener);
    let released = (0..50).any(|_| {
        std::thread::sleep(Duration::from_millis(20));
        !busy_paths().contains(&dir)
    });
    assert!(released);
}

#[test]
fn downloads_split_to_single_files() {
    let fx = fixture("downloads");
    let home = format!("{}/home", fx.base);
    let downloads = format!("{home}/Downloads");
    for dir in ["p/season", "repo/.git", "loose"] {
        fs::create_dir_all(format!("{downloads}/{dir}")).unwrap();
    }
    for file in ["p/a.mp4", "p/season/b.mp4", "repo/README", "c.pdf"] {
        fs::write(format!("{downloads}/{file}"), "v").unwrap();
    }
    std::os::unix::fs::symlink(format!("{downloads}/p"), format!("{downloads}/link")).unwrap();
    let mut model = Model::new(&home, &me(), None);
    model.now = sys::now() as i64 + 1;
    let mut paths: Vec<String> = model
        .download_items(&Walked)
        .into_iter()
        .inspect(|item| assert_eq!(item.kind, Kind::Download))
        .map(|item| item.path[downloads.len() + 1..].to_string())
        .collect();
    paths.sort();
    assert_eq!(paths, ["c.pdf", "link", "p/a.mp4", "p/season/b.mp4", "repo"]);
    let work = |path: String| Work {
        kind: Kind::Download,
        path: path.clone(),
        links: Vec::new(),
        files: vec![path],
        freed: 1,
        last_used: 0,
        detail: Map::new(),
        store: Vec::new(),
    };
    let refusal = |path: String| {
        model
            .scope()
            .refusal(&work(path), &HashSet::new(), &[], &process_starts())
    };
    assert_eq!(refusal(format!("{downloads}/p/season/b.mp4")), None);
    for escape in [
        downloads.clone(),
        format!("{downloads}/p/../../.ssh"),
        format!("{downloads}x/a"),
        format!("{home}/Documents/a"),
    ] {
        if escape != downloads {
            fs::create_dir_all(dirname(&escape)).unwrap();
            fs::write(&escape, "s").unwrap();
        }
        assert_eq!(refusal(escape).as_deref(), Some("not in Downloads"));
    }
}

#[test]
fn an_item_with_a_held_root_is_in_use_not_reclaimable() {
    let mut store = crate::store::Store::new(":memory:");
    for index in 0..4 {
        store.paths.push(crate::store::Path {
            path: format!("/nix/store/{index}"),
            alive: true,
            ..Default::default()
        });
    }
    store.held = vec![false, true, false, true];
    let mut project = Item::new(Kind::Project, "/home/me/src/app", 0.0);
    project.targets = vec![0, 1];
    let mut dead = Item::new(Kind::Dead, "/nix/store/2", 0.0);
    dead.targets = vec![2];
    let mut items = vec![project, dead];
    let in_use = take_in_use(&mut items, &store);
    assert_eq!(items.iter().map(|item| item.path.as_str()).collect::<Vec<_>>(), ["/nix/store/2"]);
    assert_eq!(
        in_use,
        vec![
            ("/home/me/src/app".to_string(), vec![0, 1]),
            (HELD_LINK.to_string(), vec![1, 3]),
        ]
    );
}

#[test]
fn a_held_link_leaves_the_rest_of_its_project_reclaimable() {
    let mut model = Model::new("/home/me", "me", None);
    let explicit: Explicit = HashMap::new();
    let containers: HashMap<String, usize> = HashMap::new();
    let mut projects: Vec<Item> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();
    let held = model.owner_of("/home/me/src/app/result-emacs", &explicit, &containers, &mut projects, &mut index, true);
    let free = model.owner_of("/home/me/src/app/result-old", &explicit, &containers, &mut projects, &mut index, false);
    assert!(matches!(held, Some(Owner::Held)));
    assert!(matches!(free, Some(Owner::Project(0))));
    assert_eq!(projects.len(), 1);
    assert_eq!(projects[0].links, ["/home/me/src/app/result-old"]);
}

#[test]
#[ignore]
fn a_real_clone_shrinks() {
    let repo = std::env::var("LEDGER_TEST_CLONE").unwrap();
    let user = me();
    let (uid, gid) = user_ids(&user).unwrap();
    let freed = shrink_clone(&repo, &user, uid, gid).unwrap();
    assert!(freed > 0);
}
