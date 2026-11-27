# Toolchain

The Apple TV 3 runs armv7 code on iOS 8.4. A current clang can compile it, but
the linker must be the old `ld64-242` from Xcode 6.4: newer linkers emit
binaries that crash in the iOS 8 dyld. The iOS 8.4 SDK is also required.

## What you need

- `clang` (Xcode on macOS, distribution clang on Linux)
- `iPhoneOS8.4.sdk`
- `ld64-242`
- `make`, `tar`, `sha256sum`/`shasum`
- `ldid` for host signing (optional on Linux; sign on the device instead)

Layout used by the Makefile:

```
../toolchain/
├── iPhoneOS8.4.sdk/
└── bin/ld64-242
```

Override with `make TOOLCHAIN=/path/to/toolchain`.

## macOS

Install Xcode, copy `iPhoneOS8.4.sdk` and `ld64-242` from the Xcode 6.4 disk
image into `../toolchain/`, and install `ldid` (Homebrew). Then:

```sh
make RELEASE=1
```

`ld64-242` is an x86_64 binary; on Apple Silicon it needs Rosetta.

## macOS without Xcode 6.4 (current Xcode + iOS 10.3 SDK)

Built with Xcode 26.2 on Apple Silicon and tested on an AppleTV3,2 (iOS 8.4.4) against Jellyfin 12.4: sign-in, browsing and HLS transcode playback (1080p, 0 dropped frames). This
avoids the Xcode 6.4 download. Use the `iPhoneOS10.3.sdk` from
[theos/sdks](https://github.com/theos/sdks), the newest SDK that still has armv7 stubs:

```sh
make RELEASE=1 \
  SDK=/path/to/iPhoneOS10.3.sdk \
  LD64=$PWD/scripts/ld-modern.sh \
  CC="xcrun clang -fno-objc-convert-messages-to-runtime-calls"
```

- `-fno-objc-convert-messages-to-runtime-calls`: a current clang otherwise emits calls to
  `objc_alloc`, which only exists from iOS 12.2, and the bundle fails to load on iOS 8.
  This is the likely cause of the "newer linkers crash on iOS 8" problem.
- `scripts/ld-modern.sh` runs the current `ld` and leaves symbols that iOS 8 has but the
  10.3 SDK's armv7 stubs lack (`objc_msgSend_stret`, SjLj unwinding, integer division
  helpers) to be resolved by dyld at load time.

Check the result: `nm -u build/JellyfinATV3.frappliance/JellyfinATV3 | grep objc_alloc`
should only print `_objc_allocateClassPair`.

## Linux

A cross-compiling clang is enough. Point `TOOLCHAIN` at a directory containing
the iOS 8.4 SDK and `ld64-242`, then:

```sh
make TOOLCHAIN=/path/to/toolchain -j$(nproc)
```

The build cannot sign with `ldid` unless it is installed on the host. This is
fine: copy the unsigned bundle to the Apple TV and run
`/usr/bin/ldid -S JellyfinATV3.frappliance/JellyfinATV3` there.

## Release archive

```sh
make dist
# build/dist/JellyfinATV3-<version>.tar.gz + .sha256
```

`CFBundleShortVersionString` in `App/Resources/Info.plist` supplies the
version. The archive contains an unsigned bundle; the install command in the
README signs it on-device.
