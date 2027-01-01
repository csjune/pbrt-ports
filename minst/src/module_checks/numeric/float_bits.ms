// SPDX-License-Identifier: Apache-2.0
// The distance from 1 to its predecessor is half the distance to its successor.
pub fn check_directed_rounding() -> bool {
    let above = add_then_next_up(0.25, 0.75)
    let below = add_then_next_down(0.25, 0.75)
    let epsilon = if gamma(1) > 1e-9 { 0.00000011920928955078125 } else { 2.220446049250313e-16 }
    if above as f64 != 1.0 + epsilon || below as f64 != 1.0 - 0.5 * epsilon {
        return false
    }
    if sub_then_next_up(2.0, 3.0) != -below || sub_then_next_down(2.0, 3.0) != -above {
        return false
    }
    if mul_then_next_up(-0.5, 2.0) != -below || mul_then_next_down(-0.5, 2.0) != -above {
        return false
    }
    if div_then_next_up(3.0, 3.0) != above || div_then_next_down(3.0, 3.0) != below {
        return false
    }
    let angle = safe_asinf(above)
    return angle > 1.5707962 && angle < 1.5707965 && safe_asinf(-above) == -angle
}
