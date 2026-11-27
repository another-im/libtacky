//! The generated bindings, as a host names them: one module with the allow
//! list the generated file's header gives. `TACKY_API_RS` is the file
//! `api.py gen --rust` wrote (make test-api-rust sets it).
#![deny(warnings)]

#[allow(clippy::all, clippy::pedantic, dead_code, non_camel_case_types)]
pub mod api {
    include!(env!("TACKY_API_RS"));
}
