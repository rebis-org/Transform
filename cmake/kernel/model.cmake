include_guard(GLOBAL)

file(STRINGS "${CMAKE_CURRENT_LIST_DIR}/warnings.txt" KERNEL_WARNINGS REGEX "^-")

set(KERNEL_C_STANDARD 23)
set(KERNEL_MSVC_C_STANDARD 17)
if(MSVC)
  set(KERNEL_TARGET_C_STANDARD "${KERNEL_MSVC_C_STANDARD}")
else()
  set(KERNEL_TARGET_C_STANDARD "${KERNEL_C_STANDARD}")
endif()

set(KERNEL_ANDROID_API 34)

set(KERNEL_PACKAGE_ROWS
    "darwin|darwin|kernel.xcframework.zip|none"
    "android|android|kernel.aar|none"
    "hm|hm|kernel.cjpm.zip|none"
    "windows-x86_64|windows|kernel-windows-msvc-x86_64.zip|x86_64"
    "windows-aarch64|windows|kernel-windows-msvc-aarch64.zip|aarch64")

function(kernel_require var)
  if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
    message(FATAL_ERROR "kernel: -D${var}=<...> required")
  endif()
endfunction()

function(kernel_fields spec out)
  string(REPLACE "|" ";" _fields "${spec}")
  set(${out} "${_fields}")
  return(PROPAGATE ${out})
endfunction()

function(kernel_artifacts out)
  set(_artifacts "")
  foreach(_row IN LISTS KERNEL_PACKAGE_ROWS)
    kernel_fields("${_row}" _fields)
    list(GET _fields 2 _artifact)
    list(APPEND _artifacts "${_artifact}")
  endforeach()
  set(${out} "${_artifacts}")
  return(PROPAGATE ${out})
endfunction()

function(kernel_stdk_include dir out)
  set(_include "${dir}/.build/stdk-include")
  if(NOT EXISTS "${_include}/stdk.h")
    set(_include "")
  endif()
  set(${out} "${_include}")
  return(PROPAGATE ${out})
endfunction()

function(kernel_sources out dir)
  cmake_parse_arguments(PARSE_ARGV 2 _args "NO_ENGINE" "" "")
  if(CMAKE_SCRIPT_MODE_FILE)
    file(GLOB_RECURSE _sources "${dir}/src/*.c")
  else()
    file(GLOB_RECURSE _sources CONFIGURE_DEPENDS "${dir}/src/*.c")
  endif()
  kernel_stdk_include("${dir}" _stdk)
  if(NOT _stdk OR _args_NO_ENGINE)
    list(FILTER _sources EXCLUDE REGEX "/src/env/")
    list(FILTER _sources EXCLUDE REGEX "/src/formats/inspect\\.c$")
  endif()
  list(SORT _sources)
  set(${out} "${_sources}")
  return(PROPAGATE ${out})
endfunction()

function(kernel_cflags out dir)
  cmake_parse_arguments(PARSE_ARGV 2 _args "" "STANDARD" "")
  if(NOT _args_STANDARD)
    set(_args_STANDARD "c${KERNEL_C_STANDARD}")
  endif()
  kernel_stdk_include("${dir}" _stdk)
  set(_flags "-std=${_args_STANDARD}" -O3 ${KERNEL_WARNINGS}
      "-I${dir}/include" "-I${dir}/src")
  if(_stdk)
    list(APPEND _flags "-I${_stdk}" -DKERNEL_HAVE_STDK)
  endif()
  set(${out} "${_flags}")
  return(PROPAGATE ${out})
endfunction()
