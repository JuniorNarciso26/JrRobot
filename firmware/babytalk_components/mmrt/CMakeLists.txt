include("${CMAKE_CURRENT_LIST_DIR}/../../vendor/babytalk/paths.cmake")
set(R "${BABYTALK_ROOT}/mmrt")
idf_component_register(SRCS "${R}/mmrt.c" "${R}/mmrt_ref.c" "${R}/mmrt_f32.c"
    "${CMAKE_CURRENT_LIST_DIR}/../../vendor/babytalk/mmrt_s3.c" "${R}/mmrt_s3.S"
    INCLUDE_DIRS "${R}" REQUIRES esp_timer heap freertos esp_hw_support)
target_compile_definitions(${COMPONENT_LIB} PUBLIC MMRT_S3 PRIVATE MMRT_S3_HEAP_BUFFERS CONFIG_BABYTALK_YIELD=1)
target_compile_options(${COMPONENT_LIB} PRIVATE -O2)
