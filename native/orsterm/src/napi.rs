
use std::collections::HashMap;
use std::os::raw::{c_char, c_int, c_void};
use std::ptr;
use std::sync::atomic::{AtomicI32, Ordering};
use std::sync::{Mutex, OnceLock};

use crate::term::Terminal;

type NapiEnv = *mut c_void;
type NapiValue = *mut c_void;
type NapiCallbackInfo = *mut c_void;
type NapiStatus = c_int;
type Callback = unsafe extern "C" fn(NapiEnv, NapiCallbackInfo) -> NapiValue;

#[repr(C)]
struct NapiModule {
    nm_version: c_int,
    nm_flags: u32,
    nm_filename: *const c_char,
    nm_register_func: Option<unsafe extern "C" fn(NapiEnv, NapiValue) -> NapiValue>,
    nm_modname: *const c_char,
    nm_priv: *mut c_void,
    reserved: [*mut c_void; 4],
}

unsafe impl Sync for NapiModule {}

#[link(name = "ace_napi.z")]
extern "C" {
    fn napi_module_register(module: *const NapiModule);
    fn napi_create_function(
        env: NapiEnv,
        name: *const c_char,
        len: usize,
        cb: Option<Callback>,
        data: *mut c_void,
        result: *mut NapiValue,
    ) -> NapiStatus;
    fn napi_set_named_property(
        env: NapiEnv,
        object: NapiValue,
        name: *const c_char,
        value: NapiValue,
    ) -> NapiStatus;
    fn napi_get_cb_info(
        env: NapiEnv,
        info: NapiCallbackInfo,
        argc: *mut usize,
        argv: *mut NapiValue,
        this_arg: *mut NapiValue,
        data: *mut *mut c_void,
    ) -> NapiStatus;
    fn napi_get_value_int32(env: NapiEnv, value: NapiValue, result: *mut i32) -> NapiStatus;
    fn napi_create_int32(env: NapiEnv, value: i32, result: *mut NapiValue) -> NapiStatus;
    fn napi_create_arraybuffer(
        env: NapiEnv,
        len: usize,
        data: *mut *mut u8,
        result: *mut NapiValue,
    ) -> NapiStatus;
    fn napi_get_arraybuffer_info(
        env: NapiEnv,
        value: NapiValue,
        data: *mut *mut u8,
        len: *mut usize,
    ) -> NapiStatus;
    fn napi_get_undefined(env: NapiEnv, result: *mut NapiValue) -> NapiStatus;
    fn napi_throw_error(env: NapiEnv, code: *const c_char, msg: *const c_char) -> NapiStatus;
}

static TERMS: OnceLock<Mutex<HashMap<i32, Terminal>>> = OnceLock::new();
static NEXT_HANDLE: AtomicI32 = AtomicI32::new(1);

fn terms() -> &'static Mutex<HashMap<i32, Terminal>> {
    TERMS.get_or_init(|| Mutex::new(HashMap::new()))
}

unsafe fn undefined(env: NapiEnv) -> NapiValue {
    let mut v: NapiValue = ptr::null_mut();
    napi_get_undefined(env, &mut v);
    v
}

unsafe fn int32(env: NapiEnv, v: i32) -> NapiValue {
    let mut out: NapiValue = ptr::null_mut();
    napi_create_int32(env, v, &mut out);
    out
}

unsafe fn throw(env: NapiEnv, msg: &str) -> NapiValue {
    let c = std::ffi::CString::new(msg.replace('\0', " ")).unwrap_or_default();
    napi_throw_error(env, ptr::null(), c.as_ptr());
    undefined(env)
}

unsafe fn buffer(env: NapiEnv, bytes: &[u8]) -> NapiValue {
    let mut data: *mut u8 = ptr::null_mut();
    let mut out: NapiValue = ptr::null_mut();
    if napi_create_arraybuffer(env, bytes.len(), &mut data, &mut out) != 0 {
        return throw(env, "cannot allocate buffer");
    }
    if !data.is_null() && !bytes.is_empty() {
        ptr::copy_nonoverlapping(bytes.as_ptr(), data, bytes.len());
    }
    out
}

/// Reads up to `max` integer arguments.
unsafe fn args(env: NapiEnv, info: NapiCallbackInfo, max: usize) -> Option<Vec<i32>> {
    let mut argv: [NapiValue; 4] = [ptr::null_mut(); 4];
    let mut argc: usize = max.min(4);
    let mut this: NapiValue = ptr::null_mut();
    let mut data: *mut c_void = ptr::null_mut();
    if napi_get_cb_info(
        env,
        info,
        &mut argc,
        argv.as_mut_ptr(),
        &mut this,
        &mut data,
    ) != 0
    {
        return None;
    }
    let mut out = Vec::with_capacity(argc);
    for v in argv.iter().take(argc) {
        let mut n: i32 = 0;
        if napi_get_value_int32(env, *v, &mut n) != 0 {
            return None;
        }
        out.push(n);
    }
    Some(out)
}

unsafe extern "C" fn term_create(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    let Some(a) = args(env, info, 3) else {
        return throw(env, "termCreate(cols, rows, scrollback)");
    };
    let cols = *a.first().unwrap_or(&120);
    let rows = *a.get(1).unwrap_or(&40);
    let sb = *a.get(2).unwrap_or(&1000);
    if cols <= 0 || rows <= 0 {
        return int32(env, -1);
    }
    let h = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut map) = terms().lock() {
        map.insert(
            h,
            Terminal::new(cols as usize, rows as usize, sb.max(0) as usize),
        );
        return int32(env, h);
    }
    int32(env, -1)
}

unsafe extern "C" fn term_destroy(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    if let Some(a) = args(env, info, 1) {
        if let Some(h) = a.first() {
            if let Ok(mut map) = terms().lock() {
                map.remove(h);
            }
        }
    }
    undefined(env)
}

unsafe extern "C" fn term_feed(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    let mut argv: [NapiValue; 2] = [ptr::null_mut(); 2];
    let mut argc: usize = 2;
    let mut this: NapiValue = ptr::null_mut();
    let mut data: *mut c_void = ptr::null_mut();
    if napi_get_cb_info(
        env,
        info,
        &mut argc,
        argv.as_mut_ptr(),
        &mut this,
        &mut data,
    ) != 0
        || argc < 2
    {
        return throw(env, "termFeed(handle, data)");
    }
    let mut h: i32 = 0;
    if napi_get_value_int32(env, argv[0], &mut h) != 0 {
        return throw(env, "termFeed: bad handle");
    }
    let mut ptr_in: *mut u8 = ptr::null_mut();
    let mut len: usize = 0;
    if napi_get_arraybuffer_info(env, argv[1], &mut ptr_in, &mut len) != 0 || len == 0 {
        return int32(env, 0);
    }
    let slice = std::slice::from_raw_parts(ptr_in, len);
    if let Ok(mut map) = terms().lock() {
        if let Some(t) = map.get_mut(&h) {
            t.feed(slice);
        }
    }
    int32(env, 0)
}

unsafe extern "C" fn term_resize(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    let Some(a) = args(env, info, 3) else {
        return throw(env, "termResize(handle, cols, rows)");
    };
    if a.len() < 3 {
        return throw(env, "termResize(handle, cols, rows)");
    }
    let (h, cols, rows) = (a[0], a[1], a[2]);
    if cols <= 0 || rows <= 0 {
        return undefined(env);
    }
    if let Ok(mut map) = terms().lock() {
        if let Some(t) = map.get_mut(&h) {
            t.resize(cols as usize, rows as usize);
        }
    }
    undefined(env)
}

unsafe fn term_value(env: NapiEnv, info: NapiCallbackInfo, what: &str) -> NapiValue {
    let Some(a) = args(env, info, 1) else {
        return throw(env, what);
    };
    let h = *a.first().unwrap_or(&0);
    let Ok(map) = terms().lock() else {
        return int32(env, 0);
    };
    let Some(t) = map.get(&h) else {
        return int32(env, 0);
    };
    let v = match what {
        "termVersion" => t.version() as i32,
        "termLineCount" => t.total_lines() as i32,
        "termCursor" => t.cursor(),
        _ => 0,
    };
    int32(env, v)
}

unsafe extern "C" fn term_version(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    term_value(env, info, "termVersion")
}

unsafe extern "C" fn term_line_count(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    term_value(env, info, "termLineCount")
}

unsafe extern "C" fn term_cursor(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    term_value(env, info, "termCursor")
}

unsafe extern "C" fn term_lines(env: NapiEnv, info: NapiCallbackInfo) -> NapiValue {
    let Some(a) = args(env, info, 3) else {
        return throw(env, "termLines(handle, first, count)");
    };
    if a.len() < 3 {
        return throw(env, "termLines(handle, first, count)");
    }
    let (h, first, count) = (a[0], a[1].max(0) as usize, a[2].clamp(0, 4096) as usize);
    let Ok(map) = terms().lock() else {
        return buffer(env, &[]);
    };
    let Some(t) = map.get(&h) else {
        return buffer(env, &[]);
    };
    let bytes = t.render(first, count);
    drop(map);
    buffer(env, &bytes)
}

unsafe fn define(env: NapiEnv, exports: NapiValue, name: &str, cb: Callback) {
    let Ok(c) = std::ffi::CString::new(name) else {
        return;
    };
    let mut f: NapiValue = ptr::null_mut();
    if napi_create_function(
        env,
        c.as_ptr(),
        name.len(),
        Some(cb),
        ptr::null_mut(),
        &mut f,
    ) == 0
    {
        napi_set_named_property(env, exports, c.as_ptr(), f);
    }
}

unsafe extern "C" fn init(env: NapiEnv, exports: NapiValue) -> NapiValue {
    define(env, exports, "termCreate", term_create);
    define(env, exports, "termDestroy", term_destroy);
    define(env, exports, "termFeed", term_feed);
    define(env, exports, "termResize", term_resize);
    define(env, exports, "termVersion", term_version);
    define(env, exports, "termLineCount", term_line_count);
    define(env, exports, "termCursor", term_cursor);
    define(env, exports, "termLines", term_lines);
    exports
}

static MODULE: NapiModule = NapiModule {
    nm_version: 1,
    nm_flags: 0,
    nm_filename: ptr::null(),
    nm_register_func: Some(init),
    nm_modname: b"orsterm\0".as_ptr() as *const c_char,
    nm_priv: ptr::null_mut(),
    reserved: [ptr::null_mut(); 4],
};

unsafe extern "C" fn register_module() {
    napi_module_register(&MODULE);
}

#[used]
#[link_section = ".init_array"]
static REGISTER: unsafe extern "C" fn() = register_module;
