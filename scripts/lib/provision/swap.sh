#!/usr/bin/env bash
#
# Swap sizing and persistence helpers, sourced by provision.sh after common.sh.
# Sourcing defines functions only; these are not standalone command-line scripts.
# setup_swap requires root, a prior fstab backup, util-linux, and coreutils.
# It targets min(2 x RAM, 4 GiB), counts existing swap, and adds /swapfile.infra
# on ext4/XFS with mode 600 and an fstab entry after successful activation.
# Requires 1 GiB of remaining disk; refuses conflicting files/inactive fstab swap.
# Reruns reuse matching swap; no automatic resize, swapoff, or VM tuning.
# Failures call fail; allocation failures remove only the newly created file.
# Activation failures retain the file; subsequent failures do not undo active swap.
# No shared mutable state. swap_target_mib takes RAM in KiB and prints MiB.

# Round up to MiB so a small amount of reserved RAM does not under-size swap.
swap_target_mib() {
  local ram_kib=$1
  local target_mib=$(( (ram_kib * 2 + 1023) / 1024 ))

  if (( target_mib > 4096 )); then
    target_mib=4096
  fi

  printf '%s\n' "$target_mib"
}

setup_swap() {
  local swap_file=/swapfile.infra
  local ram_kib target_mib active_swap active_mib required_mib
  local filesystem available_kib existing_mib entry_count entry resolved_source

  ram_kib=$(awk '$1 == "MemTotal:" {print $2}' /proc/meminfo)
  [[ $ram_kib =~ ^[0-9]+$ && $ram_kib -gt 0 ]] || fail 'Cannot determine system RAM.'
  target_mib=$(swap_target_mib "$ram_kib")
  [[ ! -L $swap_file && ! -L /etc/fstab ]] || fail 'Refusing symlinked swap file or fstab.'

  # Count other active swap, preserving it rather than swapping memory back in.
  active_swap=$(swapon --show --bytes --noheadings --raw --output NAME,SIZE)
  active_mib=$(awk -v managed="$swap_file" '
    $1 != managed {total += $2}
    END {printf "%.0f\n", int((total + 1048575) / 1048576)}
  ' <<< "$active_swap")
  required_mib=$((target_mib - active_mib))

  # Inactive fstab swap could increase total swap on the next boot.
  while read -r entry; do
    [[ $entry == "$swap_file" ]] && continue
    resolved_source=$(findmnt --fstab --evaluate --types swap --source "$entry" --noheadings --output SOURCE) ||
      fail "Cannot resolve fstab swap ($entry)."
    if ! awk -v source="$resolved_source" '$1 == source {found=1} END {exit !found}' <<< "$active_swap"; then
      fail "Inactive fstab swap ($entry) needs review before allocating more swap."
    fi
  done < <(awk '$1 !~ /^#/ && $3 == "swap" {print $1}' /etc/fstab)

  if (( required_mib <= 0 )); then
    echo "Existing swap meets the ${target_mib} MiB target; leaving it unchanged."
    return
  fi

  entry_count=$(awk -v path="$swap_file" '$1 == path {count++} END {print count+0}' /etc/fstab)
  if (( entry_count > 0 )); then
    [[ $entry_count == 1 ]] || fail 'Duplicate managed swap entries in fstab.'
    awk -v path="$swap_file" '
      $1 == path && $2 == "none" && $3 == "swap" && $4 == "sw" && $5 == 0 && $6 == 0 {valid=1}
      END {exit !valid}
    ' /etc/fstab || fail 'Existing managed swap fstab entry needs review.'
  fi

  if [[ -e $swap_file ]]; then
    [[ -f $swap_file && $(stat -c %u "$swap_file") == 0 ]] ||
      fail 'Managed swap must be a root-owned regular file.'
    existing_mib=$(( $(stat -c %s "$swap_file") / 1048576 ))
    [[ $existing_mib == "$required_mib" ]] ||
      fail 'Existing managed swap size differs from target; resize manually without risking active swap.'
    [[ $(blkid -p -s TYPE -o value "$swap_file") == swap ]] ||
      fail 'Existing managed file is not formatted swap.'
  else
    filesystem=$(findmnt --noheadings --output FSTYPE --target /)
    [[ $filesystem == ext4 || $filesystem == xfs ]] ||
      fail "Automatic swap creation supports ext4/XFS, not $filesystem. Configure swap manually."
    available_kib=$(df -Pk / | awk 'NR == 2 {print $4}')
    (( available_kib >= required_mib * 1024 + 1048576 )) ||
      fail 'Insufficient disk space for swap plus 1 GiB of free space.'

    # dd allocates real blocks; sparse files cannot be used as swap.
    if ! (
      set -o noclobber
      : > "$swap_file"
    ); then
      fail 'Swap path appeared during provisioning; refusing to overwrite it.'
    fi
    chmod 600 "$swap_file"
    if ! dd if=/dev/zero of="$swap_file" bs=1M count="$required_mib" conv=fsync status=none ||
       ! mkswap "$swap_file"; then
      rm -f "$swap_file"
      fail 'Swap allocation/formatting failed; removed the new file.'
    fi
  fi

  chmod 600 "$swap_file"
  if ! awk -v path="$swap_file" '$1 == path {found=1} END {exit !found}' <<< "$active_swap"; then
    swapon "$swap_file" || fail 'Swap activation failed; file retained for inspection, fstab unchanged.'
  fi

  if (( entry_count == 0 )); then
    printf '\n%s none swap sw 0 0\n' "$swap_file" >> /etc/fstab
    systemctl daemon-reload
  fi

  echo "Swap ready: $required_mib MiB in $swap_file (total target: $target_mib MiB)."
}
