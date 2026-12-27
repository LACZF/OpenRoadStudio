//! Node-API glue for the terminal screen model.
//!
//! The bindings are written by hand: the surface is eight functions and two
//! buffer transfers, and linking the Node-API symbols directly keeps the crate
//! dependency free (nothing to fetch, nothing to configure for cross builds).
//!
//! The module is compiled out of unit test binaries: the N-API symbols only
//! exist inside the application runtime, so a test harness cannot link them.

mod term;

#[cfg(not(test))]
mod napi;
