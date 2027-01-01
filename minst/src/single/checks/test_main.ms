use abi.calls as ffi
use checks.test_core
use checks.test_intersection
use checks.test_integrators
use checks.test_io
use checks.test_io_ext
use checks.test_math
use checks.test_motion
use checks.test_parity_fixes
use checks.test_phase5
use checks.test_phase6
use checks.test_phase7
use checks.test_runtime
use common.check_conformance
use common.check_render
use std.native as mem

pub fn entry() -> i32 {
    ffi.lml_fs_mkdir_p(mem.literal("build/test_tmp"), 493)
    ffi.lml_test_reset()
    test_runtime.test_runtime_all()
    test_math.test_math_all()
    test_io.test_io_all()
    test_io_ext.test_io_ext_all()
    test_core.test_core_all()
    check_render.run()
    check_conformance.run()
    test_intersection.test_intersection()
    test_motion.test_motion_all()
    test_integrators.test_integrators_all()
    test_phase5.test_phase5_all()
    test_phase6.test_phase6_all()
    test_phase7.test_phase7_all()
    test_parity_fixes.test_parity_fixes_all()
    let rc: i32 = ffi.lml_test_finish()
    return rc
}
