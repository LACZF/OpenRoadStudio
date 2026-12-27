//! HarmonyOS host daemon for the OpenROAD Studio workbench.
//!
//! The hap is sandboxed: it cannot fork a shell or read the project tree.  This
//! process runs as the logged in user and serves exactly that over loopback,
//! one framed protocol for terminals, files and plugins.

pub mod conn;
pub mod fsx;
pub mod log;
pub mod plugins;
pub mod proto;
pub mod pty;

pub use plugins::Plugins;
