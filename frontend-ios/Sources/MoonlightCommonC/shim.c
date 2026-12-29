// Placeholder translation unit so the MoonlightCommonC target builds while the
// vendored moonlight-common-c, enet and nanors sources are excluded (see README.md
// there: OpenSSL/mbedTLS is not provided yet). Remove the exclusions in
// Package.swift and this file when the crypto library lands.
const char *nx_moonlight_common_c_vendored = "moonlight-common-c, enet and nanors vendored, not yet linked";
