// SPDX-License-Identifier: Apache-2.0
// Exact 32-bit permutations from v4's FastOwenScrambler.
pub fn check_fast_owen() -> bool {
    return fast_owen_scramble(0, 17) == -651002447 &&
    fast_owen_scramble(-1431655766, 305419896) == -1203589609 &&
    fast_owen_scramble(-559038737, -19088744) == -1003703702 &&
    fast_owen_scramble(305419896, 0) == 362466969 &&
    fast_owen_scramble(-1, -1) == 348117882
}
