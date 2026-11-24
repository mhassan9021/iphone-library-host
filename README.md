# Library host for iPhone (prototype source, UNCOMPILED)

Independent Swift code. It contains no Morph code or assets. It implements the library format
observed in the LG client's shared-library feature (v0.1.113 of the public LG package).

STATUS
- Never compiled. No Swift toolchain was available where it was written.
- Never run on an iPhone. Never tested against an LG TV.
- Only tools/check_catalog.py has been run, on a hand-written fixture. It tests my reading of the
  format rules, not the Swift code.

WHAT IT DOES
Choose a folder, start sharing, and the app serves http://<wifi-ip>:8787/<random token>/catalog.json
plus each game (/g/N) and cover (/c/N, from <folder>/.covers/<file>.webp). Each reply is one plain 200 with
Content-Length. Keep the app open and the screen on while a game loads; iOS may suspend it otherwise.

KNOWN GAPS
- Folder access via fileImporter: security-scoped access lifetime and reading files from a server thread are untested.
- iOS Local Network permission behaviour for an app that only listens is untested.
- NWListener port reuse on refresh, IPv4 detection on en0 only, and large-file streaming are untested.
- Build file project.yml is a draft for XcodeGen; unsigned builds need a signing step to install.

REVIEW NOTES (desk review only, nothing compiled or run)
- Token: every route in LibraryServer.route requires the random 32-hex token as the first path segment;
  anything else gets 404. Catalog, games and covers all go through that one check. The token is new on every start/refresh.
- Path traversal: request paths are never mapped to the file system. Games and covers are looked up by integer index
  into the scanned list, so ../ style paths cannot reach other files. Non-integer or out-of-range index gives 404.
- Folder access: the security-scoped folder is kept open while sharing. Choosing a new folder now stops the server first.
  Behaviour when iOS suspends the app, and of reading files from a server thread, is untested.
- Listener restart: stop() cancels the old listener; the new one sets allowLocalEndpointReuse so rebinding port 8787
  right away should work. Untested. The catalog is built before the listener starts so a failure leaves nothing running.
- Known limits: file size is read at scan time; a file changed afterwards makes the TV reject the download (it checks bytes
  exactly), so refresh sharing after changing files. HEAD and range requests are not supported. No TLS (the TV expects local http).
- Not safe to assume: Local Network permission prompt behaviour, background suspension, files over 512 MiB are skipped.
