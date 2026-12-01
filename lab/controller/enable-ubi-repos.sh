#!/usr/bin/env bash
# LAB ONLY. Adds Red Hat's public, subscription-free UBI 10 repositories to a RHEL 10 host.
# Use when the host has no active Red Hat subscription (dnf returns HTTP 403 / "no repositories
# available through subscriptions"). UBI packages are official Red Hat builds, signed with the
# Red Hat release key, but UBI contains only a subset of RHEL.
#
# Remove later with:  rm /etc/yum.repos.d/ubi10-lab.repo
set -euo pipefail

major="$(rpm -E %rhel)"
if [ "${major}" != "10" ]; then
  echo "This script targets RHEL 10 (found: ${major})."; exit 1
fi

sudo tee /etc/yum.repos.d/ubi10-lab.repo >/dev/null <<'EOF'
# Managed by MSSQL_Server_Deployment/lab/controller/enable-ubi-repos.sh (LAB ONLY)
[ubi-10-baseos-lab]
name=Red Hat UBI 10 BaseOS (lab)
baseurl=https://cdn-ubi.redhat.com/content/public/ubi/dist/ubi10/10/$basearch/baseos/os
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-redhat-release

[ubi-10-appstream-lab]
name=Red Hat UBI 10 AppStream (lab)
baseurl=https://cdn-ubi.redhat.com/content/public/ubi/dist/ubi10/10/$basearch/appstream/os
enabled=1
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-redhat-release
EOF

echo "UBI 10 repositories added. Availability of required packages:"
for p in krb5-workstation krb5-devel gcc python3-devel; do
  if dnf -q --disablerepo='*' --enablerepo='ubi-10-*-lab' list --available "$p" >/dev/null 2>&1 \
     || rpm -q "$p" >/dev/null 2>&1; then
    echo "  available  $p"
  else
    echo "  NOT FOUND  $p"
  fi
done
