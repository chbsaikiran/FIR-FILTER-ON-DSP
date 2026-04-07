# FIR offload: FastRPC stub on Android (arm64), skel on Hexagon CDSP.
# Build (two steps): see build_fir_dsp.sh
cmake_minimum_required(VERSION 3.14.3)
project(fir_dsp_android C)
cmake_policy(SET CMP0115 OLD)

if(HEXAGON_SDK_ROOT)
    include(${HEXAGON_SDK_ROOT}/build/cmake/hexagon_fun.cmake)
else()
    include(${HEXAGON_CMAKE_ROOT}/hexagon_fun.cmake)
endif()

set(ignoreVar ${DEPENDENCIES}${V}${BUILD_NAME}${BUILD_TAG_NAME})

set(common_incs
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${CMAKE_CURRENT_BINARY_DIR}
    ${HEXAGON_SDK_ROOT}/incs
    ${HEXAGON_SDK_ROOT}/incs/stddef
    ${HEXAGON_SDK_ROOT}/utils/examples
)

include_directories(${common_incs})

if(${OS_TYPE} MATCHES "HLOS")

    add_library(fir_dsp SHARED
        ${CMAKE_CURRENT_BINARY_DIR}/fir_dsp_stub
        ${HEXAGON_SDK_ROOT}/utils/examples/dsp_capabilities_utils
    )

    build_idl(idl/fir_dsp.idl fir_dsp)

    choose_dsprpc(${DSP_TYPE} dsprpc)

    add_executable(fir_filter_device
        ${CMAKE_CURRENT_SOURCE_DIR}/host/fir_filter_device.c
        ${CMAKE_CURRENT_SOURCE_DIR}/host/fir_host_math.c
    )

    set_target_properties(fir_filter_device PROPERTIES OUTPUT_NAME "fir_filter_device")

    set_common_compile_and_link_options(fir_filter_device)

    link_custom_library(fir_dsp ${dsprpc})
    link_custom_library(fir_dsp rpcmem)
    link_custom_library(fir_filter_device ${dsprpc})
    link_custom_library(fir_filter_device rpcmem)

    add_dependencies(fir_filter_device fir_dsp)
    target_link_libraries(fir_filter_device fir_dsp)

    if(${CMAKE_SYSTEM_NAME} MATCHES "Android")
        target_link_options(fir_dsp PUBLIC "-lc++")
        target_link_libraries(fir_filter_device m)

        # Stage libc++_shared.so next to ship/ so adb script can push it.
        if (EXISTS "${ANDROID_NDK}/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so")
            file(COPY "${ANDROID_NDK}/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so"
                 DESTINATION "${CMAKE_CURRENT_BINARY_DIR}/ship")
        endif()
    endif()

    copy_binaries(fir_filter_device fir_dsp)

else()

    set(srcs_dsp
        ${CMAKE_CURRENT_SOURCE_DIR}/dsp/fir_dsp_imp.c
        ${CMAKE_CURRENT_BINARY_DIR}/fir_dsp_skel
        ${HEXAGON_SDK_ROOT}/utils/examples/dsp_capabilities_utils
    )

    add_library(fir_dsp_skel SHARED ${srcs_dsp})

    build_idl(idl/fir_dsp.idl fir_dsp_skel)

    copy_binaries(fir_dsp_skel)

endif()
