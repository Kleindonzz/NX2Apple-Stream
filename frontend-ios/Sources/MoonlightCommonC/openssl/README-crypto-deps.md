# Moonlight crypto deps for jielun (2026-12-29)

OpenSSL prebuilt from moonlight-apple-deps.zip (moonlight-mobile-deps v4,
sha256 977ad42fa611ee7556b742b1c6aa7e4661a8b4fa8ddcb076e231806f9c9e8e27 verified earlier):
openssl/include + openssl/lib/{iOS,tvOS,iOS-Sim,tvOS-Sim}/{libcrypto.a,libssl.a}.

enet/nanors already vendored in MoonlightCommonC by core item1 v2 patch.
Version notes: nanors master snapshot 5c1685d matches moonlight-common-c submodule pin;
enet vendored master snapshot 299ab26 differs from common-c pin dc2b340 - re-check
enet symbols if enabling the C core (jielun already checked 22 enet_* declarations present).
moonlight-common-c vendored master 44e770a vs NXStream submodule pin b926036 - src diff
was only RtpAudioQueue.c at check time.

Enabling C core still needs: OpenSSL linked as xcframework/binary target or vendored
headers+libs per platform, drop .c exclusions + shim, header search paths
(src, enet/include, nanors, nanors/deps/obl), keep enet/win32.c excluded.
Not compile- or device-verified.
