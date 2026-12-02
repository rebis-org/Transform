include_guard(GLOBAL)
set(_kernel_cmake_dir "${CMAKE_CURRENT_LIST_DIR}")
include("${_kernel_cmake_dir}/sources.cmake")
include("${_kernel_cmake_dir}/compile.cmake")
include("${_kernel_cmake_dir}/catalog.cmake")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${_kernel_cmake_dir}/warnings.txt")

function(kernel_expose target dir)
  target_sources(${target} PUBLIC FILE_SET headers TYPE HEADERS
    BASE_DIRS "${dir}/include"
    FILES
      "${dir}/include/kernel.h"
      "${dir}/include/vocab.h"
      "${dir}/include/modules/module.modulemap")
endfunction()

function(kernel_embed target dir)
  cmake_parse_arguments(PARSE_ARGV 2 _args "NO_ENGINE" "" "")
  set(_engine "")
  if(_args_NO_ENGINE)
    set(_engine NO_ENGINE)
  endif()
  kernel_sources(_sources "${dir}" ${_engine})
  target_sources(${target} PRIVATE ${_sources})
  target_include_directories(${target} PRIVATE "${dir}/src")
  kernel_stdk_include("${dir}" _stdk)
  if(_stdk AND NOT _args_NO_ENGINE)
    target_include_directories(${target} PRIVATE "${_stdk}")
    target_compile_definitions(${target} PRIVATE KERNEL_HAVE_STDK)
  endif()
  kernel_apply_c_settings(${target})
endfunction()
