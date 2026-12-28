use abi.calls as ffi
use tables.storage as data
use tools.imgtool.imgtool_main as driver

fn main() {
    data.initialize()
    ffi.lml_exit(driver.entry())
}
