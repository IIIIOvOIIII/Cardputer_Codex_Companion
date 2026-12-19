# Cardputer · Launcher 3.1.0 · Companion 1.3.7l

## Recovery and SD update

The affected 8 MiB Cardputer reported a 448 KiB data/SPIFFS partition named
`assets`. The shipped 1.3.5l SD image carried an erased sector. Launcher
treated it as empty and requested the default capacity. The original SD file
matched the release digest. The two independent full flash reads matched.

On this unit, both profile banks and part of a valid pet extended beyond
the truncated partition. The repair retained its start and expanded it to
1,920 KiB. Partition-table readback differed only in the length and checksum.
Launcher 3.1.0 confirmed the size and the original selected application.

The physical SD Update from 1.3.5l to 1.3.6l used the original basename in a
separate directory. Launcher reported zero data bytes copied. Readback matched
the compiled app and embedded payload. Bootloader, Launcher, boot selection
and the entire expanded data partition were unchanged. The raw NVS sector
contents changed during operation.

## Profile editing and reconnects

The first web clone attempts on 1.3.6l returned `profile_catalog_failed`.
A later clone persisted but readback reported `profile_memory_unavailable`.
The 1.3.7l build prevents simultaneous frame and profile allocations, reduces
catalog I/O buffer size and frees temporary buffers before bank validation.
The device accepted a publish, advanced the test revision from 1 to 2,
retained the selected profile across reboot and returned to SAFE. A new clone
and deletion also succeeded. Both temporary profiles were removed from the
active catalog. Its decoded content matched the original.

During development, two interrupt watchdog traces pointed to the controller's
link parameter update path during a bonded reconnect. The final build defers
the interval request until an authenticated audio sink is ready and only
requests an update if the existing parameters require it.

## Verification boundary

The 1.3.7l application was updated in the existing Launcher-managed slot via
USB, after comparing the live table and application header. Device verification
matched the build, which also matches both final merged images. The SD Update
test used 1.3.6l. A final clone, publish and deletion check was repeated in Chrome
after the BLE change, with SAFE active after cleanup. Three consecutive
USB resets each reached storage ready, a 472,264-byte cached pet, profile
catalog ready, a BLE HID connection, audio sink readiness, a successful
companion snapshot and HTTPS setup complete. The 17, 17 and 27 second
windows recorded no additional resets or allocation failures. During the
earlier profile stress test two allocation failures were counted, so the
restart check alone does not establish memory behavior under sustained load.
 Neither a clean install on this populated unit nor a hardware
test on Launcher 2.8.0 was performed. The empty-sector detection and allocation
branches were checked against both versions. A host replay of the 3.1.0 SD
logic requested 1,920 KiB for fresh and zero bytes copied for upgrade.
The upgrade image requires a compatible existing partition.

The checks do not certify microphone sound quality or a public release.

## SHA-256

- Fresh · `ecfe352c3ba60fc5a0528f7d67627db01be643ef8b35b04fcc7a3671b9875525`
- Upgrade · `356d16d96fad32d75f305cfb3ea8aed936b2346dc2c90d6384b2e7417c96835b`
