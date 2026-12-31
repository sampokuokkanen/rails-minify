# activesupport-minimizer

Finds callback problems Rails only reports when the chain runs. Part of [rails-minify](../rails-minify), whose `bin/rails minify:check` runs
the checks in CI.

## Checks

`AsMinimizer::Check`, for any class using `define_callbacks` (controllers,
models, validations, Active Job):

* `callback_targets`: callbacks naming a method that doesn't exist. Rails
  registers callbacks by name and finds out when the chain runs: for a
  controller, a 500 on every action the filter covers.
* `long_chains(limit: 5)`: chains with more than `limit` of the app's own
  callbacks (Rails' and gems' don't count; controllers per action).
  Callbacks inherited from `exclude` (default `ApplicationController`) don't
  count either; a base class over the limit is reported once, with the
  classes that inherit it.
* `callback_loops`: model callbacks that call `save`, `update`, `touch`, ...
  on the record they run for, which runs the chain again (found with Prism),
  with the guard if there is one.
