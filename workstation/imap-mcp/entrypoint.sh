#!/bin/sh
# The server wants a writable ~/.imap-mcp (it creates a key there); /tmp is a tmpfs.
set -eu
mkdir -p "$HOME/.imap-mcp"
# A link, not a copy: imap_download_attachment writes to any path it is given, and
# overwriting this file could send the password to another host. /app is read-only.
ln -sf /app/accounts.json "$HOME/.imap-mcp/accounts.json"
exec node --import /app/exit-with-client.mjs /app/dist/index.js
