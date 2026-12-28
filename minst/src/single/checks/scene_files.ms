use abi.calls as ffi
use formats.image_io

// Derive the byte count from the scene text so editing a fixture cannot
// truncate the scene or copy bytes beyond the end of its literal.
pub fn write_text(path: usize, source: usize) -> i32 {
    return image_io.write_entire_file(path, source, ffi.lml_str_len(source) as i64)
}
