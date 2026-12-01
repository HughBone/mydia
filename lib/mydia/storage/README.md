# Storage

`Mydia.Storage` is the facade over where library files live. Libraries are
local directories, served by `Mydia.Storage.Local`.

## The seam

- Code that reads a file asks `Storage.source/1` for a `%Source{}` and then
  uses `Storage.stat/1`, `read_range/3`, `stream_range/5`, `input/1` (the
  absolute path) or `media_input/1` (source, existence check and input in one
  call).
- Path helpers for code that still holds a string: `at/1` (string to
  `Source`), `path_exists?/1`, `read_path/1` and `delete_path/1`.
  `MediaFile.storage_path/1` is the string form of a file's location.
- `Storage.redact/1` and `Storage.redact_text/1` strip URL query strings from
  anything logged (ffmpeg stderr, error tuples).

## Failure behaviour

Every call returns `{:error, %Error{kind: kind}}` with kind one of
`:not_found`, `:forbidden`, `:unreachable`, `:provider`, `:misconfigured` or
`:exists` (a refused exclusive create). Only `:not_found` means "the file is
missing"; every other kind is treated as an outage or setup problem, and
callers must never delete, stamp or trash because of it.

## Writes

- `put_binary/3` replaces a file atomically. `exclusive: true` returns
  `:exists` when the target is taken. `mkdir:` is off by default, so an
  unmounted share never gets a directory tree created on the root filesystem.
- `delete/1` is idempotent. `delete_prefix/2` refuses the whole location.
- `ls/1` never turns an error into an empty listing.
- `list/1` walks the whole location; `list_dir/1` returns only the files
  directly inside it, with size and mtime. Use `list_dir/1` when only one
  folder matters, such as poster candidates beside a show, so season folders
  are never walked.
