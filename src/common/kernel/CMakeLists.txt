cmake_minimum_required(VERSION 4.5.1)
project(kernel VERSION 0.1.0 LANGUAGES C)
include(CTest)

set(_kernel_cmake "${CMAKE_CURRENT_SOURCE_DIR}/../../../cmake")
cmake_path(ABSOLUTE_PATH _kernel_cmake NORMALIZE OUTPUT_VARIABLE KERNEL_CMAKE)
include("${KERNEL_CMAKE}/kernel/kernel.cmake")
kernel_cache()

option(SANITIZE "Instrument the kernel and its tests with ASan and UBSan" ON)
option(COVERAGE "Instrument the kernel and its tests for llvm-cov" OFF)
if(SANITIZE AND COVERAGE)
  message(FATAL_ERROR "SANITIZE and COVERAGE MUST NOT be combined")
endif()
if(COVERAGE AND NOT CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
  message(FATAL_ERROR "COVERAGE requires a Clang or GNU toolchain")
endif()
if(NOT CMAKE_BUILD_TYPE AND NOT SANITIZE AND NOT COVERAGE)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()
set(KERNEL_SANITIZE OFF)
if(SANITIZE AND CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
  set(KERNEL_SANITIZE ON)
endif()

add_library(kernel STATIC)
kernel_expose(kernel "${CMAKE_CURRENT_SOURCE_DIR}")
kernel_embed(kernel "${CMAKE_CURRENT_SOURCE_DIR}")

set(_fixtures "${CMAKE_CURRENT_SOURCE_DIR}/../fixtures")
cmake_path(ABSOLUTE_PATH _fixtures NORMALIZE OUTPUT_VARIABLE KERNEL_FIXTURES_DIR)
kernel_stdk_include("${CMAKE_CURRENT_SOURCE_DIR}" KERNEL_STDK_INCLUDE)

if(BUILD_TESTING)
  file(GLOB_RECURSE KERNEL_TEST_CASES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/unit/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/parsers/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/system/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/engine/*.c")
  set(KERNEL_ENGINE_CASES "")
  foreach(_source IN LISTS KERNEL_TEST_CASES)
    file(STRINGS "${_source}" _engine_import
      REGEX "^#include \"(mock|stdk)\\.h\"")
    if(_engine_import)
      list(APPEND KERNEL_ENGINE_CASES "${_source}")
    endif()
  endforeach()
  list(REMOVE_ITEM KERNEL_TEST_CASES ${KERNEL_ENGINE_CASES})

  file(GLOB KERNEL_TEST_SUPPORT CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/harness/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/builders/*.c")
  if(KERNEL_STDK_INCLUDE)
    list(APPEND KERNEL_TEST_CASES ${KERNEL_ENGINE_CASES})
    file(GLOB KERNEL_ENGINE_SUPPORT CONFIGURE_DEPENDS
      "${CMAKE_CURRENT_SOURCE_DIR}/tests/mock/*.c")
    list(APPEND KERNEL_TEST_SUPPORT ${KERNEL_ENGINE_SUPPORT})
  endif()

  add_executable(kernel-test
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/main.c"
    ${KERNEL_TEST_SUPPORT}
    ${KERNEL_TEST_CASES})
  target_compile_definitions(kernel-test PRIVATE
    KERNEL_TEST_BUILD_DIR="${CMAKE_CURRENT_BINARY_DIR}"
    KERNEL_TEST_FIXTURES_DIR="${KERNEL_FIXTURES_DIR}")
  if(MSVC)
    target_compile_definitions(kernel-test PRIVATE _CRT_SECURE_NO_WARNINGS)
  endif()
  target_include_directories(kernel-test PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/harness"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/builders"
    "${CMAKE_CURRENT_SOURCE_DIR}/tests/mock")
  if(KERNEL_STDK_INCLUDE)
    target_include_directories(kernel-test PRIVATE "${KERNEL_STDK_INCLUDE}")
    target_compile_definitions(kernel-test PRIVATE KERNEL_HAVE_STDK)
  endif()
  target_link_libraries(kernel-test PRIVATE kernel)
  kernel_apply_c_settings(kernel-test)

  add_library(kernel-standalone STATIC)
  kernel_expose(kernel-standalone "${CMAKE_CURRENT_SOURCE_DIR}")
  kernel_embed(kernel-standalone "${CMAKE_CURRENT_SOURCE_DIR}" NO_ENGINE)

  add_executable(kernel-golden tools/golden.c)
  target_link_libraries(kernel-golden PRIVATE kernel-standalone)
  kernel_apply_c_settings(kernel-golden)

  add_executable(kernel-bench tools/bench.c)
  target_link_libraries(kernel-bench PRIVATE kernel-standalone)
  kernel_apply_c_settings(kernel-bench)

  if(KERNEL_SANITIZE)
    kernel_sanitize(kernel)
    kernel_sanitize(kernel-test)
    target_link_options(kernel-test PRIVATE -fsanitize=address,undefined)
    set_source_files_properties(
      "${CMAKE_CURRENT_SOURCE_DIR}/src/exclusion.c"
      PROPERTIES COMPILE_OPTIONS "${KERNEL_OPTIMIZATION}")
  endif()
  if(COVERAGE)
    target_compile_options(kernel PRIVATE
      -fprofile-instr-generate -fcoverage-mapping)
    target_compile_options(kernel-test PRIVATE
      -fprofile-instr-generate -fcoverage-mapping)
    target_link_options(kernel-test PRIVATE -fprofile-instr-generate)
    target_link_options(kernel-golden PRIVATE -fprofile-instr-generate)
  endif()

  set(KERNEL_SUITES "")
  foreach(_source IN LISTS KERNEL_TEST_CASES)
    cmake_path(GET _source STEM _suite)
    list(APPEND KERNEL_SUITES "${_suite}")
  endforeach()
  list(REMOVE_DUPLICATES KERNEL_SUITES)
  list(SORT KERNEL_SUITES)

  if(APPLE AND CMAKE_SYSTEM_PROCESSOR MATCHES "arm64")
    set(KERNEL_LSAN detect_leaks=0)
  else()
    set(KERNEL_LSAN detect_leaks=1)
  endif()
  set(KERNEL_TEST_ENV
    "ASAN_OPTIONS=${KERNEL_LSAN}:handle_segv=0:allow_user_segv_handler=1;UBSAN_OPTIONS=halt_on_error=1")
  foreach(_suite IN LISTS KERNEL_SUITES)
    add_test(NAME kernel-${_suite}
      COMMAND $<TARGET_FILE:kernel-test> --filter=${_suite})
    set_property(TEST kernel-${_suite} PROPERTY ENVIRONMENT "${KERNEL_TEST_ENV}")
  endforeach()
  add_test(NAME kernel-repeat COMMAND $<TARGET_FILE:kernel-test> --repeat=2)
  set_property(TEST kernel-repeat PROPERTY ENVIRONMENT "${KERNEL_TEST_ENV}")
  add_test(NAME kernel-golden
    COMMAND ${CMAKE_COMMAND}
      -DTOOL=$<TARGET_FILE:kernel-golden>
      -DFIXTURES=${KERNEL_FIXTURES_DIR}
      -DOUT=${CMAKE_CURRENT_BINARY_DIR}/golden-out
      -DGOLDEN=${KERNEL_FIXTURES_DIR}/golden
      -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/golden.cmake")
endif()

if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|arm64|aarch64)$")
  set(KERNEL_WARCH aarch64)
else()
  set(KERNEL_WARCH x86_64)
endif()
foreach(_row IN LISTS KERNEL_PACKAGE_ROWS)
  kernel_fields("${_row}" _fields)
  list(GET _fields 0 _target)
  list(GET _fields 1 _platform)
  list(GET _fields 3 _arch)
  add_custom_target(package-${_target}
    COMMAND ${CMAKE_COMMAND}
      -DKDIR=${CMAKE_CURRENT_SOURCE_DIR}
      -DKPLATFORM=${_platform}
      -DWARCH=${_arch}
      -DKVERSION=${PROJECT_VERSION}
      -P "${KERNEL_CMAKE}/kernel/package.cmake"
    COMMENT "Packaging kernel (${_platform})")
endforeach()
add_custom_target(package-windows DEPENDS package-windows-${KERNEL_WARCH})

set(KERNEL_HOST_PACKAGES "")
if(APPLE)
  list(APPEND KERNEL_HOST_PACKAGES package-darwin package-android package-hm)
elseif(MSVC)
  list(APPEND KERNEL_HOST_PACKAGES package-windows-${KERNEL_WARCH})
else()
  list(APPEND KERNEL_HOST_PACKAGES package-android package-hm)
endif()
add_custom_target(package
  COMMAND ${CMAKE_COMMAND}
    -DKDIST=${CMAKE_CURRENT_SOURCE_DIR}/dist
    -P "${KERNEL_CMAKE}/kernel/manifest.cmake"
  DEPENDS ${KERNEL_HOST_PACKAGES}
  COMMENT "Packaging kernel artifacts plus the SHA-256 manifest")
