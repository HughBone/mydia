# Codec data: where it actually lives

## Read metadata.streams, not the flat FileMetadata fields

`Mydia.Library.Structs.FileMetadata` declares flat codec-detail fields
(`hevc_profile_idc`, `video_profile_idc`, `video_level_idc`, `bit_depth`), and the
analyzer never writes any of them. Measured on the galactica production library
across all 1291 non-trashed HEVC rows:

| source | populated |
| --- | --- |
| `metadata.hevc_profile_idc` | 0 / 1291 |
| `metadata.bit_depth` | 0 / 1291 |
| `metadata.streams[0].bit_depth` | 1291 / 1291 |
| `metadata.streams[0].level` | 1291 / 1291 |

Always read `metadata.streams` (`Mydia.Library.Structs.StreamInfo`) for profile,
level, bit depth, resolution, frame rate, channels and sample rate. A quality
check sourced from the flat fields resolves to nil
everywhere and, unless it fails closed, approves everything while looking like it
validates. It also passes its own tests if the fixtures set the flat fields.

`StreamInfo` carries `profile` ("Main 10"), `level` (120), `bit_depth`,
`pixel_format`, `width` and `height`, `frame_rate`, the `color_*` fields,
`dolby_vision_profile`, `channels`, `channel_layout` and `sample_rate`.

Library composition worth knowing: 1220 of 1291 HEVC files are Main 10 (94.5%),
70 are 8-bit Main, and 1 is 12-bit RExt.

`Mydia.Streaming.Codec` normalizes the codec names the analyzer writes.
