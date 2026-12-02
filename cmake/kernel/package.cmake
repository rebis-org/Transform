cmake_minimum_required(VERSION 4.5.1)
set(_kernel_cmake_dir "${CMAKE_CURRENT_LIST_DIR}")
include("${_kernel_cmake_dir}/catalog.cmake")
include("${_kernel_cmake_dir}/sources.cmake")
include("${_kernel_cmake_dir}/compile.cmake")

kernel_require(KDIR)
kernel_require(KPLATFORM)
cmake_path(ABSOLUTE_PATH KDIR NORMALIZE OUTPUT_VARIABLE KDIR)
set(KPKG "${KDIR}/.build/package")
set(KDIST "${KDIR}/dist")
file(MAKE_DIRECTORY "${KPKG}" "${KDIST}")
kernel_sources(KSRC "${KDIR}")

function(kernel_run)
  execute_process(
    COMMAND ${ARGN}
    RESULT_VARIABLE _status
    OUTPUT_VARIABLE _output
    ERROR_VARIABLE _error)
  if(NOT _status STREQUAL "0")
    string(REPLACE ";" " " _command "${ARGN}")
    message(FATAL_ERROR
      "kernel: command failed (${_status}):\n  ${_command}\n${_output}${_error}")
  endif()
endfunction()

function(kernel_stage_headers kdir dest)
  file(REMOVE_RECURSE "${dest}")
  file(MAKE_DIRECTORY "${dest}")
  kernel_run("${CMAKE_COMMAND}" -E copy_directory "${kdir}/include" "${dest}")
endfunction()

function(kernel_zip dir archive)
  file(REMOVE "${archive}" "${archive}.part")
  set(_paths "")
  foreach(_name IN LISTS ARGN)
    if(NOT EXISTS "${dir}/${_name}")
      message(FATAL_ERROR "kernel: package input missing: ${dir}/${_name}")
    endif()
    list(APPEND _paths "${dir}/${_name}")
  endforeach()
  file(GLOB _contents RELATIVE "${dir}" ${_paths})
  if(NOT _contents)
    message(FATAL_ERROR "kernel: package input empty: ${_paths}")
  endif()
  file(ARCHIVE_CREATE OUTPUT "${archive}.part"
    WORKING_DIRECTORY "${dir}" PATHS ${_contents} FORMAT zip)
  file(RENAME "${archive}.part" "${archive}")
endfunction()

function(kernel_compile_shared out)
  cmake_parse_arguments(PARSE_ARGV 1 _args "" "COMPILER" "FLAGS;SOURCES")
  kernel_run(${_args_COMPILER} ${_args_FLAGS} -fPIC -shared
    ${_args_SOURCES} -o "${out}")
endfunction()

function(kernel_archive out)
  file(REMOVE "${out}")
  kernel_run(ar rcs "${out}" ${ARGN})
endfunction()

function(kernel_object_path out kdir objdir source suffix)
  cmake_path(RELATIVE_PATH source BASE_DIRECTORY "${kdir}"
    OUTPUT_VARIABLE _relative)
  string(REPLACE "/" "-" _relative "${_relative}")
  set(${out} "${objdir}/${_relative}${suffix}")
  return(PROPAGATE ${out})
endfunction()

set(_fragment "${_kernel_cmake_dir}/package/${KPLATFORM}.cmake")
if(NOT EXISTS "${_fragment}")
  message(FATAL_ERROR "kernel: unknown platform '${KPLATFORM}'")
endif()
include("${_fragment}")
cmake_language(CALL "kernel_package_${KPLATFORM}")
