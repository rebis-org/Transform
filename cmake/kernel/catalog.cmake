include_guard(GLOBAL)

set(KERNEL_PACKAGE_ROWS
  "darwin|darwin|kernel.xcframework.zip|none"
  "android|android|kernel.aar|none"
  "hm|hm|kernel.cjpm.zip|none"
  "windows-x86_64|windows|kernel-windows-msvc-x86_64.zip|x86_64"
  "windows-aarch64|windows|kernel-windows-msvc-aarch64.zip|aarch64")

function(kernel_require var)
  if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
    message(FATAL_ERROR "kernel: -${var}=<...> required")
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
