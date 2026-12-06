#!/bin/bash

set -ouex pipefail

# Runs before any install, so system_files/etc/yum.repos.d/google-cloud-cli.repo
# is in place by the time dnf5 resolves the google-cloud-* packages below.
cp -avf "/ctx/system_files"/. /

# Cloudflare only publishes rpm/<N> for a new Fedora some time after it ships,
# so pin the WARP repo to the newest release it serves, at or below this one.
# Its rpms are not tied to a release (the fc44 build installs fine on 45). The
# repo is enabled, so this runs before the first dnf5 call, which would
# otherwise retry the missing URL. The pinned file also ships in the image, so
# the deployed system does not request it either.
fedora=$(rpm -E %fedora)
warp_rel=${fedora}
until curl -fsSL -o /dev/null "https://pkg.cloudflareclient.com/rpm/${warp_rel}/repodata/repomd.xml"; do
    warp_rel=$((warp_rel - 1))
    if ((warp_rel < fedora - 2)); then
        echo "No Cloudflare WARP repo for Fedora ${fedora} or the two releases before it" >&2
        exit 1
    fi
done
sed -i "s|/rpm/\$releasever|/rpm/${warp_rel}|" /etc/yum.repos.d/cloudflare-warp.repo

### Fedora repos

dnf5 install -y \
    dejavu-sans-fonts \
    google-noto-sans-fonts \
    liberation-fonts \
    niri \
    noctalia \
    sassc \
    tilix \
    twinkle

### CLI tools
# helm is v4 and helm3 is v3. They install /usr/bin/helm and /usr/bin/helm3
# respectively, so the two coexist.

dnf5 install -y \
    ansible \
    azure-cli \
    hadolint \
    helm \
    helm3 \
    k9s \
    kubernetes-client \
    kustomize \
    pipx \
    pre-commit \
    ripgrep \
    uv \
    yamllint \
    yq

### Google Cloud SDK
# Repo comes from system_files; the key is fetched over https at build time.
#
# Upstream renamed google-cloud-sdk-* to google-cloud-cli-*. The old names still
# resolve through Obsoletes, but are spelled out here so the transaction does not
# depend on that chain staying in place.

dnf5 install -y \
    google-cloud-cli \
    google-cloud-cli-gke-gcloud-auth-plugin \
    google-cloud-cli-package-go-module

### ghostty
# Both scottames/ghostty and duxlabs/dux-repo ship a `ghostty` package.
# Installing here, before dux-repo is enabled, pins it to the scottames build
# regardless of which COPR happens to carry the higher version.

#
# ghostty-devel carries libghostty-vt: headers under /usr/include/ghostty, the
# shared and static libraries, and libghostty-vt.pc. Jetway's terminal widget
# links against it.

dnf5 -y copr enable scottames/ghostty
dnf5 install -y \
    ghostty \
    ghostty-devel
dnf5 -y copr disable scottames/ghostty

### Jetway development
# Build dependencies for Jetway (Rust + GTK4/libadwaita on libghostty-vt), so it
# builds on the host instead of in a toolbox. clang provides libclang for
# bindgen. zig is a fallback for building a newer libghostty-vt release from
# source than the COPR ships.

dnf5 install -y \
    clang \
    gtk4-devel \
    libadwaita-devel \
    zig

### DankMaterialShell
# DMS 2.1 moved its packages from the retired avengemedia COPRs to Dux Labs:
# avengemedia/dms -> duxlabs/dms, avengemedia/danklinux -> duxlabs/dux-repo.
# https://duxlabs.dev/blog/v2-1-release#move-to-the-dux-labs-repositories
#
# dux-repo is declared as a runtime-dependency COPR of the dms project. dnf5 can
# resolve that indirection on a live system, but it is not reliable inside a
# container build, so both projects are enabled explicitly.

dnf5 -y copr enable duxlabs/dms
dnf5 -y copr enable duxlabs/dux-repo
dnf5 install -y \
    dms
dnf5 -y copr disable duxlabs/dms
dnf5 -y copr disable duxlabs/dux-repo

### Umbriel
# Only Terra packages the compositor for Fedora, as nightly snapshots. Its repo
# file ships disabled from system_files and only lets these two packages through,
# so every dependency (wlroots, xwayland-satellite, ...) still comes from Fedora.
# The portal is pulled in as a dependency but listed so it stays explicit.

dnf5 install -y --enablerepo=terra \
    umbriel-nightly \
    xdg-desktop-portal-umbriel-nightly

### Cloudflare WARP
# Repo comes from system_files. Its release was pinned at the top of this
# script, to whatever Cloudflare serves.
#
# The rpm's postinstall copies its unit out of /opt into /etc/systemd/system but
# stops short of enabling it, so warp-svc is enabled explicitly. The daemon only
# idles until `warp-cli registration new` and `warp-cli connect` are run.

dnf5 install -y cloudflare-warp
systemctl enable warp-svc.service

### Signature policy
# The base image only trusts ghcr.io/ublue-os, so `bootc switch
# --enforce-container-sigpolicy` onto this image would be rejected without an
# entry of its own. policy.json is a single file rather than a drop-in
# directory, so the entry is merged in here instead of shipped in system_files.
# The key itself and the registries.d drop-in do come from system_files.

POLICY=/etc/containers/policy.json
jq '.transports.docker["ghcr.io/andrefmarques/turbofin"] = [{
      "type": "sigstoreSigned",
      "keyPath": "/usr/lib/pki/containers/turbofin.pub",
      "signedIdentity": { "type": "matchRepository" }
    }]' "${POLICY}" > "${POLICY}.new"
mv "${POLICY}.new" "${POLICY}"
