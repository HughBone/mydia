# Gettext in the web UI

The interface is English only. There are no translations: `priv/gettext/`
holds only `en/LC_MESSAGES/errors.po`, Ecto's changeset messages, which
`translate_error/1` (in `MydiaWeb.CoreComponents`) reads through the `errors`
domain.

- Many templates and LiveViews still wrap text in `gettext("...")`,
  `ngettext(...)` or `pgettext(...)`. With no catalogs these return the
  English msgid (with bindings interpolated), so they are harmless. Leave them
  alone, or drop them when you are editing that text anyway.
- New text can be plain English. `ngettext` is still the simplest way to
  pluralise a count.
- There are no `.pot` files and nothing to extract: do not add
  `gettext.extract` back to precommit.
