# provision.tcl - self-provisioning script for Cisco Catalyst Micro (CMICR)
# Runs from the bootstrap config's kron job 2 minutes after boot.
# Logs to syslog (PROVISION: ...) AND flash:provision.log.
#
# Two passes on a factory unit, one if it already runs the target IOS:
#   pass 1  version != target: copy tar (HTTP), md5, install, reload
#   pass 2  version == target: fetch configs/<serial>.cfg, pre-create
#           its VLANs, copy to startup-config, reload
# Any error: log it and return. No reload, unit stays in bootstrap.
# Re-run by hand: tclsh tftp://10.101.0.1/provision.tcl
#
# Hardened 2026-09-17 after the first staged unit:
#   - the image copy is md5-verified before install (a collided or
#     truncated transfer used to reach 'archive download-sw' and fail
#     with a tar checksum error)
#   - reload ONLY after a successful install; any failure leaves the
#     box parked in bootstrap (reachable, provision.log explains) instead
#     of reloading in a loop every 3.5 minutes
#   - VLANs from the final config are pre-created in vlan.dat before the
#     config is written to startup, so the interface lines never race
#     the VLAN database at boot ('% Access VLAN does not exist')
#   - the IOS tar is deleted from flash once the box is provisioned
#
# target_version / target_image / target_md5 go together. Change all
# three, drop the tar in images/, then run tests/run.sh.

# Staging server (a Mac here, USB adapter en7). Serves this script, the
# configs and the image.
set tftp_server    "10.101.0.1"
set target_version "15.2(7)E13"
set target_image   "cmicr-universalk9-tar.152-7.E13.tar"
set target_md5     "9ef6df1ed85557338028498b8e0e5633"
set image_path     "images"
# The 13 MB image is fetched over HTTP (TCP): IOS 15.2E's TFTP client
# aborts with "Illegal operation" on the first retransmit, which on
# this staging link happened 5 times out of 6. python -m http.server
# on the staging server serves the same root on this port.
set http_port      "8080"
set log_file       "flash:provision.log"

# One line per event, to two places:
#   "send log"            -> syslog, so it shows on the console as
#                            PROVISION: ... while someone is watching
#   flash:provision.log   -> stays on the unit, readable afterwards with
#                            "more flash:provision.log"
# Both in catch: a full flash or a logging hiccup must not stop the run.
proc log_msg {msg} {
    global log_file
    catch { exec "send log \"PROVISION: $msg\"" }
    catch {
        set fp [open $log_file "a"]
        puts $fp "[clock format [clock seconds]] $msg"
        close $fp
    }
}

log_msg "=== provision.tcl started ==="

# --- Step 1: identity + running version ---------------------------------
# "exec" runs an IOS exec command and returns its output as text.
# Two regexps on "show version":
#   "System serial number : FOC1000A001"  -> serial, names the config file
#   "... Version 15.2(8)E6, RELEASE ..."  -> running version
# No match on either = not a unit we know how to handle: stop.
set ver_output [exec "show version"]
if {![regexp {System serial number\s*:\s*(\S+)} $ver_output -> serial]} {
    log_msg "ERROR: cannot read serial from show version - stopping"
    return
}
if {![regexp {Version (\S+),} $ver_output -> current_version]} {
    log_msg "ERROR: cannot read running version - stopping"
    return
}
log_msg "Serial: $serial  running: $current_version  target: $target_version"

# "ios_config" enters config mode, applies the lines, leaves again.
# bootstrap.cfg sets this too; repeated for runs started on a unit that
# got here another way.
ios_config "file prompt quiet"

# --- Step 2: firmware --------------------------------------------------------
# Plain string compare with target_version. Older AND newer both count
# as "wrong": the estate runs one version, so a unit that ships with a
# newer IOS is brought back to the target too.
if { $current_version != $target_version } {
    log_msg "FIRMWARE UPGRADE REQUIRED: $current_version -> $target_version"
    # Re-arm the kron occurrence BEFORE saving: a oneshot occurrence is
    # deleted from the running-config once it has fired, so if this run
    # was started by hand (tclsh ...) the saved config would carry no
    # trigger for the config pass after the upgrade reload.
    ios_config "kron occurrence SELF_PROVISION in 2 oneshot" "policy-list SELF_PROVISION"
    # Save bootstrap + re-armed kron: this is the config the unit boots
    # with after the install, and what triggers pass 2.
    exec "write memory"

    # ~13 MB, about a minute. The copy's own result is not checked:
    # the md5 below decides whether the file arrived.
    log_msg "Copying $target_image to flash over HTTP..."
    catch { exec "copy http://$tftp_server:$http_port/$image_path/$target_image flash:/$target_image" }

    # "verify /md5 <file> <hash>" makes the switch hash the file itself
    # and prints "Verified" on a match. Anything else: delete the tar
    # so the next attempt starts clean, and stop without reload.
    set verify_out ""
    catch { set verify_out [exec "verify /md5 flash:/$target_image $target_md5"] }
    if {[string first "Verified" $verify_out] < 0} {
        log_msg "ERROR: $target_image failed md5 verification (transfer incomplete or corrupt) - staying in bootstrap, no reload"
        catch { exec "delete /force flash:/$target_image" }
        return
    }
    log_msg "Image md5 verified, installing (this takes a few minutes)..."

    # "archive download-sw /overwrite" unpacks the tar over the current
    # image and points the boot variable at the new one. Takes a few
    # minutes. Reload only on IOS's own success message; on anything
    # else the tail of the output goes to the log.
    set inst_out ""
    catch { set inst_out [exec "archive download-sw /overwrite flash:/$target_image"] }
    if {[string first "New software image installed" $inst_out] < 0} {
        log_msg "ERROR: archive download-sw did not report success - staying in bootstrap, no reload. Tail: [string range $inst_out end-300 end]"
        return
    }
    log_msg "Install OK - reloading into $target_version"
    # The reason string tells the two reloads apart afterwards
    # (FIRMWARE_UPGRADE here, SELF_PROVISION_COMPLETE at the end).
    exec "reload reason FIRMWARE_UPGRADE"
    return
}

# --- Step 3: firmware correct -> fetch the per-serial config -----------------
# Small file, TFTP is fine here. It goes to flash first, not straight to
# startup-config: step 3b needs to read it.
# Missing file = serial not in the sheet / not rendered / not copied to
# configs/. Stop; "file prompt quiet" is switched back off so whoever
# logs in to look gets normal prompts.
log_msg "FIRMWARE CORRECT, PROVISIONING CONFIG for $serial"
set cfg_local "flash:/$serial.cfg"
set copy_out ""
catch { set copy_out [exec "copy tftp://$tftp_server/configs/$serial.cfg $cfg_local"] }
if {[string first "bytes copied" $copy_out] < 0 && [string first "OK" $copy_out] < 0} {
    log_msg "ERROR: could not fetch configs/$serial.cfg (rendered and copied to configs/?) - staying in bootstrap. Output: [string range $copy_out 0 200]"
    ios_config "no file prompt quiet"
    return
}

# --- Step 3b: pre-create the config's VLANs in vlan.dat ----------------------
# VLANs live in vlan.dat, not in startup-config (VTP transparent keeps
# them local to this unit). Walk the fetched file line by line: on
# "vlan N" create the VLAN, on the " name X" right under it set the name.
# Without this the first boot logs "% Access VLAN does not exist.
# Creating vlan N" and the VLANs end up without their names.
ios_config "vtp mode transparent"
set fp [open $cfg_local r]
set cfg_data [read $fp]
close $fp
set vid ""
set nvlan 0
foreach line [split $cfg_data "\n"] {
    if {[regexp {^vlan (\d+)\s*$} $line -> v]} {
        set vid $v
        ios_config "vlan $vid"
        incr nvlan
        continue
    }
    if {$vid != "" && [regexp {^ name (\S+)} $line -> nm]} {
        ios_config "vlan $vid" "name $nm"
        set vid ""
    }
}
log_msg "Pre-created $nvlan VLAN(s) in vlan.dat"

# --- Step 3c: install config, clean up, reload ------------------------------
# The unit keeps running the bootstrap until the reload; only
# startup-config is replaced. Check IOS's own "bytes copied" before
# cleaning up. Then: tar and temp copy off flash, last reload.
# After it the unit is on its static mgmt address in the site VLAN and
# cannot reach 10.101.0.1 any more: no further log lines is the success
# signal on the staging server.
set st_out ""
catch { set st_out [exec "copy $cfg_local startup-config"] }
if {[string first "bytes copied" $st_out] < 0 && [string first "OK" $st_out] < 0} {
    log_msg "ERROR: copy to startup-config failed - staying in bootstrap. Output: [string range $st_out 0 200]"
    ios_config "no file prompt quiet"
    return
}
catch { exec "delete /force flash:/$target_image" }
catch { exec "delete /force $cfg_local" }
log_msg "Config installed - reloading (SELF_PROVISION_COMPLETE)"
exec "reload reason SELF_PROVISION_COMPLETE"
