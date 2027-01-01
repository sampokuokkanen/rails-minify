# Changelog

## 0.4.0 (2027-01-01)

- Only strict mode is left, with its keep list, profile and manifest. Removed what made nothing faster in production: compiled call sites (`config.ar_minimizer.load_time`, `.views`, `.guards`, `ar_minimizer:build`), small records (`.small_records`) and the census. Turning a removed option on prints a warning. Prism and require-hooks are no longer dependencies.
- Its modules are put into `ActiveRecord::Base` once, as Active Record loads, and do nothing until strict mode is on. (RuBEAM, which compiles Ruby ahead, needs that.)
- Models are ready sooner: 60 models of 25 columns in 48 ms instead of 65 (Ruby 4.0).
- The manifest no longer lists associations and scopes, which only the compiler read. One written by 0.3 still loads, but `ar_minimizer:manifest:check` asks for a new one.

## 0.3.0 (2026-11-05)

- Removed `config.ar_minimizer.enums` (`ArMinimizer::Enums`). It made enum predicates faster in a benchmark but changed nothing measurable in production, and it no longer worked on Rails main. Setting it does nothing now. `ar_minimizer:census` no longer counts enum methods.

## 0.2.0 (2026-10-20)

- With `load_time`, the manifest's index (10-20 MB on a large app) is let go once an eager-loading boot is done, before a preloading server forks; a file loaded later indexes the manifest again.
- README: strict mode and enums are the core; compiling call sites (`load_time`, `views`, `ar_minimizer:build`, `guards`) and small records are experimental, with the production results. The manifest is only needed by the experimental parts.

## 0.1.3 (2026-10-18)

- `ar_minimizer:manifest` stops, saying why, when no model's table exists (a database not set up yet), instead of writing a manifest that describes no models.

## 0.1.2 (2026-10-18)

- Strict mode no longer breaks what gems and Rails call by name, so a keep
  list is only needed for an app's own names:
  - `<attr>_in_database` and `clear_<attr>_change` are generated on first
    call: `increment!`/`decrement!`, and so counter caches, raised before.
  - Devise models keep every attribute method of the columns Devise uses
    (email, encrypted_password, unconfirmed_email and the configured keys).
    Recoverable asks `respond_to?("will_save_change_to_<key>?")` before
    clearing the reset password token, so without these an old reset link
    kept working after a password change.
  - Active Storage blobs and Action Mailbox inbound emails keep the methods
    those frameworks call.

## 0.1.1 (2026-10-18)

- Small records work on Rails main, whose attribute sets take a `default_keys` argument and get a fresh `{}` from Rails; the association cache Rails main leaves `nil` until used is left alone.
- CI also runs the tests on Rails 8.0 and a pinned commit of main.

## 0.1.0 (2026-10-18)

First release.

- Slim: only readers and writers are generated; strict mode (the default) removes the other attribute methods and names the replacement in the NoMethodError. `strict = false` generates them on first call instead.
- Keep list (`config/ar_minimizer_keep.txt`) and profiling (`AR_MINIMIZER_PROFILE`, `ar_minimizer:profile`) for methods gems call by name.
- Manifest (`ar_minimizer:manifest`, `ar_minimizer:manifest:check`).
- Call-site compilation at load time, in templates, or in place (`ar_minimizer:build`), for receivers whose model is known; `guards = true` also compiles the rest behind a class check.
- Enum predicates and bang methods as plain methods.
- Small records: no Hashes for records that never fill them.
