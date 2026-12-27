//! Plugin host: loads Rust `cdylib` plugins and forwards typed calls.
//!
//! A plugin is a shared object exporting three symbols (see
//! `orfs-plugin-api`).  Loading is explicit and one-shot at startup: a plugin
//! list that changes under a running daemon would mean reloading code inside a
//! process that has terminals attached to it, which is not worth the risk.

use std::ffi::{CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};

use libloading::Library;
use orfs_plugin_api::{
    PluginCallFn, PluginFreeFn, PluginInfo, PLUGIN_ABI, SYM_CALL, SYM_FREE, SYM_INFO,
};

use crate::{log_info, log_warn};

struct Plugin {
    name: String,
    version: String,
    call: PluginCallFn,
    free: PluginFreeFn,
    // The code has to stay mapped for as long as the function pointers live.
    _lib: Library,
}

pub struct Plugins {
    list: Vec<Plugin>,
}

impl Default for Plugins {
    fn default() -> Self {
        Self::new()
    }
}

impl Plugins {
    pub fn new() -> Self {
        Plugins { list: Vec::new() }
    }

    pub fn load_dirs(&mut self, dirs: &[PathBuf]) {
        for dir in dirs {
            self.load_dir(dir);
        }
    }

    pub fn load_dir(&mut self, dir: &Path) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        let mut paths: Vec<PathBuf> = entries
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.extension().map(|e| e == "so").unwrap_or(false))
            .collect();
        paths.sort();
        for path in paths {
            match self.load_one(&path) {
                Ok(()) => {}
                Err(e) => log_warn!("plugin {}: {e}", path.display()),
            }
        }
    }

    fn load_one(&mut self, path: &Path) -> Result<(), String> {
        // SAFETY: loading arbitrary local code is the point of a plugin host.
        let lib = unsafe { Library::new(path) }.map_err(|e| e.to_string())?;
        let call: PluginCallFn = unsafe {
            let sym: libloading::Symbol<'_, PluginCallFn> =
                lib.get(SYM_CALL).map_err(|e| e.to_string())?;
            *sym
        };
        let free: PluginFreeFn = unsafe {
            let sym: libloading::Symbol<'_, PluginFreeFn> =
                lib.get(SYM_FREE).map_err(|e| e.to_string())?;
            *sym
        };
        let info_fn: unsafe extern "C" fn() -> *mut PluginInfo = unsafe {
            let sym: libloading::Symbol<'_, unsafe extern "C" fn() -> *mut PluginInfo> =
                lib.get(SYM_INFO).map_err(|e| e.to_string())?;
            *sym
        };
        let info = catch_unwind(AssertUnwindSafe(|| unsafe { info_fn() }))
            .map_err(|_| "orfs_plugin_info panicked".to_string())?;
        if info.is_null() {
            return Err("orfs_plugin_info returned null".into());
        }
        let info = unsafe { &*info };
        if info.abi != PLUGIN_ABI {
            return Err(format!(
                "ABI {} is not {}",
                info.abi, PLUGIN_ABI
            ));
        }
        let name = if info.name.is_null() {
            String::new()
        } else {
            unsafe { CStr::from_ptr(info.name) }
                .to_string_lossy()
                .into_owned()
        };
        let version = if info.version.is_null() {
            String::new()
        } else {
            unsafe { CStr::from_ptr(info.version) }
                .to_string_lossy()
                .into_owned()
        };
        if name.is_empty() {
            return Err("plugin has no name".into());
        }
        if self.list.iter().any(|p| p.name == name) {
            return Err(format!("duplicate plugin name {name}"));
        }
        log_info!("plugin {name} {version} from {}", path.display());
        self.list.push(Plugin {
            name,
            version,
            call,
            free,
            _lib: lib,
        });
        Ok(())
    }

    pub fn names(&self) -> Vec<(String, String)> {
        self.list
            .iter()
            .map(|p| (p.name.clone(), p.version.clone()))
            .collect()
    }

    pub fn has(&self, name: &str) -> bool {
        self.list.iter().any(|p| p.name == name)
    }

    /// `Err((status, message))`: `status` is the plugin's negative code, or
    /// `ERR_NO_PLUGIN` when the name is unknown.
    pub fn call(
        &self,
        name: &str,
        method: &str,
        input: &[u8],
    ) -> Result<Vec<u8>, (i32, String)> {
        let Some(p) = self.list.iter().find(|p| p.name == name) else {
            return Err((
                orfs_plugin_api::ERR_NO_PLUGIN,
                format!("no plugin named {name}"),
            ));
        };
        let Ok(method) = CString::new(method) else {
            return Err((orfs_plugin_api::ERR_PLUGIN, "method has a NUL".into()));
        };
        let mut out: *mut u8 = std::ptr::null_mut();
        let mut out_len: u32 = 0;
        let status = catch_unwind(AssertUnwindSafe(|| unsafe {
            (p.call)(
                method.as_ptr(),
                input.as_ptr(),
                input.len() as u32,
                &mut out,
                &mut out_len,
            )
        }))
        .map_err(|_| (orfs_plugin_api::ERR_PLUGIN, "plugin panicked".to_string()))?;

        let bytes = if out.is_null() || out_len == 0 {
            Vec::new()
        } else {
            unsafe { std::slice::from_raw_parts(out, out_len as usize).to_vec() }
        };
        unsafe { (p.free)(out, out_len) };

        if status != 0 {
            let msg = if bytes.is_empty() {
                format!("plugin {name} returned {status}")
            } else {
                String::from_utf8_lossy(&bytes).into_owned()
            };
            return Err((status, msg));
        }
        Ok(bytes)
    }
}
