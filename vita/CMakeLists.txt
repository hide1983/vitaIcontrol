cmake_minimum_required(VERSION 3.13)

# VitaIControl for PS Vita: the Vita as a controller through the VitaIControl board.
#   cmake -S . -B build && cmake --build build   ->  build/VitaIControl.vpk
# Needs VitaSDK with libvita2d, libpng and zlib (vdpm libvita2d libpng zlib).

if(NOT DEFINED CMAKE_TOOLCHAIN_FILE)
  if(DEFINED ENV{VITASDK})
    set(CMAKE_TOOLCHAIN_FILE "$ENV{VITASDK}/share/vita.toolchain.cmake" CACHE PATH "toolchain file")
  else()
    message(FATAL_ERROR "Please define VITASDK to point to your SDK path!")
  endif()
endif()

project(vitaicontrol C)
include("$ENV{VITASDK}/share/vita.cmake" REQUIRED)

set(VITA_APP_NAME "VitaIControl")
set(VITA_TITLEID  "VICT00001")
set(VITA_VERSION  "01.10")

add_executable(${PROJECT_NAME}
  src/main.c
  src/pad_wifi.c
  src/net.c
  src/ui.c
  src/log.c
  src/avsec.c
)
target_include_directories(${PROJECT_NAME} PRIVATE ${CMAKE_SOURCE_DIR}/src)
target_compile_options(${PROJECT_NAME} PRIVATE -O2 -std=gnu11 -Wall)

target_link_libraries(${PROJECT_NAME}
  vita2d
  png
  z
  m
  pthread
  SceLibKernel_stub
  SceKernelThreadMgr_stub
  SceSysmodule_stub
  SceDisplay_stub
  SceGxm_stub
  SceAppMgr_stub
  SceCtrl_stub
  SceTouch_stub
  ScePower_stub
  SceAppUtil_stub
  SceCommonDialog_stub
  ScePgf_stub
  ScePvf_stub
  SceNet_stub
  SceNetCtl_stub
  SceIofilemgr_stub
)

vita_create_self(eboot.bin ${PROJECT_NAME})
vita_create_vpk(VitaIControl.vpk ${VITA_TITLEID} eboot.bin
  VERSION ${VITA_VERSION}
  NAME ${VITA_APP_NAME}
  FILE sce_sys/icon0.png sce_sys/icon0.png
  FILE sce_sys/livearea/contents/bg.png sce_sys/livearea/contents/bg.png
  FILE sce_sys/livearea/contents/startup.png sce_sys/livearea/contents/startup.png
  FILE sce_sys/livearea/contents/template.xml sce_sys/livearea/contents/template.xml
)
