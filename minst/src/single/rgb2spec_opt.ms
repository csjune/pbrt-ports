use abi.calls as ffi
use tables.storage as data
use tools.rgb2spec_opt.rgb2spec_opt as driver

fn main() {
    data.initialize()
    ffi.lml_exit(driver.entry())
}
