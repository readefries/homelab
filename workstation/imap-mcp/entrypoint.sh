#!/bin/sh
# The server wants a writable ~/.imap-mcp (it creates a key there); /tmp is a tmpfs.
set -eu
mkdir -p "$HOME/.imap-mcp"
cp /app/accounts.json "$HOME/.imap-mcp/accounts.json"
exec node --import /app/exit-with-client.mjs /app/dist/index.js
