# Personnel Tags for Lyrion Music Server

Experimental alpha plugin for displaying detailed personnel credits in Lyrion Music Server.

Personnel Tags imports credit data from custom tags and selected native Lyrion contributor roles, maps the role text into a configurable hierarchy, and adds credit views for tracks, albums, contributors, and roles.

## Status

This is an alpha/test build. It is useful for personal-library testing, but it is not a polished public release yet.

Known limitations:

- It does not create native Lyrion artist/contributor objects.
- Custom tags must be scanned by the Custom Tag Importer plugin first.
- Native Composer import can be very large and should be processed with the batched native import controls.
- Role mapping is text-file based, though settings-page editing helpers are planned.
- MusicBrainz/Picard-style credits are partially supported, not modeled as a full MusicBrainz relationship system.

## Requirements

- Lyrion Music Server / Logitech Media Server 8.x or later.
- Custom Tag Importer, for custom tags such as `PERSONNEL`, `INSTRUMENTS`, `TIPL`, or role-specific tags like `PRODUCER`.

Native Lyrion contributors such as Composer, Conductor, Ensemble, and Band are read from Lyrion's own database and do not require Custom Tag Importer.

## Installation

1. Stop Lyrion Music Server.
2. Copy the unzipped `PersonnelTags` folder into your LMS plugins directory.

On macOS, the usual folder is:

```text
~/Library/Application Support/Squeezebox/Plugins/PersonnelTags
```

3. Restart Lyrion Music Server.
4. Open Settings > Plugins and enable **Personnel Tags** if needed.
5. Open the plugin settings page and click **Import credits now**.

## Basic use

### PERSONNEL tag

The safest custom-tag format is one semicolon-separated value:

```text
PERSONNEL=Andrew Dawson - Engineer; Ye - Producer; Sean Solymar - Assistant Mixer
```

For MP3/ID3 files, repeated `PERSONNEL` fields may not be read reliably by Lyrion. Use one semicolon-separated field instead.

### Container tags

`containerroles.txt` defines additional PERSONNEL-like tags. These tags contain credit strings inside the value.

Supported modes:

```text
name-role          Name - Role; Name (Role); Role: Name, Name
role-name          Role: Name; Role = Name
paired-role-name   Role; Name; Role; Name
```

Default container tags include:

```text
PERSONNEL
INSTRUMENTS
VOCALS
MUSICIANCREDITS
MUSICIAN_CREDITS
INVOLVEDPEOPLE
INVOLVED_PEOPLE
TIPL
IPLS
```

Examples:

```text
INSTRUMENTS=Wayne Shorter - Soprano Saxophone; Miles Davis - Trumpet
VOCALS=Kid Cudi - Vocals; Pusha T - Rap
TIPL=producer; Ye; mixer; Mike Dean; assistant mixer; Sean Solymar
```

### Role-specific tags

`tagroles.txt` defines tags where the tag name supplies the role and the value supplies the contributor.

Examples:

```text
PRODUCER=Ye; Mike Dean
MIXER=Andrew Dawson; Mike Dean; Jess Jackson
ASSISTANT_MIXER=Sean Solymar
LYRICIST=Benjamin Levin; Mike Dean; Ye
SOPRANO_SAXOPHONE=Wayne Shorter
```

Role-specific tags can also contain explicit name-role values when needed:

```text
ENGINEER=John Smith - Assistant Recording Engineer
```

### Native Lyrion contributors

`nativecontribs.txt` controls optional native contributor import. The default supported roles are:

```text
Composer  -> Composition > Composer
Conductor -> Performer > Conductor
Ensemble  -> Performer > Ensemble
Band      -> Performer > Ensemble > Band
```

Use **Start native import** and **Continue native import** on the settings page for large native imports.

## Role hierarchy

`roles.txt` maps messy role text into display paths.

Format:

```text
role_id | Hierarchy > Path > Role | alias, alias, alias
```

Examples:

```text
composer | Composition > Composer | composer, composed by, music by
assistant_mixing_engineer | Engineering > Mixing Engineer > Assistant Mixing Engineer | assistant mixing engineer, assistant mixer, assistant mix
soprano_saxophone | Performer > Instruments > Woodwinds > Saxophone > Soprano Saxophone | soprano saxophone, soprano sax
executive_producer | Presentation > Executive Producer | executive producer
```

Top-level categories:

```text
Composition
Performer
Production
Engineering
Presentation
```

## Role modifiers and notes

The parser tries exact role matches first. If no exact match is found, it can strip common modifiers such as `assistant`, `additional`, `guest`, `principal`, or `uncredited` and try the base role while preserving the original wording for display.

Examples:

```text
Guest Soprano Saxophone -> Soprano Saxophone
Assistant Recording Engineer -> Recording Engineer
Trumpet (uncredited) -> Trumpet
```

`Executive Producer` is an explicit role and is not treated as `Producer + executive`.

## Views added by the plugin

- Track Info > Credits
- Track Info > Credits > Album Credits
- Album context menu > Credits
- My Music > Personnel Tags > Credits by Role
- My Music > Personnel Tags > Contributors
- My Music > Personnel Tags > Album Credits
- Contributor pages grouped by role and album
- Role-filtered contributor pages
- Plain-text album credits export/copy view

## Settings page

The settings page shows:

- import buttons;
- native import progress;
- credit summary;
- source counts;
- native contributor counts;
- unmapped roles, when present;
- duplicate source credits, when present.

More advanced editing helpers are planned so common changes do not require editing text files directly.

## Configuration files

- `roles.txt` — maps role names/aliases into the display hierarchy.
- `attributes.txt` — documents supported role modifiers.
- `containerroles.txt` — lists PERSONNEL-style container tags and parser modes.
- `tagroles.txt` — maps role-specific tag names to role aliases.
- `nativecontribs.txt` — controls native Lyrion contributor import.
- `contributors.txt` — optional display-name to sort-name overrides.

## Troubleshooting

If credits do not appear:

1. Make sure Custom Tag Importer is installed and configured to import the relevant custom tags.
2. Run a full Lyrion rescan after changing Custom Tag Importer settings.
3. Click **Import credits now** in Personnel Tags settings.
4. Check the Sources table on the settings page.
5. Check Unmapped Roles for role names that need aliases in `roles.txt`.

For MP3 files, prefer one semicolon-separated `PERSONNEL` field rather than repeated custom fields.

## License

GPL-3.0-or-later. See `LICENSE`.

## Version

v1.2.0-alpha — settings cleanup and README refresh.
