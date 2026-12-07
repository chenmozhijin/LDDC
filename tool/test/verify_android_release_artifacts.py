#!/usr/bin/env python3
"""验证 Android APK/AAB 已签名且签名者匹配本次 CI 证书。"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path
from zipfile import BadZipFile, ZipFile


APK_CERTIFICATE_PATTERN = re.compile(
    r"certificate SHA-256 digest:\s*([0-9a-fA-F:]+)", re.IGNORECASE
)
AAB_CERTIFICATE_PATTERN = re.compile(r"^\s*SHA256:\s*([0-9a-fA-F:]+)\s*$", re.MULTILINE)


def normalize_fingerprint(value: str) -> str:
    normalized = value.replace(":", "").replace(" ", "").lower()
    if not re.fullmatch(r"[0-9a-f]{64}", normalized):
        raise ValueError("预期 SHA-256 证书指纹必须是 64 个十六进制字符")
    return normalized


def run_command(command: list[str]) -> subprocess.CompletedProcess[str]:
    if os.name == "nt" and Path(command[0]).suffix.lower() in {".bat", ".cmd"}:
        result = subprocess.run(
            subprocess.list2cmdline(command),
            capture_output=True,
            text=True,
            check=False,
            shell=True,
        )
    else:
        result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise ValueError(
            f"命令失败（{result.returncode}）：{' '.join(command)}\n"
            f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return result


def verify_apk(apksigner: Path, apk: Path, expected_fingerprint: str) -> None:
    result = run_command(
        [
            str(apksigner),
            "verify",
            "--min-sdk-version",
            "21",
            "--print-certs",
            str(apk),
        ]
    )
    fingerprints = {
        normalize_fingerprint(match)
        for match in APK_CERTIFICATE_PATTERN.findall(
            f"{result.stdout}\n{result.stderr}"
        )
    }
    if not fingerprints:
        raise ValueError(f"APK 未返回签名证书 SHA-256 指纹：{apk}")
    if expected_fingerprint not in fingerprints:
        raise ValueError(f"APK 签名者与本次 CI 证书不匹配：{apk}")


def verify_aab(
    jarsigner: str,
    keytool: str,
    aab: Path,
    expected_fingerprint: str,
) -> None:
    run_command([jarsigner, "-verify", str(aab)])
    _verify_aab_archive_entries_are_signed(aab)

    certificate = run_command([keytool, "-printcert", "-jarfile", str(aab)])
    fingerprints = {
        normalize_fingerprint(match)
        for match in AAB_CERTIFICATE_PATTERN.findall(
            f"{certificate.stdout}\n{certificate.stderr}"
        )
    }
    if not fingerprints:
        raise ValueError(f"AAB 未返回签名证书 SHA-256 指纹：{aab}")
    if expected_fingerprint not in fingerprints:
        raise ValueError(f"AAB 签名者与本次 CI 证书不匹配：{aab}")


def _verify_aab_archive_entries_are_signed(aab: Path) -> None:
    try:
        with ZipFile(aab) as archive:
            entries = {
                item.filename
                for item in archive.infolist()
                if not item.is_dir()
            }
            manifest = archive.read("META-INF/MANIFEST.MF").decode("utf-8")
    except (BadZipFile, KeyError, UnicodeDecodeError) as error:
        raise ValueError(f"AAB JAR 清单无效：{aab}") from error

    manifest_entries: set[str] = set()
    current_header = ""
    for line in manifest.replace("\r\n", "\n").split("\n"):
        if line.startswith(" "):
            current_header += line[1:]
            continue
        if current_header.lower().startswith("name: "):
            manifest_entries.add(current_header[6:])
        current_header = line
    if current_header.lower().startswith("name: "):
        manifest_entries.add(current_header[6:])

    unsigned_entries = sorted(
        entry
        for entry in entries
        if not _is_jar_signature_metadata(entry)
        and entry not in manifest_entries
    )
    if unsigned_entries:
        preview = ", ".join(unsigned_entries[:10])
        raise ValueError(f"AAB 含有未纳入签名清单的文件：{preview}")


def _is_jar_signature_metadata(entry: str) -> bool:
    if not entry.upper().startswith("META-INF/"):
        return False
    name = entry.rsplit("/", maxsplit=1)[-1].upper()
    return (
        name == "MANIFEST.MF"
        or name.startswith("SIG-")
        or name.endswith((".SF", ".RSA", ".DSA", ".EC"))
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apksigner", type=Path, required=True)
    parser.add_argument("--jarsigner", required=True)
    parser.add_argument("--keytool", required=True)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--aab", type=Path, required=True)
    parser.add_argument("--expected-certificate-sha256", required=True)
    args = parser.parse_args(argv)

    try:
        expected_fingerprint = normalize_fingerprint(
            args.expected_certificate_sha256
        )
        for artifact in (args.apk, args.aab):
            if not artifact.is_file():
                raise ValueError(f"Android 发行产物不存在：{artifact}")
        verify_apk(args.apksigner, args.apk, expected_fingerprint)
        verify_aab(
            args.jarsigner,
            args.keytool,
            args.aab,
            expected_fingerprint,
        )
    except (OSError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1

    print("APK 和 AAB 签名有效，且签名者与本次 CI 证书一致。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
