# Train the same CPU renderer in this build graph. Do not instrument the
# generators (especially rgb2spec_opt), tests or installed binaries.
find_package (Python3 REQUIRED COMPONENTS Interpreter)
get_filename_component (_clang_dir "${CMAKE_CXX_COMPILER}" DIRECTORY)
string (REGEX MATCH "^[0-9]+" _clang_major "${CMAKE_CXX_COMPILER_VERSION}")
find_program (PBRT_LLVM_PROFDATA NAMES llvm-profdata-${_clang_major} llvm-profdata
              NAMES_PER_DIR HINTS "${_clang_dir}")
execute_process (COMMAND "${PBRT_LLVM_PROFDATA}" --version OUTPUT_VARIABLE _llvm_version)
if (NOT _llvm_version MATCHES "LLVM version ${_clang_major}\\.")
  message (FATAL_ERROR "AUTO PGO requires llvm-profdata matching Clang ${_clang_major}; set PBRT_LLVM_PROFDATA or PBRT_PGO_MODE=OFF")
endif ()

pbrt_renderer_library (pbrt_train_lib)
set (_train_libs ${ALL_PBRT_LIBS})
list (REMOVE_ITEM _train_libs pbrt_lib)
pbrt_renderer_executable (pbrt_train pbrt_train_lib ${_train_libs})
foreach (_target pbrt_train_lib pbrt_train)
  target_compile_options (${_target} PRIVATE
    "$<$<COMPILE_LANGUAGE:CXX,C>:-fprofile-generate;-fprofile-update=atomic>")
endforeach ()
target_link_options (pbrt_train PRIVATE -fprofile-generate)

set (_tools "${CMAKE_CURRENT_SOURCE_DIR}/../tools")
set (_scenes "${_tools}/pgo/surface.pbrt" "${_tools}/pgo/volume.pbrt")
set (_profile "${CMAKE_CURRENT_BINARY_DIR}/pgo/train.profdata")
set (_stamp "${CMAKE_CURRENT_BINARY_DIR}/pgo/profile.h")
add_custom_command (OUTPUT "${_profile}" "${_stamp}"
  COMMAND "${Python3_EXECUTABLE}" "${_tools}/train_pgo.py" v4o $<TARGET_FILE:pbrt_train>
          "${_profile}" ${_scenes} --profdata "${PBRT_LLVM_PROFDATA}" --header "${_stamp}"
  DEPENDS pbrt_train "${_tools}/train_pgo.py" ${_scenes} "${PBRT_LLVM_PROFDATA}"
  COMMENT "Training v4o Release profile" VERBATIM)
add_custom_target (pbrt_profile DEPENDS "${_profile}" "${_stamp}")
foreach (_target pbrt_lib pbrt_exe)
  add_dependencies (${_target} pbrt_profile)
  # Force a real depfile edge: Clang omits -fprofile-use from its depfiles.
  target_compile_options (${_target} PRIVATE
    "$<$<COMPILE_LANGUAGE:CXX,C>:-fprofile-use=${_profile};-include;${_stamp}>")
endforeach ()
target_link_options (pbrt_exe PRIVATE "-fprofile-use=${_profile}")
