// The bundled desktop version predates no phone build below this floor.
pub const MIN_BUILD: u64 = 47;

pub fn accept(build: u64, previous: Option<u64>) -> bool {
    build >= previous.unwrap_or_default().max(MIN_BUILD)
}

#[test]
fn rollback_and_offline_floor() {
    assert!(!accept(46, None));
    assert!(!accept(47, Some(48)));
    assert!(accept(48, Some(48)));
    assert!(accept(49, Some(48)));
}
