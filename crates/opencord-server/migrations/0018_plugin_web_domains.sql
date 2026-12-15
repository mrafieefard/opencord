-- Plugin web apps (design 2026-12-03 §7.2): the websites of a plugin's web
-- app an admin approved, one row each. A website the manifest lists without
-- a row here isn't approved.
CREATE TABLE plugin_web_domains (
    plugin_id TEXT NOT NULL REFERENCES plugins (id) ON DELETE CASCADE,
    domain TEXT NOT NULL,
    granted_by INTEGER NOT NULL REFERENCES users (id),
    granted_at INTEGER NOT NULL,
    PRIMARY KEY (plugin_id, domain)
);
