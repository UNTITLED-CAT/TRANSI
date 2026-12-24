#!/usr/bin/env python3
"""Puts a version of the app where the phones look for it: the branch "apk" of the repository.

Usage: release.py APK REPOSITORY NOTE...

The branch has one commit only, so old files do not pile up. The notes are what the app shows.
TRAILERS may hold more lines for the message of the commit.
"""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile


def main(apk, repository, *notes):
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    with open(os.path.join(here, "pubspec.yaml"), encoding="utf-8") as f:
        version = re.search(r"^version: ([\d.]+)\+", f.read(), re.M)[1]
    with open(apk, "rb") as f:
        body = f.read()
    name = f"transi-{version}.apk"
    about = {"format": 1, "version": version, "notes": notes,
             "file": {"name": name, "size": len(body), "sha256": hashlib.sha256(body).hexdigest()}}
    with tempfile.TemporaryDirectory() as folder:
        shutil.copyfile(apk, os.path.join(folder, name))
        with open(os.path.join(folder, "latest.json"), "w", encoding="utf-8") as f:
            json.dump(about, f, ensure_ascii=False, indent=1)
        with open(os.path.join(folder, "README.md"), "w", encoding="utf-8") as f:
            f.write(f"Transi {version} для Android 8 и новее, arm64. Исходный код в ветке main, лицензия GPL-3.0.\n")
        for command in (("init", "-q", "-b", "apk"), ("add", "."), ("commit", "-qm", f"Transi {version}\n\n{os.environ.get('TRAILERS', '')}"),
                        ("push", "-q", "--force", repository, "apk")):
            subprocess.run(("git", *command), cwd=folder, check=True)
    print(json.dumps(about, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main(*sys.argv[1:])
