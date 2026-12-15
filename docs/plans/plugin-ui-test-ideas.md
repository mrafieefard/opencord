# 50 test plugins for the plugin UI

Retired on 2026-12-03 (owner). These 50 test plugins exercised every block, prop
and `app.*` call of the Luau client scripts (milestone 2), which web apps
replaced (D107, `docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md`).
There is no block catalog left to cover. The list stays in the git history of
the commit that wrote it (`9cba635`).

A page's surface is now `window.opencord` (four calls) and the standard web
platform; the checks for it are the bridge, content policy and web area tests
named in `docs/superpowers/plans/2026-12-03-plugin-web-apps.md`, and the two
example plugins, `examples/plugins/tickets` and `examples/plugins/paint`.
