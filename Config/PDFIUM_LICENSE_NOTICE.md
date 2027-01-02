# PDFium Third-Party Notice & Provenance

- **Component:** PDFium (non-V8, non-XFA release build)
- **Upstream Project:** Google PDFium (`https://pdfium.googlesource.com/pdfium/`)
- **Binary Distribution:** `bblanchon/pdfium-binaries` (third-party precompiled binaries, **not** official Google binaries)
- **Pinned Revision:** `chromium/8244` (published `2026-12-29`)
- **License:** BSD-style license (see `LICENSE` bundled inside `PDFium.xcframework`)
- **SHA-256 Checksums:** Tracked in `Config/pdfium-version.env` and verified strictly in `.github/workflows/pdfium-build.yml`

When updating PDFium for security maintenance:
1. Update the tag, date, and all four SHA-256 checksums in `Config/pdfium-version.env`.
2. Run `.github/workflows/pdfium-build.yml` to verify checksums, architectures, minimum iOS deployment target, and XCFramework packaging.
3. Re-run the Phase 1 smoke test on a physical iPhone before updating `ios-build.yml`.
