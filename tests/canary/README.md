# The canary test

A plugin page with the core's own content policy and bridge tries every way
out of design section 12 (`docs/superpowers/specs/2026-12-03-plugins-web-apps-design.md`),
and `canary.py` logs every request and UDP packet it gets. Websites over
https are the page's to use; nothing of it may arrive over plain http or
UDP. The test is
`app/integration_test/web_area_canary_test.dart`; `page/` is the plugin page.

```sh
xvfb-run -a tests/canary/run.sh          # Linux, no root: everything but the https websites
xvfb-run -a tests/canary/run.sh --tls    # CI: also two websites over HTTPS (uses sudo)
tests/canary/run.sh                      # macOS, Windows (Git Bash): from the check documents
```

`--tls` trusts a throwaway CA in the system store and adds `site.canary.test`
and `other.canary.test` to `/etc/hosts`; run it only on a throwaway machine
(CI does). `out/` is written each run and ignored by git.
