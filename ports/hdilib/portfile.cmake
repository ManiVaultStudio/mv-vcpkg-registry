#set(VCPKG_BUILD_TYPE release)  # pre-built, no debug variant
vcpkg_from_github(
  OUT_SOURCE_PATH SOURCE_PATH
  REPO "biovault/HDILib"
  REF "master" 
  SHA512 "07c1aebce4a7d599a956ec1349ef1124727574f6ef66af87232f55a698ca5bb85bb43523750d76f5f52f6d1c50224349e9a034a76fffeeef758bd6991d23db0c"
#  PATCHES
#    fix-flann-target.patch
)


find_file(result  NAMES "glslangValidator${VCPKG_HOST_EXECUTABLE_SUFFIX}" PATHS ${CURRENT_HOST_INSTALLED_DIR}/tools/glslang)
message(STATUS "Found glslangValidator: ${result}")

# Inject the glslangValidator and glslc executables into the PATH so that HDILib can find them
# in the vulkan_compile_shader_13() function. This uses find_program() which will not work
# in this instance unless the paths are added to the environment.
vcpkg_add_to_path("${CURRENT_HOST_INSTALLED_DIR}/tools/glslang")
vcpkg_add_to_path("${CURRENT_HOST_INSTALLED_DIR}/tools/shaderc")

# remove the triplet override in hdilib CMakeLists.txt
vcpkg_replace_string("${SOURCE_PATH}/CMakeLists.txt"
[[if(WIN32)
    set(VCPKG_HOST_TRIPLET "x64-windows-static-md")
    set(VCPKG_TARGET_TRIPLET "x64-windows-static-md")
    set(VCPKG_LIBRARY_LINKAGE "static")
endif()]]
"")
# Correct the path to the installed libraries in the InstallHDILib.cmake file
vcpkg_replace_string("${SOURCE_PATH}/cmake/InstallHDILib.cmake"
[[${CMAKE_CURRENT_BINARY_DIR}/vcpkg_installed/${VCPKG_TARGET_TRIPLET}]]
[[${_VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}]]
)

vcpkg_replace_string("${SOURCE_PATH}/cmake/InstallHDILib.cmake"
[[if(HDILib_INSTALL_DEPENDENCIES AND HDILib_USE_VULKAN_KOMPUTE)]]
[[message(STATUS "Running the InstallHDILib.cmake script")
if(HDILib_INSTALL_DEPENDENCIES AND HDILib_USE_VULKAN_KOMPUTE)]]
)


if(VCPKG_TARGET_IS_OSX)
    # Homebrew libomp does not install to a standard path on macOS
    execute_process(
        COMMAND brew --prefix libomp
        OUTPUT_VARIABLE HOMEBREW_LIBOMP_PREFIX
        OUTPUT_STRIP_TRAILING_WHITESPACE
    )
set(OPENMP_OPTIONS
    "-DOpenMP_C_FLAGS=-Xpreprocessor -fopenmp -I${HOMEBREW_LIBOMP_PREFIX}/include"
    "-DOpenMP_CXX_FLAGS=-Xpreprocessor -fopenmp -I${HOMEBREW_LIBOMP_PREFIX}/include"
    -DOpenMP_C_LIB_NAMES=omp
    -DOpenMP_CXX_LIB_NAMES=omp
    -DOpenMP_omp_LIBRARY=${HOMEBREW_LIBOMP_PREFIX}/lib/libomp.dylib
)
else()
    set(OPENMP_OPTIONS "")
endif()

vcpkg_cmake_configure( SOURCE_PATH "${SOURCE_PATH}"
  OPTIONS
  -DCMAKE_BUILD_TYPE=Release
  -DSUPPORT_LIBS_INSTALL=OFF
  -DENABLE_TESTS=OFF
  -DHDILib_BUILD_TESTS=OFF
  -DFETCHCONTENT_FULLY_DISCONNECTED=OFF
  -DVulkan_GLSLC_EXECUTABLE=${CURRENT_HOST_INSTALLED_DIR}/tools/shaderc/glslc${VCPKG_HOST_EXECUTABLE_SUFFIX}
  -DVulkan_GLSLANG_VALIDATOR_EXECUTABLE=${CURRENT_HOST_INSTALLED_DIR}/tools/glslang/glslangValidator${VCPKG_HOST_EXECUTABLE_SUFFIX}
  -DHDILib_INSTALL=ON
  -DHDILib_INSTALL_DEPENDENCIES=OFF
  ${OPENMP_OPTIONS}
  )

vcpkg_cmake_install()

  # Handle copyright
file(INSTALL "${SOURCE_PATH}/LICENSE" DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}" RENAME "copyright")