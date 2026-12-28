#!/bin/bash
# Install and verify Vulkan for headless GPU compute.
exec >>/var/log/jetson-vulkan.log 2>&1
set -eu
export DEBIAN_FRONTEND=noninteractive

echo "==== $(date -Is) Vulkan Setup ===="
. "$(dirname "$0")/lib-retry.sh"

echo "-- installing vulkan-tools and libvulkan1 --"
retry 3 30 apt-get -y update || { echo "FAILED: apt-get update"; exit 1; }
retry 3 30 apt-get -y install vulkan-tools libvulkan1 \
    || { echo "FAILED: apt-get install vulkan-tools libvulkan1"; exit 1; }

echo "-- verifying Vulkan device --"
if vulkaninfo --summary | grep -q "NVIDIA Tegra X1"; then
    echo "Vulkan verification SUCCESS: NVIDIA Tegra X1 detected"
    echo "VULKAN_DONE"
else
    echo "Vulkan verification FAILED: NVIDIA GPU not found in vulkaninfo"
    exit 1
fi

echo "==== Vulkan Setup Complete ===="
