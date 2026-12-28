use abi.calls as ffi
use tables.storage as data
use tools.nanovdb2pbrt.nanovdb2pbrt as driver

fn main() {
    data.initialize()
    ffi.lml_exit(driver.entry())
}
