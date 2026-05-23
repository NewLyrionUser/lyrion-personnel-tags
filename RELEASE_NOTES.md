# Personnel Tags v1.2.0-alpha

Experimental alpha release for Lyrion Music Server / Logitech Media Server.

## What it does

Personnel Tags displays detailed track, album, role, and contributor credits from custom tags and selected native Lyrion contributor roles.

## Highlights

- Imports semicolon-separated `PERSONNEL` credits.
- Supports extra container tags such as `INSTRUMENTS`, `VOCALS`, `TIPL`, `IPLS`, `INVOLVEDPEOPLE`, and `MUSICIANCREDITS`.
- Supports role-specific tags such as `PRODUCER`, `MIXER`, `LYRICIST`, and `SOPRANO_SAXOPHONE`.
- Supports selected native Lyrion contributor roles: Composer, Conductor, Ensemble, and Band.
- Adds track credits, album credits, role browsing, contributor browsing, and role-filtered contributor pages.
- Includes a configurable role hierarchy in `roles.txt`.
- Includes unmapped-role and duplicate-source reporting.

## Requirements

- Lyrion Music Server / Logitech Media Server 8.x or later.
- Custom Tag Importer for custom tag scanning.

## Important notes

- This is an alpha build and should be tested on a backed-up LMS/Lyrion setup.
- The plugin does not create native Lyrion artist/contributor objects.
- For MP3/ID3 files, repeated custom `PERSONNEL` fields may not be read reliably by Lyrion. Use one semicolon-separated `PERSONNEL` value instead.
- Native Composer import can be large; use the batched native import controls.

## Installation

Unzip the release and copy the `PersonnelTags` folder into your LMS/Lyrion `Plugins` directory, then restart the server.
