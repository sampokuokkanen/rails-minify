# activerecord-minimizer

Active Record generates a reader, a writer and one method per attribute
method pattern for every column of every model: `name?`, `name_changed?`,
`name_was`, `saved_change_to_name?`, `name_before_type_cast`,
`restore_name!`, ... 21 patterns in Rails 8.1, so 21 methods per column.
activerecord-minimizer generates the readers and writers only. Part of
[rails-minify](../rails-minify).

```ruby
# Gemfile
gem "activerecord-minimizer"

# config/environments/production.rb
config.ar_minimizer.slim = true
```

## Strict mode

With `slim` on, the other 19 methods per column are gone. Calling one raises
`NoMethodError` naming its replacement, and `respond_to?` says no:

```
name_changed? was removed by activerecord-minimizer's strict mode; use attribute_changed?(:name, ...)
```

[rubocop-minify](../rubocop-minify) rewrites those calls in your Ruby and ERB.
What other gems and your own code call by name goes in a keep list,
`config/ar_minimizer_keep.txt`, one `name` or `Model#name` per line. To find
what to put there, run the test suite with `strict = false` and
`AR_MINIMIZER_PROFILE=tmp/ar_minimizer`, then `bin/rails ar_minimizer:profile`.

Rails and common gems still get what they call by name, without a keep list:

* `<attr>_before_type_cast` and `<attr>_came_from_user?` answer `respond_to?`
  and are generated on first call. Form fields and numericality validation ask
  before calling them, and quietly do something else when told no (a form
  would show the cast value, `"abc"` would validate as 0).
* `<attr>_in_database` and `clear_<attr>_change` are generated on first call:
  `increment!`/`decrement!`, and so counter caches, use them.
* Devise models keep every attribute method of the columns Devise uses (email,
  encrypted_password, unconfirmed_email and the configured keys). Recoverable
  asks `respond_to?` before clearing the reset password token on a password
  or email change.
* Active Storage blobs and Action Mailbox inbound emails keep what those
  frameworks call (`service_name_changed?`, `status_previously_changed?`, ...).
* `<enum>_for_database` and `updated_at_before_type_cast`/`_came_from_user?`
  are generated up front: Rails calls them on hot paths.
* Aliases (`alias_attribute`, Rails' own `id_value`), partial selects
  (`select(:id)`) and columns only one query selects (`AS trips_count`) work
  as before.

`config.ar_minimizer.strict = false` keeps the removed methods working: the
first call to one generates it on that model.

Turn `slim` on in development and tests as well as production: the
errors then show up while you work and in CI. Slim follows code reloads.

## Manifest

`bin/rails ar_minimizer:manifest` writes `config/ar_minimizer.json`: per
model its columns, attribute method patterns, hand-written methods, superclass
and app modules, and names it defines another way (an enum predicate with the
same name as another model's column). rubocop-minify rewrites calls by it,
without loading the app or its database. Strict mode itself doesn't read it.
Commit it like `db/schema.rb`; `bin/rails ar_minimizer:manifest:check` fails CI
when it's stale.

## Numbers

60 models of 25 columns, Rails 8.1, Ruby 4.0, M-series Mac: defining their
attribute methods takes 48 ms instead of 119 (`bench/memory.rb` measures the
memory too).

On [Japan Voyage](https://japanvoyage.jp) (191 models, 2009 columns), with 0.1:

* Generated attribute methods at boot: 44,835 → about 4,500. Memory used by
  `define_attribute_methods`: 16.4 → about 6 MB; time 374 → about 225 ms.
* Test suite (4317 runs) in strict mode, after rubocop-minify's rewrites and
  with a 41-line keep list: the same results as the untouched app.
* In production, half the workers with it and half without: no call to a
  removed method; the same latency and memory.

## Requirements and caveats

* Ruby 3.4+, Rails 8.0, 8.1 and main (`rake test:rails`).
* It overrides `define_attribute_method_pattern` and the instance
  `attribute_method?`, both private, and calls nodoc `_has_attribute?`.
* Methods generated lazily (`strict = false`) after a server forks are per
  worker; list hot ones in the keep file to generate them at boot.
