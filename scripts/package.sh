#!/bin/bash
# Pack lepton14_armada/ as the one top-level folder Decky Compat Loader unpacks into compatibilitytools.d.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-$(< lepton14_armada/version)}"
if [[ ! "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "version must look like 0.0.0, got ${version}" >&2
    exit 1
fi
name="lepton14_armada-${version}.tar.gz"
rm -rf out
mkdir -p out/stage
cp -a lepton14_armada out/stage/
printf '%s\n' "${version}" >out/stage/lepton14_armada/version
chmod 0755 out/stage/lepton14_armada/lepton
# Fixed order, owner and times so the same commit always packs to the same bytes.
tar -C out/stage --sort=name --owner=0 --group=0 --numeric-owner \
    --mtime="@$(git log -1 --format=%ct)" -cf - lepton14_armada | gzip -9n >"out/${name}"
(cd out && sha256sum "${name}" >"${name}.sha256sum")
echo "out/${name}"
