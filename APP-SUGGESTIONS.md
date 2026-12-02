# App suggestions

Open-source applications that complement or could replace parts of the ArtCraft
Craft App Suite. **Nothing here is installed or downloaded** — this file is a
shortlist for a decision, not a package list. To add an app, put it in a
`config/package-lists/*.list.chroot` (from Debian) or add its vendor repository
under `config/archives/` (as done for ArtCraft), rebuild, and check the license
and the install size first.

Selection rules used here: source on GitHub (or GitLab/KDE/GNOME mirrors), a
free license, actively maintained, and a Debian package in trixie (or a
practical upstream .deb/Flatpak).

## Image editing, photo and vector

| Project | GitHub | License | Fits next to |
|---|---|---|---|
| Krita | `KDE/krita` | GPL-3.0 | PhotoCraft (painting, animation, HDR) |
| GIMP | `GNOME/gimp` | GPL-3.0+ | PhotoCraft (scriptable batch editing) |
| Inkscape | `inkscape/inkscape` | GPL-2.0+ | VectorCraft (full SVG toolchain, extensions) |
| darktable | `darktable-org/darktable` | GPL-3.0 | LightCraft (advanced raw pipeline, tethering) |
| RawTherapee | `RawTherapee/RawTherapee` | GPL-3.0 | LightCraft (alternative demosaic/denoise) |
| Pinta | `PintaProject/Pinta` | MIT | PhotoCraft (tiny pixel editor) |
| LazPaint | `bgrabitmap/lazpaint` | GPL-3.0 | PhotoCraft (lightweight raster) |
| digiKam | `KDE/digikam` | GPL-2.0+ | LightCraft (photo library management) |

## Video, motion and animation

| Project | GitHub | License | Fits next to |
|---|---|---|---|
| Kdenlive | `KDE/kdenlive` | GPL-2.0+ | FilmCraft (MLT-based editing) |
| Shotcut | `mltframework/shotcut` | GPL-3.0 | FilmCraft |
| HandBrake | `HandBrake/HandBrake` | GPL-2.0 | FilmCraft (transcoding/ripping) |
| Natron | `NatronGitHub/Natron` | GPL-2.0 | EffectCraft (node compositing) |
| OpenToonz | `opentoonz/opentoonz` | BSD-3-Clause | AniCraft (2D animation production) |
| Synfig | `synfig/synfig` | GPL-3.0 | AniCraft (vector tweening) |
| Pencil2D | `pencil2d/pencil` | GPL-2.0 | AniCraft (simple frame-by-frame) |

## Audio

| Project | GitHub | License | Fits next to |
|---|---|---|---|
| Ardour | `Ardour/ardour` | GPL-2.0+ | SoundCraft (multitrack recording/mixing) |
| LMMS | `LMMS/lmms` | GPL-2.0+ | SoundCraft (beat/loop production, MIDI) |
| Tenacity | `tenacityteam/tenacity` | GPL-2.0 | SoundCraft (Audacity fork, destructive editing) |
| MuseScore | `musescore/MuseScore` | GPL-3.0 | SoundCraft (score writing) |

## Documents, layout and vector design

| Project | GitHub | License | Fits next to |
|---|---|---|---|
| Scribus | `scribusproject/scribus` | GPL-2.0+ | DesignCraft (print-ready PDF/X) |
| Pdf Arranger | `pdfarranger/pdfarranger` | GPL-3.0 | PdfCraft (lightweight page reordering) |
| LibreOffice | (mirror only) | MPL-2.0 | WordCraft/DeckCraft/GridCraft (full ODF/OOXML) |
| Penpot | `penpot/penpot` | MPL-2.0 | FigCraft (browser-based, needs a server) |

## 3D, CAD and engineering

| Project | GitHub | License | Fits next to |
|---|---|---|---|
| Blender | `blender/blender` | GPL-2.0+ | TextureCraft/MaterialCraft (full 3D suite, huge) |
| FreeCAD | `FreeCAD/FreeCAD` | LGPL-2.1 | CADCraft (parametric CAD, FEM) |
| LibreCAD | `LibreCAD/LibreCAD` | GPL-2.0 | CADCraft (2D drafting) |
| OpenSCAD | `openscad/openscad` | GPL-2.0 | CADCraft (scripted solids) |
| ArmorPaint | `armory3d/armorpaint` | ZLIB | TextureCraft (GPU texture painting) |
| Material Maker | `RodZill4/material-maker` | MIT | MaterialCraft (procedural materials) |

## Notes

- Blender, LibreOffice, Kdenlive, Ardour and darktable are large (hundreds of MB
  each); they would dominate the image if added wholesale, so prefer adding one
  per user request rather than all at once.
- The ArtCraft suite stays the default for every category it covers; these are
  fallbacks for features it does not have yet (e.g. 3D modelling, print PDF/X,
  audio recording interfaces).
- GIMP, Inkscape, Krita, darktable, RawTherapee, digikam and Scribus are already
  present as commented `#Alt:` entries in the existing package lists, so
  enabling one is a one-line change.
