#!/usr/bin/bash

# Replace Bazzite's kernel with the kernel-tishy build of the same version,
# which carries a few extra patches (see github.com/sunshowers/kernel-tishy).
#
# The kernel-tishy RPMs have exactly the same name, version and release as
# Bazzite's, so this reinstalls them in place rather than swapping versions.
# Bazzite ships prebuilt kmod-* modules, and a module only loads on a kernel
# with the exact release it was built for, so keeping the release the same is
# what keeps those modules working.

set -eoux pipefail

echo "::group::Executing install-kernel-tishy"
trap 'echo "::endgroup::"' EXIT

RPM_DIR=/rpms/kernel

# These are the kernel packages that Bazzite installs from OGC. Bazzite takes
# kernel-tools and kernel-tools-libs from Fedora instead, so they're left alone.
pkgs=(
    kernel
    kernel-core
    kernel-modules
    kernel-devel
    kernel-devel-matched
)

base_kver=$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)
tishy_kver=$(rpm -qp --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' "$RPM_DIR"/kernel-core-[0-9]*.rpm)
if [[ "$base_kver" != "$tishy_kver" ]]; then
    set +x
    echo "error: the base image has kernel ${base_kver}, but kernel-tishy is ${tishy_kver}." >&2
    echo "kernel-tishy has to match the base image's kernel exactly, because Bazzite's" >&2
    echo "kmod-* modules only load on the kernel release they were built for." >&2
    echo "To fix this, update KERNEL_VERSION and fedora/config in kernel-tishy to" >&2
    echo "${base_kver%.*} and rebuild it, or stop installing kernel-tishy if the new" >&2
    echo "Bazzite kernel already has the fixes." >&2
    exit 1
fi

# Installing a kernel runs the kernel-install hooks, which would call dracut and
# rpm-ostree. Those fail inside a container build, so replace them with no-ops
# for the duration of the install. The Containerfile rebuilds the initramfs
# separately afterwards.
pushd /usr/lib/kernel/install.d
mv 05-rpmostree.install 05-rpmostree.install.bak
mv 50-dracut.install 50-dracut.install.bak
printf '%s\n' '#!/bin/sh' 'exit 0' > 05-rpmostree.install
printf '%s\n' '#!/bin/sh' 'exit 0' > 50-dracut.install
chmod +x 05-rpmostree.install 50-dracut.install
popd

rpm_files=()
for pkg in "${pkgs[@]}"; do
    rpm_files+=("${RPM_DIR}/${pkg}-${tishy_kver}.rpm")
done
dnf5 -y reinstall "${rpm_files[@]}"

# Regenerate the module dependency files, so that they cover both the reinstalled
# kernel modules and Bazzite's kmod-* modules in extra/.
depmod -a "$tishy_kver"

pushd /usr/lib/kernel/install.d
mv -f 05-rpmostree.install.bak 05-rpmostree.install
mv -f 50-dracut.install.bak 50-dracut.install
popd

# Bazzite's base image has an empty /boot, because bootc deploys the kernel from
# /usr/lib/modules and ignores /boot in the image. The reinstall's scriptlets put
# a second copy of the kernel and some bootloader entries there, so empty it
# again. Otherwise `bootc container lint` warns about a non-empty /boot.
find /boot -mindepth 1 -delete

# The RPM database can't show the swap through the version, since that didn't
# change. Check the build host instead, so that a reinstall that silently kept
# Bazzite's packages fails the build.
for pkg in "${pkgs[@]}"; do
    installed_host=$(rpm -q --qf '%{BUILDHOST}' "$pkg")
    tishy_host=$(rpm -qp --qf '%{BUILDHOST}' "${RPM_DIR}/${pkg}-${tishy_kver}.rpm")
    if [[ "$installed_host" != "$tishy_host" ]]; then
        set +x
        echo "error: ${pkg} was built on ${installed_host}, but the kernel-tishy RPM was" >&2
        echo "built on ${tishy_host}, so the reinstall didn't take effect." >&2
        exit 1
    fi
done
