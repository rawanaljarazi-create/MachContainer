#!/usr/bin/env python3
"""Static verifier for MachContainer XcodeGen, plists, entitlements, C11 JIT shim, and CI."""

from __future__ import annotations

import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def check(cond: bool, msg: str, errors: list[str]) -> None:
    if not cond:
        errors.append(msg)


def main() -> int:
    errors: list[str] = []

    info_path = ROOT / "Resources" / "Info.plist"
    privacy_path = ROOT / "Resources" / "PrivacyInfo.xcprivacy"
    ent_path = ROOT / "Resources" / "MachContainer.entitlements"
    paid_ent_path = ROOT / "Resources" / "MachContainer-PaidDev.entitlements"
    proj_path = ROOT / "project.yml"
    ci_path = ROOT / ".github" / "workflows" / "build-ipa.yml"

    for p in (info_path, privacy_path, ent_path, paid_ent_path, proj_path, ci_path):
        check(p.is_file(), f"Missing required file: {p.relative_to(ROOT)}", errors)

    if errors:
        for e in errors:
            print(f"[FAIL] {e}")
        return 1

    info = plistlib.loads(info_path.read_bytes())
    check(info.get("CFBundleShortVersionString") == "$(MARKETING_VERSION)", "Info.plist must use $(MARKETING_VERSION)", errors)
    check(info.get("CFBundleVersion") == "$(CURRENT_PROJECT_VERSION)", "Info.plist must use $(CURRENT_PROJECT_VERSION)", errors)
    check(info.get("UIFileSharingEnabled") is True, "UIFileSharingEnabled must be true", errors)
    check(info.get("LSSupportsOpeningDocumentsInPlace") is True, "LSSupportsOpeningDocumentsInPlace must be true", errors)
    schemes = set(info.get("LSApplicationQueriesSchemes") or [])
    for s in ("stikjit", "sidestore", "altstore"):
        check(s in schemes, f"Missing {s} in LSApplicationQueriesSchemes", errors)

    privacy = plistlib.loads(privacy_path.read_bytes())
    check(privacy.get("NSPrivacyTracking") is False, "PrivacyInfo.xcprivacy must declare NSPrivacyTracking=false", errors)

    ent = plistlib.loads(ent_path.read_bytes())
    check(ent.get("get-task-allow") is True, "MachContainer.entitlements must enable get-task-allow", errors)
    check("com.apple.private.security.no-sandbox" not in ent, "Never include private no-sandbox entitlement", errors)

    paid_ent = plistlib.loads(paid_ent_path.read_bytes())
    check(paid_ent.get("com.apple.developer.kernel.extended-virtual-addressing") is True, "PaidDev entitlements missing extended-virtual-addressing", errors)

    ci_text = ci_path.read_text()
    check("CODE_SIGNING_ALLOWED=NO" in ci_text, "CI missing CODE_SIGNING_ALLOWED=NO", errors)
    check("generic/platform=iOS" in ci_text, "CI missing generic/platform=iOS", errors)
    check("zip -qry" in ci_text, "CI missing zip -qry", errors)
    check("_CodeSignature" in ci_text, "CI must strip _CodeSignature", errors)

    # Syntax-check C11 JIT shim if a C compiler is present
    cc = shutil.which("clang") or shutil.which("gcc") or shutil.which("cc")
    if cc:
        res = subprocess.run(
            [cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-fsyntax-only", str(ROOT / "Sources/JIT/JITCSOps.c")],
            capture_output=True,
            text=True,
        )
        check(res.returncode == 0, f"JITCSOps.c failed C11 syntax check: {res.stderr}", errors)

    if errors:
        for e in errors:
            print(f"[FAIL] {e}")
        return 1

    print("[PASS] MachContainer build config, plists, entitlements, C11 JIT shim, and CI verified (0 errors).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
