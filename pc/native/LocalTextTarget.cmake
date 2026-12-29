# Load with CMAKE_PROJECT_TOP_LEVEL_INCLUDES while configuring pinned llama.cpp.
# The deferred target leaves the inspected source archive and unpacked tree unchanged.
function(haley_add_local_text_helper)
  if(NOT WIN32 OR NOT TARGET llama OR BUILD_SHARED_LIBS OR GGML_RPC OR GGML_BACKEND_DL)
    message(FATAL_ERROR "Haley preview requires static Windows llama without RPC or backend discovery.")
  endif()
  add_executable(haley-local-text "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/local_text_helper.cpp")
  target_link_libraries(haley-local-text PRIVATE llama bcrypt)
  target_compile_features(haley-local-text PRIVATE cxx_std_17)
endfunction()
cmake_language(DEFER CALL haley_add_local_text_helper)
