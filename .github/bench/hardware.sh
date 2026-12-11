#!/usr/bin/env bash
# What the runner is: chip, cores, memory, OS, GPU, load. Serial numbers and
# hardware UUIDs are left out.
set -uo pipefail
for key in hw.model machdep.cpu.brand_string hw.ncpu hw.physicalcpu hw.perflevel0.physicalcpu \
  hw.perflevel1.physicalcpu hw.memsize kern.hv_vmm_present vm.loadavg; do
  printf '%s: %s\n' "$key" "$(sysctl -n "$key" 2>/dev/null || echo n/a)"
done
sw_vers
xcodebuild -version 2>/dev/null | head -2
df -h / | tail -1
system_profiler SPHardwareDataType SPDisplaysDataType 2>/dev/null \
  | grep -viE 'serial|uuid|udid|provisioning'
