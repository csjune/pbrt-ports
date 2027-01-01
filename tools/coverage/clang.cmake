# Include from a dedicated Ninja build with -DCMAKE_PROJECT_INCLUDE=<absolute path>.
# Leave third-party targets and the generators run during the build untouched.
if(CMAKE_CURRENT_SOURCE_DIR STREQUAL CMAKE_SOURCE_DIR)
  function(instrument_renderer)
    if(NOT CMAKE_CXX_COMPILER_ID STREQUAL "Clang")
      message(FATAL_ERROR "Renderer coverage requires Clang")
    endif()
    foreach(target pbrt_lib pbrt_exe)
      target_compile_options(${target} PRIVATE
        -fprofile-instr-generate -fcoverage-mapping -fprofile-update=atomic)
    endforeach()
    # Propagate the runtime to all executables linking the instrumented library.
    target_link_options(pbrt_lib INTERFACE -fprofile-instr-generate)
  endfunction()
  cmake_language(DEFER CALL instrument_renderer)
endif()
