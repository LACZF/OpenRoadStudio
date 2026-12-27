use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use orfs_hostd::conn::{self, State};
use orfs_hostd::{log, log_error, log_info, Plugins};

const DEFAULT_PORT: u16 = 46000;

struct Args {
    port: u16,
    plugin_dirs: Vec<PathBuf>,
    log_file: Option<String>,
    token: String,
    selftest: bool,
}

fn usage() {
    println!(
        "orfs-hostd {}\n\
         \n\
         Serves a terminal, files and plugins to the OpenROADViewer hap on\n\
         127.0.0.1, so the app does not need to leave its sandbox.\n\
         \n\
         options:\n\
           --port N          listen port (default {})\n\
           --plugin-dir DIR  load .so plugins from DIR (repeatable)\n\
           --log FILE        also append log lines to FILE\n\
           --token T         require this token in the client hello\n\
           --selftest        run a terminal and the plugins, then exit\n\
           -h, --help        this text",
        env!("CARGO_PKG_VERSION"),
        DEFAULT_PORT
    );
}

fn parse_args() -> Result<Args, String> {
    let mut args = Args {
        port: DEFAULT_PORT,
        plugin_dirs: Vec::new(),
        log_file: None,
        token: String::new(),
        selftest: false,
    };
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--port" => {
                let v = it.next().ok_or("--port needs a value")?;
                args.port = v.parse().map_err(|_| format!("bad port {v}"))?;
            }
            "--plugin-dir" => {
                let v = it.next().ok_or("--plugin-dir needs a value")?;
                args.plugin_dirs.push(PathBuf::from(v));
            }
            "--log" => args.log_file = Some(it.next().ok_or("--log needs a value")?),
            "--token" => args.token = it.next().ok_or("--token needs a value")?,
            "--selftest" => args.selftest = true,
            "-h" | "--help" => {
                usage();
                std::process::exit(0);
            }
            other => return Err(format!("unknown argument {other}")),
        }
    }
    Ok(args)
}

fn default_plugin_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            dirs.push(dir.join("plugins"));
        }
    }
    let data = std::env::var("XDG_DATA_HOME")
        .ok()
        .map(PathBuf::from)
        .or_else(|| std::env::var("HOME").ok().map(|h| PathBuf::from(h).join(".local/share")));
    if let Some(d) = data {
        dirs.push(d.join("orfs-host/plugins"));
    }
    dirs
}

fn main() {
    let args = match parse_args() {
        Ok(a) => a,
        Err(e) => {
            eprintln!("orfs-hostd: {e}");
            usage();
            std::process::exit(2);
        }
    };
    log::init(args.log_file.as_deref());

    // A viewer that closes its socket must not take the daemon with it.
    unsafe {
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    }

    let mut plugins = Plugins::new();
    let dirs = if args.plugin_dirs.is_empty() {
        default_plugin_dirs()
    } else {
        args.plugin_dirs.clone()
    };
    plugins.load_dirs(&dirs);
    for d in &dirs {
        log_info!("plugin dir {}", d.display());
    }

    if args.selftest {
        match conn::selftest_pty("printf orfs-pty-ok") {
            Ok(out) if out.contains("orfs-pty-ok") => log_info!("selftest: pty ok"),
            Ok(out) => {
                log_error!("selftest: pty produced {out:?}");
                std::process::exit(1);
            }
            Err(e) => {
                log_error!("selftest: pty failed: {e}");
                std::process::exit(1);
            }
        }
        let names = plugins.names();
        log_info!("selftest: {} plugin(s): {:?}", names.len(), names);
        println!("orfs-hostd selftest: ok");
        return;
    }

    let state = Arc::new(State {
        plugins,
        token: args.token,
        ptys: Mutex::new(std::collections::HashMap::new()),
    });

    let listener = match TcpListener::bind(("127.0.0.1", args.port)) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("orfs-hostd: cannot listen on 127.0.0.1:{}: {e}", args.port);
            std::process::exit(1);
        }
    };
    log_info!("listening on 127.0.0.1:{}", args.port);
    println!("orfs-hostd listening on 127.0.0.1:{}", args.port);

    for stream in listener.incoming() {
        match stream {
            Ok(s) => {
                let state = Arc::clone(&state);
                std::thread::Builder::new()
                    .name("conn".into())
                    .spawn(move || conn::serve(s, state))
                    .ok();
            }
            Err(e) => log_error!("accept: {e}"),
        }
    }
}
