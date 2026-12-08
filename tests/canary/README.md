# The canary test

A plugin page with the core's own content policy and bridge tries every way
out of design section 12 (`docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md`),
and `canary.py` logs every request and UDP packet it gets. Only the listed
and framed sites may show up in its log. The test is
`app/integration_test/web_area_canary_test.dart`; `page/` is the plugin page.

```sh
xvfb-run -a tests/canary/run.sh          # Linux, no root: everything but the listed site
xvfb-run -a tests/canary/run.sh --tls    # CI: also the listed site over HTTPS (uses sudo)
tests/canary/run.sh                      # macOS, Windows (Git Bash): from the check documents
```

`--tls` trusts a throwaway CA in the system store and adds
`listed.canary.test`, `unlisted.canary.test` and `framed.canary.test` to
`/etc/hosts`; run it only
on a throwaway machine (CI does). `out/` is written each run and ignored by
git.
