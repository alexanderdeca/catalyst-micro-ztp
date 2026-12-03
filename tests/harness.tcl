# Dry-run harness for provision.tcl: stubs IOS tclsh's exec / ios_config,
# records every command and lets a scenario dictate what exec returns.
# Run all scenarios:  tclsh tests/harness.tcl all
# Scenarios: md5fail installfail upgradeok nocfg cfg
set ::scenario [lindex $argv 0]
set ::calls {}
set ::testdir [file dirname [info script]]
proc ios_config {args} { lappend ::calls "ios_config: [join $args " / "]" }
proc exec {cmd} {
    lappend ::calls "exec: $cmd"
    switch -glob -- $cmd {
        "show version" {
            set v [expr {($::scenario eq "cfg" || $::scenario eq "nocfg") ? "15.2(7)E13" : "15.2(8)E3"}]
            return "Cisco IOS Software, CMICR Software, Version $v, RELEASE SOFTWARE\nSystem serial number            : FOC1000A001\n"
        }
        "verify /md5*"  { return [expr {$::scenario eq "md5fail" ? "%Error: computed hash mismatch" : "...Done!\nVerified (flash:/x.tar) = 9ef6df1ed85557338028498b8e0e5633"}] }
        "archive download-sw*" { return [expr {$::scenario eq "installfail" ? "examining image...\n%Tar checksum error" : "examining image...\nNew software image installed in flash:/cmicr-universalk9-mz.152-7.E13"}] }
        "copy tftp://*configs/*" { return [expr {$::scenario eq "nocfg" ? "%Error opening tftp://x (No such file or directory)" : "Loading ...\nOK - 6015 bytes\n6015 bytes copied in 0.5 secs"}] }
        "copy flash:/*startup-config" { return "6015 bytes copied in 1.2 secs" }
        "reload*" { lappend ::calls "*** RELOAD ***"; return "" }
        default { return "" }
    }
}
# flash: file reads -> local test file
rename open _open
proc open {name {mode r}} {
    if {[string match "flash:/*.cfg" $name]} { return [_open "$::testdir/sample.cfg" $mode] }
    if {[string match "flash:provision.log" $name]} { return [_open "$::testdir/provision.log" $mode] }
    return [_open $name $mode]
}
source "$::testdir/../switch/provision.tcl"
puts "--- scenario: $::scenario ---"
foreach c $::calls { if {![string match "exec: send log*" $c]} { puts "  $c" } }
puts "  RELOAD issued: [expr {[lsearch $::calls "*** RELOAD ***"] >= 0 ? "YES" : "no"}]"
