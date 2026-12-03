# Zero-touch provisioning of Cisco Catalyst Micro switches

Take a Catalyst Micro switch (CMICR-4PT and its siblings) out of the box,
plug it into a staging LAN, power it on and walk away. About 13 minutes
later it runs the software version you want and the configuration made
for its serial number. Nobody types on it.

This is the code behind the Cisco DevNet "NetGru Presents" episode 123
(2 December 2026). The switch-side files are the ones used on stage and
in production. The names, addresses and serial numbers in the examples
are made up.

![Overview](docs/overview.png)

## Why it is built this way

The Catalyst Micro runs classic IOS 15.2. No Python on the box, no guest
shell, no ZTP script support like on IOS XE. What it does have is a DHCP
client that speaks PnP, a scheduler (`kron`) and a Tcl interpreter
(`tclsh`). That turns out to be enough:

1. **DHCP** hands every new switch the same starter configuration.
2. That configuration contains a **timer**. Two minutes after boot it
   fetches a **Tcl script** from the staging server and runs it.
3. The script reads the switch's own serial number and software version
   and decides what to do: upgrade first, or fetch `configs/<SERIAL>.cfg`.

The server knows nothing about individual switches. There are no
per-device DHCP entries and no MAC addresses anywhere. One sheet row and
one generated file per switch, that is all.

## What happens on the switch

| Boot | What the switch does | Prompt |
|---|---|---|
| 1 | Gets an address, loads `bootstrap.cfg`. Two minutes later the timer runs `provision.tcl`. Software is not the target version: download the image over HTTP, check its md5, install it, restart. | `BOOTSTRAP#` |
| 2 | Same starter configuration, same timer, same script. Software is right now: fetch `configs/<SERIAL>.cfg`, create its VLANs, save it as start-up configuration, restart. | `BOOTSTRAP#` |
| 3 | Comes up under its own name on its own address. Timer and script are gone, they only existed in the starter configuration. | its hostname |

A switch that already runs the target software skips boot 1.

Measured on a CMICR-4PT going from 15.2(8)E6 to 15.2(7)E13:

| Minute | Event |
|---|---|
| 0:00 | DHCP answer |
| 0:16 | starter configuration loaded |
| 2:32 | timer fires, image download starts |
| 8:14 | back up on the new software |
| 9:33 | asks for its configuration |
| about 13 | done |

**It never restarts in a loop.** Every step that can fail is checked, and
a failed check ends the script without a restart. The switch then sits in
the starter configuration, reachable, with the reason in
`more flash:provision.log`.

## What is in here

| Path | What |
|---|---|
| `switch/bootstrap.cfg` | Starter configuration, the same for every switch. Served through DHCP option 67. |
| `switch/provision.tcl` | The script that does the work. Heavily commented, read this one first. |
| `server/dnsmasq.conf` | DHCP and TFTP for the staging LAN. |
| `server/staging-server.sh` | Starts and stops dnsmasq plus a small web server for the image. |
| `render/` | Sample sheet, sample site data, a Jinja2 template and a small renderer that turns them into one configuration per serial number. |
| `examples/` | What the renderer produces for the three sample rows. |
| `tests/` | Runs `provision.tcl` on your laptop with the IOS commands faked, and checks it restarts only when it should. |

## What is not in here

In production there is a NetBox between the sheet and the template. An
importer creates the device from the sheet row and lets NetBox hand out
the name and address; the generator then reads everything from NetBox.
That code is tied to one customer's data model, so it stays private.
`render/render.py` replaces both steps with about a hundred lines so the
example runs on its own: same input, same kind of output, a YAML file
where NetBox would be.

The IOS image is not here either. Get it from cisco.com with your own
contract.

## Try it

You need a Mac or Linux machine with a spare Ethernet port, dnsmasq,
Python 3 and one switch. The paths below are from a Mac with Homebrew.

**1. Lay out the served folder**

```sh
mkdir -p /private/tftpboot/cmicr/{configs,images}
cp switch/bootstrap.cfg switch/provision.tcl /private/tftpboot/cmicr/
cp cmicr-universalk9-tar.152-7.E13.tar /private/tftpboot/cmicr/images/
```

Before you copy: set a password on the `username` line of
`bootstrap.cfg`, and set `target_version`, `target_image` and
`target_md5` at the top of `provision.tcl` to the image you use
(`md5 <file>` on a Mac, `md5sum` on Linux).

**2. Start the staging server**

```sh
cp server/dnsmasq.conf /opt/homebrew/etc/dnsmasq.conf
sudo server/staging-server.sh start
```

It puts 10.101.0.1 on `en7`, starts dnsmasq on that interface only and a
web server on port 8080. Use another interface with
`sudo IFACE=en5 server/staging-server.sh start` and the matching
`interface=` line in `dnsmasq.conf`.

**3. Render the configurations**

```sh
cd render
pip install jinja2 pyyaml
cp secrets.example.yml secrets.yml     # put real values in
./render.py
cp out/*.cfg /private/tftpboot/cmicr/configs/
```

Put your own switch's serial number in `switches.csv` first.

**4. Power on the switch and watch**

```sh
tail -f /opt/homebrew/var/log/dnsmasq.log /private/tftpboot/http.log
```

**Do not touch the console** until the prompt says `BOOTSTRAP#` by
itself. One keystroke at the "initial configuration dialog" question
stops PnP and the starter configuration is never loaded. If that
happened: `copy tftp://10.101.0.1/bootstrap.cfg running-config`.

To start again from zero: `write erase`, `reload`.

## Run the tests

```sh
bash tests/run.sh
```

Needs only `tclsh`, which macOS and most Linux distributions ship. Five
scenarios: bad checksum, failed install, good upgrade, missing
configuration, good configuration.

## Reading the log

| Line | Meaning |
|---|---|
| `DHCPACK` with vendor class `ciscopnp` | a switch is on the LAN |
| `sent .../bootstrap.cfg`, several times | starter configuration loaded |
| `sent .../provision.tcl` | the timer fired |
| `GET /images/<tar>` in the web log | image download |
| `sent .../configs/<SERIAL>.cfg`, three times | configuration delivered |
| nothing more | the switch moved to its final address. Silence is success. |

On the console the script reports every step as `PROVISION: ...`.

## Things that look wrong and are not

- `%SCRIPT_INSTALL-3-SCRPT_TYPE_NOT_MATCHED ... bootstrap.cfg`: PnP first
  tries the file as a script, then loads it as configuration.
- `%PNP-3-PNP_SERVER_IP_UNRESOLVED`: the switch also looks for a PnP
  server by name. There is none, and none is needed.
- `error 0 Session terminated` before a transfer: IOS asks for the file
  size first, then starts the real copy.
- `BrokenPipeError` with a Python traceback in the web log: same thing
  over HTTP. IOS opens the image, drops the connection, then downloads
  it properly.

## What we learned the hard way

- **Do not send the image over TFTP.** The IOS 15.2(8)E TFTP client gave
  up on the first retransmission of a 13 MB file, six times out of
  seven. Over HTTP the same copy works every time. Small files are fine
  over TFTP.
- **One upgrade path only.** `boot auto-download-sw` and the PnP image
  option (DHCP option 125) both start their own download and collide
  with the script's. Both are off.
- **Check the md5 before installing.** A half-downloaded tar otherwise
  reaches `archive download-sw` and fails there with a less helpful
  message.
- **Create the VLANs before the first boot.** VLANs live in `vlan.dat`,
  not in the configuration. Without the pre-create step the ports come
  up before their VLANs exist and the VLAN names are lost.
- **A one-shot timer is gone once it has fired.** The script puts it
  back and saves before the upgrade restart, otherwise nothing starts
  the second pass.
- **Publish the configuration before the switch asks for it.** If it is
  not there yet the switch stops and waits. Copy the file, then restart
  the switch or run `tclsh tftp://10.101.0.1/provision.tcl` on its
  console.

## Tested with

- Cisco CMICR-4PT, shipped with 15.2(8)E3 and 15.2(8)E6, target
  15.2(7)E13
- dnsmasq from Homebrew on macOS, Python 3 `http.server`

`switch/` and `server/` are used as they are for real batches. The
template in `render/` was written for this repository to show the shape
of a per-serial configuration. It went through one full run on a
CMICR-4PT (the switch fetched it, restarted and accepted the login), but
it has not been checked line by line against the running configuration.
Replace it with your own standard.

## Licence

MIT, see `LICENSE`. Cisco, Catalyst and IOS are trademarks of Cisco
Systems; this project is not affiliated with or endorsed by Cisco.
