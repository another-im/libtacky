//! The core ABI's refusals: a null handle to `durable`, null pointers to
//! `poll`, and the handle printing opaquely.

use std::ffi::CStr;
use std::ptr;

use tacky_core::ffi::tackycore::*;

fn last_error() -> String {
    unsafe { CStr::from_ptr(tacky_core_last_error()) }.to_string_lossy().into_owned()
}

#[test]
fn durable_and_poll_refuse_null_pointers_and_the_handle_keeps_working() {
    let c = unsafe { tacky_core_open(None, ptr::null_mut()) };
    assert!(!c.is_null());
    assert_eq!(format!("{:?}", unsafe { &*c }), "TackyCore { .. }");

    assert_eq!(unsafe { tacky_core_durable(ptr::null_mut()) }, TACKY_CORE_E_ARG);
    assert_eq!(last_error(), "null pointer");
    // No accounts: nothing to release, and that is fine.
    assert_eq!(unsafe { tacky_core_durable(c) }, TACKY_CORE_OK);

    let mut out: *mut u8 = ptr::null_mut();
    let mut len = 0usize;
    assert_eq!(unsafe { tacky_core_poll(ptr::null_mut(), &mut out, &mut len) }, TACKY_CORE_E_ARG);
    assert_eq!(unsafe { tacky_core_poll(c, ptr::null_mut(), &mut len) }, TACKY_CORE_E_ARG);
    assert_eq!(unsafe { tacky_core_poll(c, &mut out, ptr::null_mut()) }, TACKY_CORE_E_ARG);
    assert_eq!(last_error(), "null pointer");

    // Nothing waiting: a poll answers null, not an error.
    assert_eq!(unsafe { tacky_core_poll(c, &mut out, &mut len) }, TACKY_CORE_OK);
    assert!(out.is_null() && len == 0);
    unsafe { tacky_core_destroy(c) };
}
