use abi.calls as ffi
use tables.fixtures
use tables.storage as data
use tools.imgtool.test_imgtool as driver

fn main() {
    data.initialize()
    fixtures.initialize()
    ffi.lml_exit(driver.entry())
}
