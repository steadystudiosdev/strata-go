# CBasisu

The [Basis Universal](https://github.com/BinomialLLC/basis_universal) transcoder (version
1.60), used under its Apache 2.0 licence (see `LICENSE`), with a small C wrapper in `src` so
Swift can call it without C++ interop.

`transcoder/` is copied unchanged from glare-core's copy (`basis_universal/transcoder`, from
basis_universal master on 27 October 2025), so it matches what Substrata's own clients run.
glare-core's two local edits are in that copy: zstd is included as `<zstd.h>`, and one
`#if BASISD_SUPPORT_UASTC` was moved. Neither matters here, since KTX2 and UASTC are
compiled out.

Package.swift turns off every output this client doesn't use (`BASISD_SUPPORT_*` = 0), which
leaves ETC1, ETC2 (EAC alpha), ASTC 4x4 and RGBA. Substrata servers only make ETC1S `.basis`
files, which transcode to all of these. To update, copy a newer `transcoder` folder and run the
tests in `SubstrataAssetsTests`.
