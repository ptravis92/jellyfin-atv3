#!/bin/sh
# Linker wrapper for building with a current Xcode linker and a newer iOS SDK (e.g. the
# iPhoneOS10.3.sdk from theos/sdks) instead of Xcode 6.4's iPhoneOS8.4.sdk + ld64-242.
# These symbols exist on the Apple TV (libobjc; libunwind and compiler_rt inside
# libSystem) but are missing from the newer SDK's armv7 .tbd stubs, so they are left
# for dyld to resolve at load time. See TOOLCHAIN.md.
exec "${LD:-/usr/bin/ld}" "$@" \
  -U _objc_msgSend_stret \
  -U __Unwind_SjLj_Register -U __Unwind_SjLj_Unregister -U __Unwind_SjLj_Resume \
  -U ___divsi3 -U ___modsi3 -U ___umodsi3 -U ___fixdfdi
