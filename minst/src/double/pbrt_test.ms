use abi.calls as ffi
use checks.test_main as driver
use tables.fixtures
use tables.storage as data

fn main() {
    data.initialize()
    fixtures.initialize()
    ffi.lml_exit(driver.entry())
}
