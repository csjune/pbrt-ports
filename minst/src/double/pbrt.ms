use abi.calls as ffi
use pbrt_main as driver
use tables.storage as data

fn main() {
    data.initialize()
    ffi.lml_exit(driver.entry())
}
