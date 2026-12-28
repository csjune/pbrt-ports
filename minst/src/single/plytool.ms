use abi.calls as ffi
use tables.storage as data
use tools.plytool.plytool as driver

fn main() {
    data.initialize()
    ffi.lml_exit(driver.entry())
}
