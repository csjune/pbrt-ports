use abi.calls as ffi
use tables.storage as data
use tools.cyhair2pbrt.cyhair2pbrt as driver

fn main() {
    data.initialize()
    ffi.lml_exit(driver.entry())
}
